import Foundation
import Observation
import os

public enum SamplerPage: String, CaseIterable, Sendable { case workbench, arrange, crate }

public enum RecordQuantize: Int, CaseIterable, Codable, Sendable { case off = 0, eighth = 480, sixteenth = 240, triplet = 160, thirtySecond = 120 }

public struct SamplerNotice: Identifiable, Equatable, Sendable {
    public enum Tone: Sendable { case info, success, failure }
    public let id = UUID()
    public var tone: Tone
    public var message: String
}

/// The document and every action on it. Views read state from here and call methods; they
/// never talk to the engine except to poll `engine.status()` for meters and playheads.
@MainActor
@Observable
public final class SamplerSession {
    @ObservationIgnored public let engine: SamplerEngine
    public let library: SampleLibrary
    public let midi: MIDIController
    public let recorder: MicRecorder
    public let deck = SourceDeck()
    @ObservationIgnored public weak var songProvider: SongSourceProviding?
    @ObservationIgnored public let store: ProjectStore

    // MARK: Document

    public private(set) var project: SamplerProject
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    @ObservationIgnored private var history: [SamplerProject] = []
    @ObservationIgnored private var future: [SamplerProject] = []
    @ObservationIgnored private var lastEdit: (key: String, at: Date)?
    /// Which editor each undo step belongs to, so ⌘Z walks back through both in order.
    private enum EditScope { case project, deck }
    @ObservationIgnored private var editOrder: [EditScope] = []
    @ObservationIgnored private var undoneOrder: [EditScope] = []

    // MARK: Interface state

    public var page: SamplerPage = .workbench {
        didSet {
            if page != oldValue {
                updateRouting()
                syncSongMode()
            }
        }
    }
    public private(set) var selectedPad = 0
    public var bank: Int { selectedPad / SamplerConstants.padsPerBank }
    public private(set) var selectedPatternID: UUID
    public var grid: StepGrid = .sixteenth
    /// Page of eight parameters shown on screen and on the MPK knobs.
    public var knobPage: KnobPage = .sample
    public var recordQuantize: RecordQuantize = .sixteenth
    public private(set) var isPlaying = false
    public private(set) var isRecording = false
    public private(set) var isDeckPlaying = false
    /// Slot waiting for the next bar, for the blinking pattern tab.
    public private(set) var queuedPatternID: UUID?
    public var isMetronomeOn = false { didSet { engine.setMetronome(isMetronomeOn) } }
    public var countInBeats = 4
    public var notice: SamplerNotice?
    public private(set) var engineError: String?
    /// Pads whose sample is missing on disk.
    public private(set) var missingPads: Set<Int> = []

    // MARK: Transient plumbing

    public typealias HitHandler = (PadHit) -> Void
    @ObservationIgnored private var hitHandlers: [UUID: HitHandler] = [:]
    @ObservationIgnored private var padSources: [Int: PadRenderSource] = [:]
    @ObservationIgnored private var padGeneration = Array(repeating: 0, count: SamplerConstants.padCount)
    @ObservationIgnored private var padTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var armTicks: [UUID: Double] = [:]
    @ObservationIgnored private var heldNotes: [HeldKey: (event: UUID, patternID: UUID, start: Double)] = [:]
    @ObservationIgnored private var autosaveTask: Task<Void, Never>?
    @ObservationIgnored private var deckTask: Task<Void, Never>?
    @ObservationIgnored private var deckRequest = 0
    @ObservationIgnored private var pump: Timer?
    private struct HeldKey: Hashable { var pad: Int; var semitones: Double }

    /// What the CoreMIDI thread needs to start a voice without waiting for the main thread.
    private struct LiveRouting: Sendable {
        var padOffset = 0
        var keyPad = 0
        var enabled = false
        var isCratePage = false
        // Where each held control started its voice. Changing bank or pad while holding
        // must still release the original one.
        var heldPads = [Int](repeating: -1, count: SamplerConstants.padsPerBank)
        var heldKeys = [Int](repeating: -1, count: 128)
    }
    @ObservationIgnored private let routing = OSAllocatedUnfairLock(initialState: LiveRouting())

    public init(library: SampleLibrary, engine: SamplerEngine? = nil, midi: MIDIController? = nil,
                recorder: MicRecorder? = nil, project: SamplerProject? = nil) {
        self.library = library
        self.engine = engine ?? SamplerEngine()
        self.midi = midi ?? MIDIController()
        self.recorder = recorder ?? MicRecorder()
        store = ProjectStore(root: library.root)
        let project = project ?? SamplerProject(name: String(localized: "未命名工程"))
        self.project = project
        selectedPatternID = project.patterns[0].id
        deck.onNewEdit = { [weak self] in self?.noteEdit(.deck) }
        library.onAssetsChanged = { [weak self] ids in
            self?.refreshPads(referencing: ids)
        }
        connectMIDI()
    }

    /// Reloads any pad whose assigned sample was deleted, restored, or modified.
    public func refreshPads(referencing assetIDs: Set<UUID>) {
        guard !assetIDs.isEmpty else { return }
        for pad in project.pads.indices {
            if let id = project.pads[pad].assetID, assetIDs.contains(id) {
                reloadPad(pad)
            }
        }
    }

    // MARK: - Lifecycle

    /// Opens audio, MIDI and the library. Call when the sampler window appears.
    public func activate() async {
        if !library.isLoaded {
            await library.load()
            await library.installFactoryKitsIfNeeded()
            restoreLastProject()
        }
        startEngine()
        midi.start()
        routing.withLock { $0.enabled = true }
        if pump == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.pumpEngine() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pump = timer
        }
        pushWholeProject()
    }

    /// Silences everything and releases devices. Call when the window closes.
    public func deactivate() {
        routing.withLock { $0.enabled = false }
        stop()
        stopDeck()
        engine.allNotesOff()
        midi.stop()
        recorder.stopMonitoring()
        pump?.invalidate()
        pump = nil
        engine.stop()
        saveNow()
    }

    public func startEngine() {
        do {
            try engine.start()
            engineError = nil
        } catch {
            engineError = error.localizedDescription
        }
    }

    public func post(_ tone: SamplerNotice.Tone, _ message: String) {
        notice = SamplerNotice(tone: tone, message: message)
    }

    // MARK: - Editing

    /// Every document change goes through here. Edits sharing a `coalesce` key within 0.8 s
    /// become one undo step.
    public func edit(coalesce key: String? = nil, _ change: (inout SamplerProject) -> Void) {
        var next = project
        change(&next)
        guard next != project else { return }
        let now = Date()
        let merges = key != nil && lastEdit?.key == key && now.timeIntervalSince(lastEdit?.at ?? .distantPast) < 0.8
        if !merges {
            history.append(project)
            if history.count > 200 { history.removeFirst() }
            noteEdit(.project)
        }
        future.removeAll()
        lastEdit = key.map { ($0, now) }
        next.updatedAt = now
        apply(next)
    }

    public func undo() {
        guard let previous = history.popLast() else { return }
        future.append(project)
        lastEdit = nil
        apply(previous)
    }

    public func redo() {
        guard let next = future.popLast() else { return }
        history.append(project)
        lastEdit = nil
        apply(next)
    }

    private func noteEdit(_ scope: EditScope) {
        editOrder.append(scope)
        if editOrder.count > 400 { editOrder.removeFirst() }
        undoneOrder.removeAll()
    }

    /// Closes the current undo step. Call when a stroke or drag ends, so the next one starts
    /// its own step even if it follows at once.
    public func endGesture() { lastEdit = nil }

    public var canUndoAny: Bool { canUndo || deck.canUndo }
    public var canRedoAny: Bool { canRedo || deck.canRedo }

    /// Undoes the most recent change, whether it was made on the bench or in the project.
    public func undoLatest() {
        while let scope = editOrder.popLast() {
            guard scope == .deck ? deck.canUndo : canUndo else { continue }
            scope == .deck ? deck.undo() : undo()
            undoneOrder.append(scope)
            return
        }
        if canUndo { undo() } else if deck.canUndo { deck.undo() }
    }

    public func redoLatest() {
        while let scope = undoneOrder.popLast() {
            guard scope == .deck ? deck.canRedo : canRedo else { continue }
            scope == .deck ? deck.redo() : redo()
            editOrder.append(scope)
            return
        }
        if canRedo { redo() } else if deck.canRedo { deck.redo() }
    }

    private func apply(_ next: SamplerProject) {
        let old = project
        project = next
        canUndo = !history.isEmpty
        canRedo = !future.isEmpty
        if next.patternIndex(selectedPatternID) == nil {
            let oldIndex = old.patternIndex(selectedPatternID) ?? 0
            selectedPatternID = next.patterns[min(oldIndex, next.patterns.count - 1)].id
        }
        pushChanges(from: old)
        scheduleAutosave()
    }

    // MARK: - Engine sync

    func pushWholeProject() {
        engine.setTempo(project.bpm)
        engine.setSwing(project.swing)
        engine.setMaster(KernelMapping.master(project.master))
        engine.setMetronome(isMetronomeOn)
        for slot in 0..<SamplerConstants.maxPatterns {
            engine.setPattern(project.patterns.indices.contains(slot) ? project.patterns[slot] : nil, slot: slot)
        }
        engine.setSections(KernelMapping.sections(project))
        if let slot = project.patternIndex(selectedPatternID) { engine.selectPattern(slot: slot, immediately: true) }
        for pad in project.pads.indices { reloadPad(pad) }
        engine.setDeckBuffer(deck.buffer)
        syncSongMode()
        updateRouting()
    }

    private func pushChanges(from old: SamplerProject) {
        if old.bpm != project.bpm { engine.setTempo(project.bpm) }
        if old.swing != project.swing { engine.setSwing(project.swing) }
        if old.master != project.master { engine.setMaster(KernelMapping.master(project.master)) }
        let slots = max(old.patterns.count, project.patterns.count)
        for slot in 0..<slots {
            let before = old.patterns.indices.contains(slot) ? old.patterns[slot] : nil
            let after = project.patterns.indices.contains(slot) ? project.patterns[slot] : nil
            if before != after { engine.setPattern(after, slot: slot, armTicks: armTicks) }
        }
        if old.arrangement != project.arrangement || old.patterns.map(\.id) != project.patterns.map(\.id) {
            engine.setSections(KernelMapping.sections(project))
            if let slot = project.patternIndex(selectedPatternID) {
                engine.selectPattern(slot: slot, immediately: !isPlaying)
            }
        }
        for pad in project.pads.indices {
            let before = old.pads[pad], after = project.pads[pad]
            let tempoMatters = after.stretch == .tempoSync && old.bpm != project.bpm
            guard before != after || tempoMatters else { continue }
            if needsReload(before, after) || tempoMatters {
                reloadPad(pad)
            } else {
                refreshParams(pad)
            }
        }
    }

    private func needsReload(_ a: PadSettings, _ b: PadSettings) -> Bool {
        if a.assetID != b.assetID || a.stretch != b.stretch { return true }
        guard b.stretch == .tempoSync else { return false }
        return a.startFrame != b.startFrame || a.endFrame != b.endFrame
            || a.semitones != b.semitones || a.cents != b.cents
    }

    private func refreshParams(_ pad: Int) {
        let settings = project.pads[pad]
        guard var source = padSources[pad] else { return }
        let params = settings.stretch == .tempoSync && source.isStretched
            ? KernelMapping.params(settings, region: 0..<source.buffer.frameCount, includesTune: false)
            : KernelMapping.params(settings)
        source.params = SDPadParamsBox(params)
        padSources[pad] = source
        engine.setParams(params, pad: pad)
    }

    private func reloadPad(_ pad: Int) {
        padGeneration[pad] += 1
        let generation = padGeneration[pad]
        padTasks[pad]?.cancel()
        let settings = project.pads[pad]
        guard let assetID = settings.assetID else {
            padSources[pad] = nil
            missingPads.remove(pad)
            engine.setBuffer(nil, pad: pad)
            return
        }
        let bpm = project.bpm
        padTasks[pad] = Task { [weak self] in
            guard let self else { return }
            do {
                let original = try await library.buffer(for: assetID)
                var buffer = original
                var isStretched = false
                if settings.stretch == .tempoSync, let sourceBPM = library.asset(assetID)?.bpm, sourceBPM > 0 {
                    // Knob drags land here at display rate; only the settled value is rendered.
                    try await Task.sleep(for: .milliseconds(60))
                    buffer = try await Task.detached(priority: .userInitiated) {
                        try await TimeStretcher.render(original, range: settings.startFrame..<max(settings.endFrame, settings.startFrame + 1),
                                                       ratio: sourceBPM / bpm,
                                                       semitones: settings.semitones + settings.cents / 100)
                    }.value
                    isStretched = true
                }
                guard !Task.isCancelled, generation == padGeneration[pad] else { return }
                let name = padName(pad)
                padSources[pad] = PadRenderSource(buffer: buffer, params: SDPadParamsBox(SDPadParams()),
                                                  name: name, isStretched: isStretched)
                missingPads.remove(pad)
                refreshParams(pad)
                engine.setBuffer(buffer, pad: pad)
            } catch is CancellationError {
            } catch {
                guard generation == padGeneration[pad] else { return }
                padSources[pad] = nil
                missingPads.insert(pad)
                engine.setBuffer(nil, pad: pad)
            }
        }
    }

    private func syncSongMode() {
        let songMode = page == .arrange && !project.arrangement.isEmpty
        engine.setSongMode(songMode)
    }

    public var isSongMode: Bool { page == .arrange && !project.arrangement.isEmpty }

    // MARK: - Engine events

    public func onHit(_ handler: @escaping HitHandler) -> UUID {
        let id = UUID()
        hitHandlers[id] = handler
        return id
    }

    public func removeHitHandler(_ id: UUID) { hitHandlers[id] = nil }

    private func pumpEngine() {
        for hit in engine.drainHits() {
            for handler in hitHandlers.values { handler(hit) }
            guard hit.source != .sequencer else { continue }
            if !hit.isRelease, deck.isLiveChop, let frame = hit.deckFrame {
                deck.addMarker(at: deck.snapped(Int(frame), tolerance: Int(deck.sampleRate * 0.03)))
            }
            record(hit)
        }
        let status = engine.status()
        if isPlaying != status.playing, status.countInBeatsLeft == 0 {
            if isPlaying, status.songFinished { stop() }
        }
        let deckRunning = status.deckFrame >= 0
        if isDeckPlaying != deckRunning { isDeckPlaying = deckRunning }
        let queued = status.queuedPatternSlot >= 0 && Int(status.queuedPatternSlot) < project.patterns.count
            ? project.patterns[Int(status.queuedPatternSlot)].id : nil
        if queuedPatternID != queued { queuedPatternID = queued }
    }

    private func record(_ hit: PadHit) {
        guard isRecording, hit.transportPlaying, let slot = hit.patternSlot,
              project.patterns.indices.contains(slot) else { return }
        let pattern = project.patterns[slot]
        let held = HeldKey(pad: hit.pad, semitones: hit.semitones)
        if hit.isRelease {
            guard let open = heldNotes.removeValue(forKey: held) else { return }
            let length = max(Int(hit.absoluteTick - open.start), 30)
            edit(coalesce: "record") { project in
                guard let p = project.patternIndex(open.patternID),
                      let e = project.patterns[p].events.firstIndex(where: { $0.id == open.event }) else { return }
                project.patterns[p].events[e].duration = min(length, project.patterns[p].lengthTicks)
            }
            return
        }
        var tick = hit.tick
        if recordQuantize != .off {
            let step = Double(recordQuantize.rawValue)
            tick = (tick / step).rounded() * step
        }
        let event = NoteEvent(pad: hit.pad, tick: Int(tick) % pattern.lengthTicks,
                              velocity: hit.velocity, semitones: hit.semitones)
        // Quantising can move the note later than now; without this it would sound twice.
        armTicks[event.id] = hit.absoluteTick + Double(pattern.lengthTicks) / 2
        heldNotes[held] = (event.id, pattern.id, hit.absoluteTick)
        edit(coalesce: "record") { project in
            project.patterns[slot].events.removeAll {
                $0.pad == event.pad && $0.tick == event.tick && $0.semitones == event.semitones
            }
            project.patterns[slot].events.append(event)
        }
    }

    // MARK: - Transport

    public func togglePlay() { isPlaying ? stop() : play() }

    public func play() {
        stopDeck()
        songProvider?.pausePlayback()
        armTicks.removeAll()
        syncSongMode()
        engine.play(countInBeats: isRecording ? countInBeats : 0)
        isPlaying = true
    }

    public func stop() {
        guard isPlaying || isRecording else { return }
        engine.stopTransport()
        isPlaying = false
        isRecording = false
        heldNotes.removeAll()
        armTicks.removeAll()
        lastEdit = nil
    }

    /// Starts recording with a count-in, or punches in and out while running.
    public func toggleRecord() {
        guard !isSongMode else {
            post(.info, String(localized: "编排模式下不能录入，请先回到工作台"))
            return
        }
        if isRecording {
            isRecording = false
            heldNotes.removeAll()
            lastEdit = nil
        } else {
            isRecording = true
            lastEdit = nil
            if !isPlaying { play() }
        }
    }

    public func setBPM(_ bpm: Double) {
        let range = SamplerConstants.bpmRange
        edit(coalesce: "bpm") { $0.bpm = min(max((bpm * 10).rounded() / 10, range.lowerBound), range.upperBound) }
    }

    public func setSwing(_ swing: Double) {
        let range = SamplerConstants.swingRange
        edit(coalesce: "swing") { $0.swing = min(max(swing, range.lowerBound), range.upperBound) }
    }

    // MARK: - Pads

    public func padName(_ pad: Int) -> String {
        let settings = project.pads[pad]
        if let label = settings.label, !label.isEmpty { return label }
        if let id = settings.assetID, let asset = library.asset(id) { return asset.name }
        return "\(SamplerConstants.bankNames[pad / 16])\(pad % 16 + 1)"
    }

    public var hasSolo: Bool { project.pads.contains(where: \.solo) }

    public func selectPad(_ pad: Int) {
        guard project.pads.indices.contains(pad) else { return }
        selectedPad = pad
        updateRouting()
    }

    public func selectBank(_ bank: Int) {
        guard (0..<SamplerConstants.bankCount).contains(bank) else { return }
        selectPad(bank * SamplerConstants.padsPerBank + selectedPad % SamplerConstants.padsPerBank)
    }

    /// Plays a pad from the mouse or computer keyboard.
    public func hitPad(_ pad: Int, velocity: Double = 0.85, semitones: Double = 0) {
        engine.trigger(pad: pad, velocity: velocity, semitones: semitones, source: .ui)
    }

    public func releasePad(_ pad: Int, semitones: Double = 0) {
        engine.release(pad: pad, semitones: semitones, source: .ui)
    }

    public func editPad(_ pad: Int, coalesce key: String? = nil, _ change: (inout PadSettings) -> Void) {
        edit(coalesce: key.map { "pad.\(pad).\($0)" }) { change(&$0.pads[pad]) }
    }

    /// Puts a stored sample on one pad. Sound settings are kept, the region is reset.
    public func assign(_ asset: SampleAsset, to pad: Int, slice: Range<Int>? = nil) {
        let region = slice ?? asset.startFrame..<asset.endFrame
        editPad(pad) { settings in
            settings.assetID = asset.id
            settings.label = nil
            settings.startFrame = region.lowerBound
            settings.endFrame = region.upperBound
        }
        library.markUsed(asset.id)
    }

    /// Spreads a sample's slices over consecutive pads. Returns how many were placed.
    @discardableResult
    public func assignSlices(of asset: SampleAsset, startingAt pad: Int) -> Int {
        let ranges = asset.sliceRanges.prefix(SamplerConstants.padCount - pad)
        edit { project in
            for (offset, range) in ranges.enumerated() {
                let target = pad + offset
                project.pads[target].assetID = asset.id
                project.pads[target].label = asset.slices.isEmpty ? nil : "\(asset.name) \(offset + 1)"
                project.pads[target].startFrame = range.lowerBound
                project.pads[target].endFrame = range.upperBound
            }
        }
        library.markUsed(asset.id)
        return ranges.count
    }

    /// Loads a factory kit's voices, choke groups included, onto a bank.
    public func loadKit(_ assets: [SampleAsset], bank: Int, chokeGroups: [UUID: Int] = [:]) {
        edit { project in
            for (offset, asset) in assets.prefix(SamplerConstants.padsPerBank).enumerated() {
                let pad = bank * SamplerConstants.padsPerBank + offset
                var settings = PadSettings(colorIndex: offset / 2)
                settings.assetID = asset.id
                settings.startFrame = asset.startFrame
                settings.endFrame = asset.endFrame
                settings.chokeGroup = chokeGroups[asset.id] ?? 0
                project.pads[pad] = settings
            }
        }
    }

    public func clearPad(_ pad: Int) {
        edit { $0.pads[pad] = PadSettings(colorIndex: $0.pads[pad].colorIndex) }
    }

    public func swapPads(_ a: Int, _ b: Int) {
        guard a != b else { return }
        edit { project in
            project.pads.swapAt(a, b)
            for p in project.patterns.indices {
                for e in project.patterns[p].events.indices {
                    let pad = project.patterns[p].events[e].pad
                    if pad == a { project.patterns[p].events[e].pad = b }
                    else if pad == b { project.patterns[p].events[e].pad = a }
                }
            }
        }
    }

    public func copyPad(_ source: Int, to target: Int) {
        guard source != target else { return }
        edit { $0.pads[target] = $0.pads[source] }
    }

    // MARK: - Patterns

    public var selectedPattern: Pattern {
        project.patterns[project.patternIndex(selectedPatternID) ?? 0]
    }

    /// Switches at the next bar while playing, at once otherwise.
    public func selectPattern(_ id: UUID) {
        guard let slot = project.patternIndex(id) else { return }
        selectedPatternID = id
        engine.selectPattern(slot: slot, immediately: !isPlaying)
    }

    public func editPattern(coalesce key: String? = nil, _ change: (inout Pattern) -> Void) {
        let id = selectedPatternID
        edit(coalesce: key.map { "pattern.\(id).\($0)" }) { project in
            guard let index = project.patternIndex(id) else { return }
            change(&project.patterns[index])
        }
    }

    /// Turns a grid cell on or off. Returns the new state so a drag can paint it onward.
    @discardableResult
    public func toggleStep(pad: Int, step: Int, velocity: Double = 0.8) -> Bool {
        let isOn = selectedPattern.event(pad: pad, step: step, grid: grid) != nil
        setStep(pad: pad, step: step, on: !isOn, velocity: velocity)
        return !isOn
    }

    public func setStep(pad: Int, step: Int, on: Bool, velocity: Double = 0.8) {
        let grid = grid
        editPattern(coalesce: "paint") { pattern in
            let existing = pattern.events.filter { $0.pad == pad && pattern.step(of: $0, grid: grid) == step }
            if on, existing.isEmpty {
                pattern.events.append(NoteEvent(pad: pad, tick: step * grid.ticks, duration: grid.ticks, velocity: velocity))
            } else if !on {
                let ids = Set(existing.map(\.id))
                pattern.events.removeAll { ids.contains($0.id) }
            }
        }
    }

    public func editEvent(_ id: UUID, coalesce key: String? = nil, _ change: (inout NoteEvent) -> Void) {
        editPattern(coalesce: key.map { "\(id).\($0)" }) { pattern in
            guard let index = pattern.events.firstIndex(where: { $0.id == id }) else { return }
            change(&pattern.events[index])
            pattern.events[index].tick = min(max(pattern.events[index].tick, 0), pattern.lengthTicks - 1)
        }
    }

    public func addPattern(duplicating source: UUID? = nil) {
        guard project.patterns.count < SamplerConstants.maxPatterns else {
            post(.info, String(localized: "最多 \(SamplerConstants.maxPatterns) 个节奏型"))
            return
        }
        let original = source.flatMap { id in project.patterns.first { $0.id == id } }
        var used = Set(project.patterns.map(\.name))
        var name = ""
        outer: for letter in "ABCDEFGH" {
            for number in 1...4 {
                name = "\(letter)\(number)"
                if used.insert(name).inserted { break outer }
            }
        }
        var pattern = Pattern(name: name, colorIndex: project.patterns.count % 8, bars: original?.bars ?? 1)
        pattern.events = (original?.events ?? []).map { event in
            var copy = event
            copy.id = UUID()
            return copy
        }
        edit { $0.patterns.append(pattern) }
        selectPattern(pattern.id)
    }

    public func removePattern(_ id: UUID) {
        guard project.patterns.count > 1 else { return }
        edit { project in
            project.patterns.removeAll { $0.id == id }
            project.arrangement.removeAll { $0.patternID == id }
        }
    }

    /// Growing repeats the existing material; shrinking keeps later bars out of the way
    /// only through undo, so it drops them.
    public func setPatternBars(_ bars: Int) {
        guard [1, 2, 4, 8].contains(bars) else { return }
        editPattern { pattern in
            let oldLength = pattern.lengthTicks
            let source = pattern.events
            pattern.bars = bars
            if pattern.lengthTicks > oldLength, !source.isEmpty {
                for repeatIndex in 1..<(pattern.lengthTicks / oldLength) {
                    pattern.events += source.map { event in
                        var copy = event
                        copy.id = UUID()
                        copy.tick += repeatIndex * oldLength
                        return copy
                    }
                }
            } else {
                let length = pattern.lengthTicks
                pattern.events.removeAll { $0.tick >= length }
            }
        }
    }

    public func clearPattern(pad: Int? = nil) {
        editPattern { pattern in
            if let pad { pattern.events.removeAll { $0.pad == pad } } else { pattern.events.removeAll() }
        }
    }

    public func quantizePattern(to grid: StepGrid, strength: Double = 1) {
        editPattern { pattern in
            let length = pattern.lengthTicks
            for index in pattern.events.indices {
                let tick = Double(pattern.events[index].tick)
                let target = (tick / Double(grid.ticks)).rounded() * Double(grid.ticks)
                pattern.events[index].tick = Int((tick + (target - tick) * strength).rounded()) % length
            }
        }
    }

    // MARK: - Source deck

    public func loadCurrentSong() {
        guard let provider = songProvider, let song = provider.currentSong else {
            post(.info, SongSourceError.nothingPlaying.localizedDescription)
            return
        }
        let position = provider.playbackPosition
        beginDeckLoad(source: song) { progress in
            try await provider.fetchCurrentSong(progress: progress)
        } finish: { deck in
            let start = min(Int(position * deck.sampleRate), max(deck.frameCount - 1, 0))
            deck.cursor = start
        }
    }

    public func loadFile(_ url: URL) {
        let source = SourceInfo(kind: .imported, title: url.deletingPathExtension().lastPathComponent,
                                originalFileName: url.lastPathComponent)
        beginDeckLoad(source: source) { _ in
            await AudioMetadata.describe(url, fallback: source)
        } finish: { _ in }
    }

    /// Puts a stored sample back on the bench to change its boundaries or slices.
    public func openInDeck(_ asset: SampleAsset) {
        let coverURL = library.coverURL(for: asset.source)
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: asset.source, phase: .analyzing)
        deckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let artwork = await Task.detached(priority: .utility) {
                    coverURL.flatMap { try? Data(contentsOf: $0) }
                }.value
                let buffer = try await library.buffer(for: asset.id)
                guard request == deckRequest, !Task.isCancelled else { return }
                deck.artworkData = artwork
                await analyze(buffer, request: request) { deck in
                    deck.editingAssetID = asset.id
                    deck.setMarkers(asset.slices, selection: asset.startFrame..<asset.endFrame)
                    if let bpm = asset.bpm {
                        deck.tempo = TempoEstimate(bpm: bpm, confidence: 1, firstBeatFrame: Double(asset.startFrame))
                    }
                }
            } catch is CancellationError {
            } catch {
                guard request == deckRequest else { return }
                deck.phase = .failed(error.localizedDescription)
            }
        }
    }

    public func loadTake(_ take: SampleBuffer, title: String) {
        let source = SourceInfo(kind: .recorded, title: title, duration: take.duration)
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: source, phase: .analyzing)
        deckTask = Task { [weak self] in await self?.analyze(take, request: request) { _ in } }
    }

    private func beginDeckLoad(source: SourceInfo,
                               fetch: @escaping (@escaping @Sendable (Double?) -> Void) async throws -> FetchedSong,
                               finish: @escaping (SourceDeck) -> Void) {
        deckTask?.cancel()
        deckRequest += 1
        let request = deckRequest
        stopDeck()
        deck.reset(source: source, phase: .fetching(nil))
        let report: @Sendable (Double?) -> Void = { [weak self] value in
            Task { @MainActor in self?.deckProgressed(value, request: request) }
        }
        deckTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fetched = try await fetch(report)
                defer { if fetched.isTemporary { try? FileManager.default.removeItem(at: fetched.fileURL) } }
                guard request == deckRequest else { return }
                deck.source = fetched.source
                deck.artworkData = fetched.artworkData
                deck.phase = .analyzing
                let decoder = Task.detached(priority: .userInitiated) { try AudioFiles.decode(fetched.fileURL) }
                let buffer = try await withTaskCancellationHandler { try await decoder.value } onCancel: { decoder.cancel() }
                await analyze(buffer, request: request, finish: finish)
            } catch is CancellationError {
            } catch {
                guard request == deckRequest else { return }
                deck.phase = .failed(error.localizedDescription)
            }
        }
    }

    private func deckProgressed(_ value: Double?, request: Int) {
        guard request == deckRequest, case .fetching = deck.phase else { return }
        deck.phase = .fetching(value)
    }

    private func analyze(_ buffer: SampleBuffer, request: Int, finish: @escaping (SourceDeck) -> Void) async {
        let waveform = await Task.detached(priority: .userInitiated) { await WaveformPyramid.build(buffer) }.value
        guard request == deckRequest, !Task.isCancelled else { return }
        deck.setAudio(buffer, waveform: waveform)
        engine.setDeckBuffer(buffer)
        finish(deck)
        // Usable from here on; tempo, key and onsets fill in as they arrive.
        deck.phase = .ready
        let onsets = await Task.detached(priority: .userInitiated) { await MusicAnalysis.onsets(buffer) }.value
        guard request == deckRequest, !Task.isCancelled else { return }
        deck.onsets = onsets
        async let tempo = Task.detached(priority: .utility) { await MusicAnalysis.tempo(buffer, onsets: onsets) }.value
        async let key = Task.detached(priority: .utility) { await MusicAnalysis.key(buffer) }.value
        let (foundTempo, foundKey) = await (tempo, key)
        guard request == deckRequest, !Task.isCancelled else { return }
        if deck.tempo == nil { deck.tempo = foundTempo }
        deck.key = foundKey
    }

    public func setDeckBPM(_ bpm: Double) {
        deck.tempo = TempoEstimate(bpm: bpm, confidence: 1,
                                   firstBeatFrame: deck.tempo?.firstBeatFrame ?? Double(deck.cursor))
    }

    public func toggleDeck() { isDeckPlaying ? stopDeck() : playDeck() }

    /// Auditions the selection, or from the cursor to the end.
    public func playDeck(_ range: Range<Int>? = nil) {
        guard deck.isReady else { return }
        songProvider?.pausePlayback()
        let target = range ?? deck.selection ?? min(deck.cursor, max(deck.frameCount - 1, 0))..<deck.frameCount
        engine.playDeck(target, loop: deck.isLooping && (range != nil || deck.selection != nil))
    }

    public func stopDeck() { engine.stopDeck() }

    /// Keeps a running audition in step while the selection is dragged.
    public func deckSelectionChanged() {
        guard isDeckPlaying, let selection = deck.selection else { return }
        engine.setDeckRange(selection, loop: deck.isLooping)
    }

    public var suggestedSampleName: String {
        guard let source = deck.source else { return String(localized: "采样") }
        let existing = library.assets.filter { $0.source.sleeveKey == source.sleeveKey }.count
        return "\(source.title) \(existing + 1)"
    }

    /// Stores the active region with its markers. Re-saves in place when editing a sample.
    @discardableResult
    public func saveSample(name: String? = nil, tags: [String]? = nil) async -> SampleAsset? {
        guard let buffer = deck.buffer, let source = deck.source else { return nil }
        let region = deck.activeRegion
        let markers = deck.markers.filter { $0.frame > region.lowerBound && $0.frame < region.upperBound }
        if let id = deck.editingAssetID, let waveform = deck.waveform {
            let bpm = deck.tempo?.bpm
            library.update(id) { asset in
                asset.sourceOffset += Double(region.lowerBound - asset.startFrame) / asset.sampleRate
                asset.startFrame = region.lowerBound
                asset.endFrame = region.upperBound
                asset.slices = markers
                asset.bpm = bpm ?? asset.bpm
                asset.overview = waveform.overview(in: region, count: 96)
                if let name { asset.name = name }
                if let tags { asset.tags = tags }
            }
            post(.success, String(localized: "已更新采样"))
            return library.asset(id)
        }
        do {
            let asset = try await library.add(SampleDraft(
                name: name ?? suggestedSampleName, source: source, buffer: buffer, region: region,
                slices: markers, bpm: deck.tempo?.bpm, key: deck.key?.key, tags: tags ?? [],
                artworkData: deck.artworkData))
            post(.success, String(localized: "已存入唱片箱：\(asset.name)"))
            return asset
        } catch {
            post(.failure, error.localizedDescription)
            return nil
        }
    }

    /// Saves the active region and lays its slices out from `pad`.
    public func sendSlicesToPads(startingAt pad: Int? = nil) async {
        guard let asset = await saveSample() else { return }
        let start = pad ?? bank * SamplerConstants.padsPerBank
        let count = assignSlices(of: asset, startingAt: start)
        if asset.sliceRanges.count > count {
            post(.info, String(localized: "打击垫只放得下前 \(count) 个切片"))
        }
    }

    // MARK: - Import

    /// Files dropped on a pad: stored in the library, then placed from that pad on.
    public func importFiles(_ urls: [URL], toPad pad: Int? = nil) async {
        let report = await library.importFiles(urls)
        if let pad {
            for (offset, asset) in report.added.enumerated() where pad + offset < SamplerConstants.padCount {
                assign(asset, to: pad + offset)
            }
        }
        if let failure = report.failures.first {
            post(.failure, report.failures.count == 1
                 ? String(localized: "\(failure.name) 导入失败：\(failure.reason)")
                 : String(localized: "\(report.failures.count) 个文件导入失败"))
        } else if !report.added.isEmpty {
            post(.success, String(localized: "已导入 \(report.added.count) 个采样"))
        }
    }

    // MARK: - Export

    public func export(_ request: ExportRequest, to directory: URL,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        while true {
            let pending = Array(padTasks.values)
            let snapshotGenerations = padGeneration
            for task in pending { await task.value }
            if padGeneration == snapshotGenerations { break }
        }
        var sources = padSources
        for pad in sources.keys { sources[pad]?.name = padName(pad) }
        let project = project
        let pads = sources
        let worker = Task.detached(priority: .userInitiated) {
            try await ProjectExporter.export(project, pads: pads, request: request, to: directory, progress: progress)
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // MARK: - Projects

    private static let lastProjectKey = "sampler.lastProjectID"

    private func restoreLastProject() {
        guard let text = UserDefaults.standard.string(forKey: Self.lastProjectKey), let id = UUID(uuidString: text),
              let saved = try? store.load(id) else {
            applyStarterKit()
            return
        }
        adopt(saved)
    }

    private func applyStarterKit() {
        let factory = library.assets.filter { $0.source.kind == .factory }
        guard project.pads.allSatisfy(\.isEmpty), let first = factory.map(\.source.album).sorted().first else { return }
        let kit = factory.filter { $0.source.album == first }.sorted { $0.sourceOffset < $1.sourceOffset }
        loadKit(kit, bank: 0)
        history.removeAll()
        canUndo = false
    }

    private func adopt(_ next: SamplerProject) {
        stop()
        project = next
        history.removeAll()
        future.removeAll()
        canUndo = false
        canRedo = false
        lastEdit = nil
        selectedPatternID = next.patterns[0].id
        selectedPad = 0
        UserDefaults.standard.set(next.id.uuidString, forKey: Self.lastProjectKey)
        pushWholeProject()
    }

    public func newProject() {
        saveNow()
        adopt(SamplerProject(name: String(localized: "未命名工程")))
        applyStarterKit()
    }

    public func openProject(_ id: UUID) {
        saveNow()
        do { adopt(try store.load(id)) } catch { post(.failure, error.localizedDescription) }
    }

    public func renameProject(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit { $0.name = trimmed }
    }

    public func duplicateProject() {
        saveNow()
        var copy = project
        copy.id = UUID()
        copy.name = String(localized: "\(project.name) 副本")
        copy.createdAt = Date()
        adopt(copy)
        saveNow()
    }

    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    public func saveNow() {
        autosaveTask?.cancel()
        autosaveTask = nil
        guard library.isLoaded else { return }
        store.save(project)
        UserDefaults.standard.set(project.id.uuidString, forKey: Self.lastProjectKey)
    }

    /// Blocks until everything is on disk. Call before the app quits.
    public func flush() {
        saveNow()
        store.flush()
        library.flush()
    }

    // MARK: - MIDI

    private func updateRouting() {
        let offset = bank * SamplerConstants.padsPerBank
        let keyPad = selectedPad
        let crateActive = page == .crate
        routing.withLock {
            $0.padOffset = offset
            $0.keyPad = keyPad
            $0.isCratePage = crateActive
        }
    }

    private func connectMIDI() {
        let routing = routing
        let engine = engine
        midi.realtimeHandler = { event in
            guard routing.withLock({ $0.enabled }) else { return }
            switch event {
            case .padDown(let index, let velocity):
                let pad = routing.withLock { live -> Int in
                    guard !live.isCratePage, live.heldPads.indices.contains(index) else { return -1 }
                    live.heldPads[index] = live.padOffset + index
                    return live.heldPads[index]
                }
                if pad >= 0 { engine.trigger(pad: pad, velocity: velocity, source: .midi) }
            case .padUp(let index):
                let pad = routing.withLock { live -> Int in
                    guard live.heldPads.indices.contains(index) else { return -1 }
                    defer { live.heldPads[index] = -1 }
                    return live.heldPads[index]
                }
                if pad >= 0 { engine.release(pad: pad, source: .midi) }
            case .keyDown(let note, let velocity):
                let pad = routing.withLock { live -> Int in
                    guard live.heldKeys.indices.contains(note) else { return -1 }
                    live.heldKeys[note] = live.keyPad
                    return live.keyPad
                }
                if pad >= 0 { engine.trigger(pad: pad, velocity: velocity, semitones: Double(note - 60), source: .midi) }
            case .keyUp(let note):
                let pad = routing.withLock { live -> Int in
                    guard live.heldKeys.indices.contains(note) else { return -1 }
                    defer { live.heldKeys[note] = -1 }
                    return live.heldKeys[note]
                }
                if pad >= 0 { engine.release(pad: pad, semitones: Double(note - 60), source: .midi) }
            case .joystickX(let value):
                engine.setBend(semitones: value * 2)
            case .disconnected:
                let (padsToRelease, keysToRelease) = routing.withLock { live -> ([Int], [(Int, Int)]) in
                    var pads: [Int] = []
                    for i in live.heldPads.indices where live.heldPads[i] >= 0 {
                        pads.append(live.heldPads[i])
                        live.heldPads[i] = -1
                    }
                    var keys: [(Int, Int)] = []
                    for note in live.heldKeys.indices where live.heldKeys[note] >= 0 {
                        keys.append((live.heldKeys[note], note))
                        live.heldKeys[note] = -1
                    }
                    return (pads, keys)
                }
                for pad in padsToRelease { engine.release(pad: pad, source: .midi) }
                for (pad, note) in keysToRelease {
                    engine.release(pad: pad, semitones: Double(note - 60), source: .midi)
                }
                engine.setBend(semitones: 0)
            default:
                break
            }
        }
        midi.onEvent = { [weak self] event in self?.handleMIDI(event) }
    }

    /// Set by the crate while it is on screen, so knobs and pads browse records there.
    @ObservationIgnored public var crateControl: ((MIDIControlEvent) -> Bool)?
    @ObservationIgnored private var crateControlToken: UUID?

    /// Registers a crate MIDI handler and returns an ownership token so overlapping page
    /// transitions cannot clear a newer view's handler.
    @discardableResult
    public func registerCrateControl(_ handler: @escaping (MIDIControlEvent) -> Bool) -> UUID {
        let token = UUID()
        crateControlToken = token
        crateControl = handler
        return token
    }

    public func unregisterCrateControl(_ token: UUID) {
        guard crateControlToken == token else { return }
        crateControlToken = nil
        crateControl = nil
    }

    /// Fires for every message from the controller, knobs and joystick included.
    @ObservationIgnored public var onMIDIActivity: (() -> Void)?

    private func handleMIDI(_ event: MIDIControlEvent) {
        if event != .disconnected { onMIDIActivity?() }
        if page == .crate, crateControl?(event) == true { return }
        switch event {
        case .padDown(let index, _):
            selectPad(bank * SamplerConstants.padsPerBank + index)
        case .knob(let index, let value, let delta):
            turnKnob(index, value: value, delta: delta)
        case .joystickY(let value):
            // A performance gesture that springs back, so it stays out of the document and undo.
            var master = project.master
            master.djFilter = min(max(master.djFilter + value, -1), 1)
            engine.setMaster(KernelMapping.master(master))
        case .disconnected:
            engine.setBend(semitones: 0)
            engine.setMaster(KernelMapping.master(project.master))
        default:
            break
        }
    }

    /// Endless encoders report absolute positions that know nothing about on-screen changes.
    /// The move is scaled by the distance left on each side, so values never jump and both
    /// reach their limits together.
    private func turnKnob(_ index: Int, value: Double, delta: Double) {
        guard let parameter = knobPage.parameters[safe: index], delta != 0 else {
            return
        }
        let current = parameter.normalized(in: self)
        let previous = value - delta
        let next: Double
        if delta > 0 {
            next = previous >= 1 ? 1 : current + (1 - current) * delta / (1 - previous)
        } else {
            next = previous <= 0 ? 0 : current + current * delta / previous
        }
        parameter.setNormalized(min(max(next, 0), 1), in: self)
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
