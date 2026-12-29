import AppKit
import CoreMIDI
import Foundation

enum MIDIBindingStore {
    private static let keyPrefix = "com.vibease.sampler.midi.bindings."

    static func key(for deviceName: String) -> String {
        keyPrefix + deviceName
    }

    static func load(for deviceName: String, defaults: UserDefaults) -> MIDIBindingLayer {
        guard let data = defaults.data(forKey: key(for: deviceName)),
              let stored = try? JSONDecoder().decode(StoredMIDIBindings.self, from: data) else {
            return MIDIBindingLayer()
        }
        return stored.layer()
    }

    static func save(_ layer: MIDIBindingLayer, for deviceName: String, defaults: UserDefaults) {
        guard !layer.isEmpty else {
            defaults.removeObject(forKey: key(for: deviceName))
            return
        }
        guard let data = try? JSONEncoder().encode(StoredMIDIBindings(layer: layer)) else { return }
        defaults.set(data, forKey: key(for: deviceName))
    }

    static func remove(for deviceName: String, defaults: UserDefaults) {
        defaults.removeObject(forKey: key(for: deviceName))
    }
}

final class MIDIEngine: @unchecked Sendable {
    struct Snapshot: Sendable {
        var devices: [MIDIDeviceInfo]
        var activeDevice: MIDIDeviceInfo?
        var programName: String?
        var map: MIDIMap?
        var hasCustomBindings: Bool
        var learnTarget: MIDITarget?
    }

    private struct SourceEntry {
        var endpoint: MIDIEndpointRef
        var info: MIDIDeviceInfo
        var deviceUniqueID: Int32
    }

    private struct DestinationEntry {
        var endpoint: MIDIEndpointRef
        var name: String
        var deviceUniqueID: Int32
    }

    private let defaults: UserDefaults
    private let controlQueue = DispatchQueue(label: "com.vibease.sampler.midi.control", qos: .userInitiated)
    private let controlQueueKey = DispatchSpecificKey<Bool>()
    private let stateLock = NSLock()
    private let emitLock = NSLock()
    private let mainLock = NSLock()

    private var realtimeProvider: (@Sendable () -> (@Sendable (MIDIControlEvent) -> Void)?)?
    private var drainScheduler: (@Sendable () -> Void)?

    private var client: MIDIClientRef = 0
    private var inputPort: MIDIPortRef = 0
    private var outputPort: MIDIPortRef = 0
    private var connectedEndpoint: MIDIEndpointRef = 0
    private var activeDestination: MIDIEndpointRef = 0
    private var isRunning = false
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    private var processor = MIDIInputProcessor.generic()
    private var devices: [MIDIDeviceInfo] = []
    private var activeDevice: MIDIDeviceInfo?
    private var activeDeviceName: String?
    private var activeIsMPK = false
    private var programName: String?
    private var map: MIDIMap?
    private var hasCustomBindings = false
    private var learnTarget: MIDITarget?
    private var queryGate = MIDIProgramQueryGate()
    private var queryPending = false
    private var connectionGeneration: UInt64 = 0
    private var programLoadedGeneration: UInt64?
    private var ingestEndpoint: MIDIEndpointRef = 0
    private var queryTask: Task<Void, Never>?

    private var pendingMainEvents: [MIDIControlEvent] = []
    private var stateDirty = false
    private var mainDrainScheduled = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        controlQueue.setSpecific(key: controlQueueKey, value: true)
    }

    deinit {
        removeWakeObservers()
        shutdown()
    }

    func configure(realtime: @escaping @Sendable () -> (@Sendable (MIDIControlEvent) -> Void)?,
                   drainScheduler: @escaping @Sendable () -> Void) {
        realtimeProvider = realtime
        mainLock.lock()
        self.drainScheduler = drainScheduler
        mainLock.unlock()
    }

    func start() {
        installWakeObservers()
        onControlQueue {
            self.startOnQueue()
        }
    }

    func stop() {
        removeWakeObservers()
        onControlQueue {
            self.stopOnQueue()
        }
    }

    func shutdown() {
        removeWakeObservers()
        onControlQueue {
            self.stopOnQueue()
        }
    }

    func snapshot() -> Snapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return Snapshot(
            devices: devices,
            activeDevice: activeDevice,
            programName: programName,
            map: map,
            hasCustomBindings: hasCustomBindings,
            learnTarget: learnTarget
        )
    }

    func setLearnTarget(_ target: MIDITarget?) {
        stateLock.lock()
        learnTarget = target
        processor.setLearnTarget(target)
        stateLock.unlock()
    }

    func resetBindings() {
        onControlQueue {
            var deviceName: String?
            self.stateLock.lock()
            deviceName = self.activeDeviceName
            self.learnTarget = nil
            self.processor.setLearnTarget(nil)
            self.processor.setLayer(MIDIBindingLayer())
            self.hasCustomBindings = false
            if self.activeDevice != nil {
                if !self.activeIsMPK || self.programLoadedGeneration == self.connectionGeneration {
                    self.map = self.processor.effectiveMap
                } else {
                    self.map = nil
                }
            }
            self.stateLock.unlock()
            if let deviceName {
                MIDIBindingStore.remove(for: deviceName, defaults: self.defaults)
            }
            self.enqueueMain([], stateChanged: true)
        }
    }

    @discardableResult
    func connectForTesting(sourceName: String) -> Bool {
        onControlQueue {
            guard isRunning else { return false }
            let sources = discoveredSources()
            let destinations = discoveredDestinations()
            guard let entry = sources.first(where: {
                $0.info.name == sourceName && $0.info.isOnline
            }) else { return false }
            if connectedEndpoint != 0 {
                disconnectOnQueue()
            }
            updateDevicesAndActive(sources.map(\.info), active: entry.info)
            return connectOnQueue(entry, destination: matchingDestination(for: entry, in: destinations))
        }
    }

    func takePendingMainEvents() -> (events: [MIDIControlEvent], needsStateSync: Bool) {
        mainLock.lock()
        defer { mainLock.unlock() }
        let needsSync = stateDirty
        stateDirty = false
        if pendingMainEvents.isEmpty {
            mainDrainScheduled = false
            return ([], needsSync)
        }
        let events = pendingMainEvents
        pendingMainEvents.removeAll(keepingCapacity: true)
        return (events, needsSync)
    }

    // MARK: - Lifecycle (control queue)

    private func onControlQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: controlQueueKey) == true {
            return try body()
        }
        return try controlQueue.sync(execute: body)
    }

    private func startOnQueue() {
        guard !isRunning else {
            refreshOnQueue()
            return
        }
        isRunning = true

        var newClient: MIDIClientRef = 0
        let clientStatus = MIDIClientCreateWithBlock(
            "VibeaseMusic Sampler" as CFString,
            &newClient
        ) { [weak self] notification in
            self?.handleNotification(notification)
        }
        guard clientStatus == noErr, newClient != 0 else {
            isRunning = false
            return
        }

        var newInputPort: MIDIPortRef = 0
        let inputStatus = MIDIInputPortCreate(
            newClient,
            "VibeaseMusic Sampler Input" as CFString,
            samplerMIDIReadProc,
            Unmanaged.passUnretained(self).toOpaque(),
            &newInputPort
        )
        guard inputStatus == noErr, newInputPort != 0 else {
            MIDIClientDispose(newClient)
            isRunning = false
            return
        }

        var newOutputPort: MIDIPortRef = 0
        let outputStatus = MIDIOutputPortCreate(
            newClient,
            "VibeaseMusic Sampler Output" as CFString,
            &newOutputPort
        )
        guard outputStatus == noErr, newOutputPort != 0 else {
            MIDIPortDispose(newInputPort)
            MIDIClientDispose(newClient)
            isRunning = false
            return
        }

        client = newClient
        inputPort = newInputPort
        outputPort = newOutputPort
        refreshOnQueue()
    }

    private func stopOnQueue() {
        guard isRunning || client != 0 else { return }
        disconnectOnQueue()
        isRunning = false
        if inputPort != 0 {
            MIDIPortDispose(inputPort)
            inputPort = 0
        }
        if outputPort != 0 {
            MIDIPortDispose(outputPort)
            outputPort = 0
        }
        if client != 0 {
            MIDIClientDispose(client)
            client = 0
        }
        connectedEndpoint = 0
        activeDestination = 0

        var taskToCancel: Task<Void, Never>?
        stateLock.lock()
        devices = []
        activeDevice = nil
        activeDeviceName = nil
        activeIsMPK = false
        programName = nil
        map = nil
        hasCustomBindings = false
        learnTarget = nil
        programLoadedGeneration = nil
        queryGate.reset()
        connectionGeneration &+= 1
        taskToCancel = queryTask
        queryTask = nil
        stateLock.unlock()
        taskToCancel?.cancel()
        enqueueMain([], stateChanged: true)
    }

    private func handleNotification(_ notification: UnsafePointer<MIDINotification>) {
        switch notification.pointee.messageID {
        case .msgSetupChanged, .msgObjectAdded, .msgObjectRemoved, .msgPropertyChanged:
            controlQueue.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.refreshOnQueue()
            }
        default:
            break
        }
    }

    private func installWakeObservers() {
        guard sleepObserver == nil, wakeObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.controlQueue.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.disconnectOnQueue()
            }
        }
        wakeObserver = center.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.controlQueue.async { [weak self] in
                guard let self, self.isRunning else { return }
                self.refreshOnQueue()
            }
        }
    }

    private func removeWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        if let sleepObserver {
            center.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
        if let wakeObserver {
            center.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // MARK: - Discovery and connection (control queue)

    private func refreshOnQueue() {
        guard isRunning else { return }
        let sources = discoveredSources()
        let destinations = discoveredDestinations()
        let newDevices = sources.map(\.info)

        let online = sources.filter(\.info.isOnline)
        let preferredMPK = online.first { Self.isMPKName($0.info.name) }

        let currentEntry = sources.first { $0.endpoint == connectedEndpoint }
        let currentOnline = currentEntry.map(\.info.isOnline) ?? false
        var chosen: SourceEntry?
        if currentOnline, let currentEntry {
            if let preferredMPK, preferredMPK.endpoint != currentEntry.endpoint {
                chosen = preferredMPK
            } else {
                chosen = currentEntry
            }
        } else {
            chosen = preferredMPK ?? online.first
        }

        if connectedEndpoint != 0, let currentEntry, currentOnline,
           chosen?.endpoint == currentEntry.endpoint {
            updateDevicesAndActive(newDevices, active: currentEntry.info)
            return
        }

        if connectedEndpoint != 0 {
            disconnectOnQueue()
        }
        updateDevicesAndActive(newDevices, active: nil)
        if let chosen {
            let destination = matchingDestination(for: chosen, in: destinations)
            connectOnQueue(chosen, destination: destination)
        }
    }

    private func updateDevicesAndActive(_ newDevices: [MIDIDeviceInfo],
                                        active: MIDIDeviceInfo?) {
        stateLock.lock()
        let changed = devices != newDevices || activeDevice != active
        devices = newDevices
        activeDevice = active
        if changed {
            activeDeviceName = active?.name
        }
        stateLock.unlock()
        if changed {
            enqueueMain([], stateChanged: true)
        }
    }

    @discardableResult
    private func connectOnQueue(_ entry: SourceEntry, destination: DestinationEntry?) -> Bool {
        let mpk = Self.isMPKName(entry.info.name)
        let layer = MIDIBindingStore.load(for: entry.info.name, defaults: defaults)

        var newProcessor: MIDIInputProcessor
        var taskToCancel: Task<Void, Never>?
        var generation: UInt64 = 0
        stateLock.lock()
        let pendingLearnTarget = learnTarget
        newProcessor = mpk
            ? MIDIInputProcessor.provisionalMPK(layer: layer, learnTarget: pendingLearnTarget)
            : MIDIInputProcessor.generic(layer: layer, learnTarget: pendingLearnTarget)
        connectionGeneration &+= 1
        generation = connectionGeneration
        processor = newProcessor
        ingestEndpoint = entry.endpoint
        activeDevice = entry.info
        activeDeviceName = entry.info.name
        activeIsMPK = mpk
        programName = nil
        map = mpk ? nil : newProcessor.effectiveMap
        hasCustomBindings = !layer.isEmpty
        programLoadedGeneration = mpk ? nil : generation
        queryGate.reset()
        queryPending = false
        taskToCancel = queryTask
        queryTask = nil
        stateLock.unlock()
        taskToCancel?.cancel()
        // Drop any stale .disconnected queued from a previously removed device so it
        // cannot silence notes triggered on this newly connected controller.
        mainLock.lock()
        pendingMainEvents.removeAll { $0 == .disconnected }
        mainLock.unlock()

        let connectStatus = MIDIPortConnectSource(
            inputPort,
            entry.endpoint,
            Unmanaged.passUnretained(self).toOpaque()
        )
        guard connectStatus == noErr else {
            clearConnectionStateAfterFailedConnect()
            return false
        }

        connectedEndpoint = entry.endpoint
        activeDestination = destination?.endpoint ?? 0
        if mpk {
            scheduleInitialProgramQuery(generation: generation)
        }
        enqueueMain([], stateChanged: true)
        return true
    }

    private func clearConnectionStateAfterFailedConnect() {
        var taskToCancel: Task<Void, Never>?
        emitLock.lock()
        stateLock.lock()
        ingestEndpoint = 0
        activeDevice = nil
        activeDeviceName = nil
        activeIsMPK = false
        programName = nil
        map = nil
        hasCustomBindings = false
        programLoadedGeneration = nil
        connectionGeneration &+= 1
        taskToCancel = queryTask
        queryTask = nil
        stateLock.unlock()
        emitLock.unlock()
        taskToCancel?.cancel()
        enqueueMain([], stateChanged: true)
    }

    private func disconnectOnQueue() {
        let source = connectedEndpoint
        if source != 0, inputPort != 0 {
            MIDIPortDisconnectSource(inputPort, source)
        }
        connectedEndpoint = 0
        activeDestination = 0

        emitLock.lock()
        stateLock.lock()
        let wasActive = ingestEndpoint != 0 || activeDevice != nil
        ingestEndpoint = 0
        var events = processor.releaseHeldEvents()
        if wasActive {
            events.append(.disconnected)
        }
        processor = .generic()
        activeDevice = nil
        activeDeviceName = nil
        activeIsMPK = false
        programName = nil
        map = nil
        hasCustomBindings = false
        programLoadedGeneration = nil
        queryGate.reset()
        connectionGeneration &+= 1
        let taskToCancel = queryTask
        queryTask = nil
        stateLock.unlock()

        let realtime = realtimeProvider?()
        for event in events {
            realtime?(event)
        }
        enqueueMain(events, stateChanged: wasActive)
        emitLock.unlock()
        taskToCancel?.cancel()
    }

    private func matchingDestination(for source: SourceEntry,
                                     in destinations: [DestinationEntry]) -> DestinationEntry? {
        if source.deviceUniqueID != 0,
           let match = destinations.first(where: { $0.deviceUniqueID == source.deviceUniqueID }) {
            return match
        }
        let name = source.info.name
        if let exact = destinations.first(where: {
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }) {
            return exact
        }
        if Self.isMPKName(name),
           let mpk = destinations.first(where: { Self.isMPKName($0.name) }) {
            return mpk
        }
        return nil
    }

    private func discoveredSources() -> [SourceEntry] {
        let count = Int(MIDIGetNumberOfSources())
        var entries: [SourceEntry] = []
        entries.reserveCapacity(count)
        for index in 0..<count {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0 else { continue }
            entries.append(SourceEntry(
                endpoint: endpoint,
                info: Self.deviceInfo(for: endpoint),
                deviceUniqueID: Self.deviceUniqueID(for: endpoint)
            ))
        }
        return entries
    }

    private func discoveredDestinations() -> [DestinationEntry] {
        let count = Int(MIDIGetNumberOfDestinations())
        var entries: [DestinationEntry] = []
        entries.reserveCapacity(count)
        for index in 0..<count {
            let endpoint = MIDIGetDestination(index)
            guard endpoint != 0 else { continue }
            entries.append(DestinationEntry(
                endpoint: endpoint,
                name: Self.endpointName(for: endpoint) ?? "",
                deviceUniqueID: Self.deviceUniqueID(for: endpoint)
            ))
        }
        return entries
    }

    private static func isMPKName(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("MPK mini")
    }

    private static func deviceInfo(for endpoint: MIDIEndpointRef) -> MIDIDeviceInfo {
        var uniqueID: Int32 = 0
        if MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID) != noErr {
            uniqueID = Int32(truncatingIfNeeded: endpoint)
        }
        var offline: Int32 = 0
        MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyOffline, &offline)
        return MIDIDeviceInfo(
            id: uniqueID,
            name: endpointName(for: endpoint) ?? String(localized: "未知 MIDI 设备"),
            isOnline: offline == 0
        )
    }

    private static func endpointName(for endpoint: MIDIEndpointRef) -> String? {
        for property in [kMIDIPropertyDisplayName, kMIDIPropertyName] {
            var value: Unmanaged<CFString>?
            if MIDIObjectGetStringProperty(endpoint, property, &value) == noErr,
               let value {
                let string = value.takeRetainedValue() as String
                if !string.isEmpty { return string }
            }
        }
        return nil
    }

    private static func deviceUniqueID(for endpoint: MIDIEndpointRef) -> Int32 {
        var entity: MIDIEntityRef = 0
        guard MIDIEndpointGetEntity(endpoint, &entity) == noErr, entity != 0 else { return 0 }
        var device: MIDIDeviceRef = 0
        guard MIDIEntityGetDevice(entity, &device) == noErr, device != 0 else { return 0 }
        var uniqueID: Int32 = 0
        guard MIDIObjectGetIntegerProperty(device, kMIDIPropertyUniqueID, &uniqueID) == noErr else {
            return 0
        }
        return uniqueID
    }

    // MARK: - Program queries

    private func scheduleInitialProgramQuery(generation: UInt64) {
        let task = Task.detached(priority: .utility) { [weak self] in
            let delays = [40, 200, 500, 900]
            for delay in delays {
                try? await Task.sleep(for: .milliseconds(delay))
                if Task.isCancelled { return }
                guard let self else { return }
                if self.hasProgramLoaded(generation: generation) { return }
                self.requestProgramQuery(force: true, generation: generation)
            }
        }
        stateLock.lock()
        queryTask?.cancel()
        queryTask = task
        stateLock.unlock()
    }

    private func hasProgramLoaded(generation: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return connectionGeneration != generation || programLoadedGeneration == generation
    }

    private func requestProgramQuery(force: Bool, generation: UInt64? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        var shouldSend = false
        var targetGeneration: UInt64?

        stateLock.lock()
        if activeIsMPK, ingestEndpoint != 0 {
            if force {
                if let generation, connectionGeneration == generation,
                   programLoadedGeneration != generation {
                    queryGate.record(at: now)
                    shouldSend = true
                    targetGeneration = generation
                }
            } else if queryGate.allow(at: now) {
                shouldSend = true
                targetGeneration = connectionGeneration
            }
        }
        stateLock.unlock()

        guard shouldSend, let targetGeneration else { return }
        controlQueue.async { [weak self] in
            self?.sendProgramQueryOnQueue(generation: targetGeneration)
        }
    }

    private func sendProgramQueryOnQueue(generation: UInt64) {
        stateLock.lock()
        queryPending = false
        let valid = connectionGeneration == generation && activeIsMPK && ingestEndpoint != 0
        stateLock.unlock()
        guard isRunning, connectedEndpoint != 0, activeDestination != 0, valid else { return }
        sendSysEx(MPKProgram.query(program: 0), to: activeDestination)
    }

    private func sendSysEx(_ bytes: [UInt8], to destination: MIDIEndpointRef) {
        guard outputPort != 0, destination != 0 else { return }
        let capacity = 1024
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: capacity,
            alignment: MemoryLayout<MIDIPacketList>.alignment
        )
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
        let packet = MIDIPacketListInit(list)
        _ = bytes.withUnsafeBufferPointer { buffer in
            MIDIPacketListAdd(list, capacity, packet, 0, buffer.count, buffer.baseAddress!)
        }
        MIDISend(outputPort, destination, list)
    }

    // MARK: - Incoming packets (CoreMIDI thread)

    fileprivate func receive(packetList: UnsafePointer<MIDIPacketList>) {
        let count = Int(packetList.pointee.numPackets)
        guard count > 0 else { return }
        let packetOffset = MemoryLayout<MIDIPacketList>.offset(of: \.packet) ?? 4
        let dataOffset = MemoryLayout<MIDIPacket>.offset(of: \.data) ?? 10

        // Fast-path skip pure clock/active-sensing packets (0xF8...0xFE) without locking.
        var hasActionableBytes = false
        var probe = UnsafeMutableRawPointer(mutating: packetList).advanced(by: packetOffset)
            .assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<count {
            let length = Int(probe.pointee.length)
            if length > 0 {
                let bytes = UnsafeRawBufferPointer(
                    start: UnsafeRawPointer(probe).advanced(by: dataOffset),
                    count: length
                )
                for byte in bytes where byte < 0xF8 || byte == 0xFF {
                    hasActionableBytes = true
                    break
                }
                if hasActionableBytes { break }
            }
            probe = MIDIPacketNext(probe)
        }
        guard hasActionableBytes else { return }

        emitLock.lock()
        stateLock.lock()
        guard ingestEndpoint != 0 else {
            stateLock.unlock()
            emitLock.unlock()
            return
        }

        var result = MIDIProcessResult()
        var packet = UnsafeMutableRawPointer(mutating: packetList).advanced(by: packetOffset)
            .assumingMemoryBound(to: MIDIPacket.self)
        for _ in 0..<count {
            let length = Int(packet.pointee.length)
            if length > 0 {
                let bytes = UnsafeRawBufferPointer(
                    start: UnsafeRawPointer(packet).advanced(by: dataOffset),
                    count: length
                )
                result.merge(processor.ingest(bytes))
            }
            packet = MIDIPacketNext(packet)
        }

        var programInstalled = false
        var taskToCancel: Task<Void, Never>?
        if let program = result.program {
            programInstalled = true
            programLoadedGeneration = connectionGeneration
            programName = program.name
            map = processor.effectiveMap
            queryGate.reset()
            queryPending = false
            taskToCancel = queryTask
            queryTask = nil
        }

        if result.learned != nil {
            learnTarget = nil
            hasCustomBindings = !processor.layer.isEmpty
            if !activeIsMPK || programLoadedGeneration == connectionGeneration {
                map = processor.effectiveMap
            }
            if let deviceName = activeDeviceName {
                let layer = processor.layer
                let defaults = self.defaults
                controlQueue.async {
                    MIDIBindingStore.save(layer, for: deviceName, defaults: defaults)
                }
            }
        }

        var queryGeneration: UInt64?
        if result.needsProgramQuery, !programInstalled, activeIsMPK, !queryPending {
            let now = ProcessInfo.processInfo.systemUptime
            if queryGate.allow(at: now) {
                queryPending = true
                queryGeneration = connectionGeneration
            }
        }

        let events = result.events
        let stateChanged = programInstalled || result.learned != nil
        stateLock.unlock()

        let realtime = realtimeProvider?()
        for event in events {
            realtime?(event)
        }
        enqueueMain(events, stateChanged: stateChanged)
        emitLock.unlock()

        taskToCancel?.cancel()
        if let queryGeneration {
            controlQueue.async { [weak self] in
                self?.sendProgramQueryOnQueue(generation: queryGeneration)
            }
        }
    }

    // MARK: - Main-thread delivery

    func enqueueMain(_ events: [MIDIControlEvent], stateChanged: Bool) {
        guard !events.isEmpty || stateChanged else { return }
        mainLock.lock()
        for event in events {
            if case .knob(let index, let value, let delta) = event,
               case .knob(let lastIndex, _, let lastDelta) = pendingMainEvents.last,
               index == lastIndex {
                pendingMainEvents[pendingMainEvents.count - 1] = .knob(
                    index: index,
                    value: value,
                    delta: lastDelta + delta
                )
            } else {
                pendingMainEvents.append(event)
            }
        }
        if stateChanged { stateDirty = true }
        let shouldSchedule = !mainDrainScheduled
        if shouldSchedule { mainDrainScheduled = true }
        let scheduler = shouldSchedule ? drainScheduler : nil
        mainLock.unlock()
        scheduler?()
    }
}

private func samplerMIDIReadProc(
    packetList: UnsafePointer<MIDIPacketList>,
    readProcRefCon: UnsafeMutableRawPointer?,
    srcConnRefCon: UnsafeMutableRawPointer?
) {
    guard let readProcRefCon else { return }
    let engine = Unmanaged<MIDIEngine>.fromOpaque(readProcRefCon).takeUnretainedValue()
    engine.receive(packetList: packetList)
}
