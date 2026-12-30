import AVFoundation
import CoreAudio
import Foundation
import Observation

public struct AudioInputDevice: Identifiable, Hashable, Sendable {
    /// CoreAudio device UID, stable across reconnects.
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public enum MicRecorderError: LocalizedError {
    case permissionDenied
    case noInput
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied: return String(localized: "没有麦克风权限，请在系统设置的“隐私与安全性”中开启")
        case .noInput: return String(localized: "没有可用的录音设备")
        case .failed(let reason): return String(localized: "录音失败：\(reason)")
        }
    }
}

@MainActor
@Observable
public final class MicRecorder {
    public enum State: Equatable { case idle, monitoring, armed, recording }

    public private(set) var state: State = .idle
    public private(set) var devices: [AudioInputDevice] = []
    public var selectedDeviceID: String? {
        didSet {
            guard !suppressSelectionUpdate, oldValue != selectedDeviceID else { return }
            guard state == .monitoring,
                  let deviceID = selectedDeviceID.flatMap({ deviceRecords[$0] }),
                  let uid = selectedDeviceID else { return }
            reopenMonitoring(deviceID: deviceID, deviceUID: uid)
        }
    }
    /// Seconds recorded so far.
    public private(set) var elapsed: TimeInterval = 0
    /// Set to true when capture ends automatically (e.g. max duration or device removal) with audio ready.
    public private(set) var hasCompletedTake = false
    /// When armed, recording begins once the input crosses this level.
    public var thresholdDb: Double = -36 {
        didSet { processor?.setThresholdDb(thresholdDb) }
    }
    public static let maximumDuration: TimeInterval = 300

    /// Linear peak, polled by the level meter each frame. Any thread.
    @ObservationIgnored public nonisolated var inputPeak: Float { meter.peak }

    /// Rolling peaks of the current take for the live waveform, newest last. Any thread.
    public nonisolated func livePeaks() -> [Float] { meter.livePeaks() }

    @ObservationIgnored private nonisolated let meter = RecorderMeter()
    @ObservationIgnored private nonisolated(unsafe) var engine: AVAudioEngine?
    @ObservationIgnored private nonisolated(unsafe) var processor: CaptureProcessor?
    @ObservationIgnored private nonisolated(unsafe) var tapInstalled = false
    @ObservationIgnored private nonisolated(unsafe) var configObserver: NSObjectProtocol?
    @ObservationIgnored private var deviceRecords: [String: AudioDeviceID] = [:]
    @ObservationIgnored private var deviceObserver: DeviceChangeObserver?
    @ObservationIgnored private var openDeviceUID: String?
    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTake: SampleBuffer?
    @ObservationIgnored private var captureEndedForTake = false
    @ObservationIgnored private var suppressSelectionUpdate = false
    @ObservationIgnored private var takeID: UInt64 = 0

    public init() {}

    public func refreshDevices() {
        ensureDeviceObserver()
        let records = AudioInputDevices.query()
        var map: [String: AudioDeviceID] = [:]
        map.reserveCapacity(records.count)
        for record in records {
            map[record.device.id] = record.deviceID
        }
        deviceRecords = map
        devices = records.map(\.device)

        if selectedDeviceID == nil || selectedDeviceID.flatMap({ map[$0] }) == nil {
            suppressSelectionUpdate = true
            selectedDeviceID = devices.first?.id
            suppressSelectionUpdate = false
        }
        if let openDeviceUID, map[openDeviceUID] == nil {
            handleOpenDeviceDisappeared()
        }
    }

    /// Asks for microphone access on first use, then opens the input for metering only.
    public func startMonitoring() async throws {
        if state == .monitoring, engine != nil {
            refreshDevices()
            if state == .monitoring, engine?.isRunning == true {
                return
            }
        }
        if state == .armed || state == .recording { return }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            break
        case .notDetermined:
            let granted = await Self.requestMicrophoneAccess()
            guard granted else { throw MicRecorderError.permissionDenied }
        case .denied, .restricted:
            throw MicRecorderError.permissionDenied
        @unknown default:
            throw MicRecorderError.permissionDenied
        }

        refreshDevices()
        guard let uid = selectedDeviceID, let deviceID = deviceRecords[uid] else {
            throw MicRecorderError.noInput
        }
        do {
            try openInput(deviceID: deviceID, deviceUID: uid)
        } catch let error as MicRecorderError {
            throw error
        } catch {
            throw MicRecorderError.failed(error.localizedDescription)
        }
        state = .monitoring
        elapsed = 0
        pendingTake = nil
        hasCompletedTake = false
        captureEndedForTake = false
        startWatchLoop()
    }

    public func stopMonitoring() {
        cancel()
    }

    /// `waitForSignal` arms the recorder; otherwise it starts at once. Keeps 50 ms of
    /// pre-roll so the attack that crossed the threshold is not lost.
    public func start(waitForSignal: Bool) throws {
        if state == .armed || state == .recording {
            throw MicRecorderError.failed(String(localized: "当前音频录制尚未结束"))
        }
        guard let processor, engine != nil, openDeviceUID != nil, engine?.isRunning == true else {
            throw MicRecorderError.noInput
        }
        pendingTake = nil
        hasCompletedTake = false
        captureEndedForTake = false
        elapsed = 0
        meter.reset()
        takeID &+= 1
        processor.setThresholdDb(thresholdDb)
        if waitForSignal {
            processor.arm(takeID: takeID, thresholdDb: thresholdDb)
            state = .armed
        } else {
            processor.recordImmediately(takeID: takeID)
            state = .recording
        }
        startWatchLoop()
    }

    /// Ends the take. `nil` when nothing was captured.
    public func finish() async -> SampleBuffer? {
        if let pending = pendingTake {
            stopWatchLoop()
            pendingTake = nil
            hasCompletedTake = false
            closeInput()
            state = .idle
            elapsed = 0
            captureEndedForTake = false
            meter.reset()
            return pending
        }
        guard state == .recording || state == .armed else { return nil }
        stopWatchLoop()

        let wasRecording = state == .recording
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        let activeEngine = engine
        let activeProcessor = processor
        let hadTap = tapInstalled
        engine = nil
        processor = nil
        tapInstalled = false
        openDeviceUID = nil
        activeProcessor?.halt()
        if let activeEngine {
            if hadTap { activeEngine.inputNode.removeTap(onBus: 0) }
            activeEngine.stop()
            activeEngine.reset()
        }
        activeProcessor?.waitForCallbacksToFinish()

        let buffer: SampleBuffer?
        if wasRecording, let activeProcessor, activeProcessor.capturedFrameCount > 0 {
            buffer = activeProcessor.makeSampleBuffer()
        } else {
            buffer = nil
        }
        state = .idle
        elapsed = 0
        captureEndedForTake = false
        meter.reset()
        return buffer
    }

    public func cancel() {
        stopWatchLoop()
        pendingTake = nil
        hasCompletedTake = false
        captureEndedForTake = false
        closeInput()
        state = .idle
        elapsed = 0
        meter.reset()
    }

    // MARK: Input

    private func openInput(deviceID: AudioDeviceID, deviceUID: String) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        do {
            try input.auAudioUnit.setDeviceID(deviceID)
        } catch {
            throw MicRecorderError.failed(error.localizedDescription)
        }
        var format = input.outputFormat(forBus: 0)
        if format.sampleRate <= 0 || format.channelCount == 0 {
            format = input.inputFormat(forBus: 0)
        }
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw MicRecorderError.noInput
        }
        let tapFormat: AVAudioFormat
        if format.commonFormat == .pcmFormatFloat32 {
            tapFormat = format
        } else if let converted = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: format.sampleRate,
            channels: format.channelCount,
            interleaved: false
        ) {
            tapFormat = converted
        } else {
            throw MicRecorderError.failed(String(localized: "无法读取输入设备的音频格式"))
        }

        let processor = CaptureProcessor(
            sampleRate: format.sampleRate,
            maximumDuration: Self.maximumDuration,
            preRollSeconds: 0.05,
            meter: meter
        )
        processor.setThresholdDb(thresholdDb)
        meter.reset()
        input.installTap(onBus: 0, bufferSize: 1_024, format: tapFormat) { [processor] buffer, _ in
            processor.process(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
            throw MicRecorderError.failed(error.localizedDescription)
        }
        self.engine = engine
        self.processor = processor
        tapInstalled = true
        openDeviceUID = deviceUID
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleConfigurationChange()
            }
        }
    }

    private func handleConfigurationChange() {
        guard let uid = openDeviceUID, let deviceID = deviceRecords[uid] else {
            handleOpenDeviceDisappeared()
            return
        }
        if state == .recording {
            endCapturePreservingTake()
        } else if state == .monitoring {
            reopenMonitoring(deviceID: deviceID, deviceUID: uid)
        } else {
            cancel()
        }
    }

    private func closeInput() {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        let activeEngine = engine
        let activeProcessor = processor
        let hadTap = tapInstalled
        engine = nil
        processor = nil
        tapInstalled = false
        openDeviceUID = nil
        activeProcessor?.halt()
        if let activeEngine {
            if hadTap { activeEngine.inputNode.removeTap(onBus: 0) }
            activeEngine.stop()
            activeEngine.reset()
        }
        activeProcessor?.waitForCallbacksToFinish()
    }

    private func reopenMonitoring(deviceID: AudioDeviceID, deviceUID: String) {
        stopWatchLoop()
        closeInput()
        do {
            try openInput(deviceID: deviceID, deviceUID: deviceUID)
            state = .monitoring
            elapsed = 0
            startWatchLoop()
        } catch {
            state = .idle
        }
    }

    // MARK: State syncing

    private func startWatchLoop() {
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let intervalMs = self?.state == .monitoring ? 120 : 66
                try? await Task.sleep(for: .milliseconds(intervalMs))
                guard !Task.isCancelled, let self else { return }
                self.pump()
            }
        }
    }

    private func stopWatchLoop() {
        watchTask?.cancel()
        watchTask = nil
    }

    private func pump() {
        guard let processor, !captureEndedForTake else { return }
        switch state {
        case .armed:
            if processor.appliedTake == takeID, processor.phase == .recording {
                state = .recording
                elapsed = min(processor.capturedDuration, Self.maximumDuration)
            }
        case .recording:
            if processor.appliedTake == takeID {
                elapsed = min(processor.capturedDuration, Self.maximumDuration)
            }
            if processor.isLimitReached || elapsed >= Self.maximumDuration {
                endCapturePreservingTake()
            } else if engine?.isRunning == false {
                refreshDevices()
                if state == .recording, !captureEndedForTake, engine?.isRunning != true {
                    endCapturePreservingTake()
                }
            }
        case .monitoring:
            if engine?.isRunning == false {
                refreshDevices()
                if state == .monitoring, engine?.isRunning != true {
                    cancel()
                }
            }
        case .idle:
            stopWatchLoop()
        }
    }

    private func endCapturePreservingTake() {
        stopWatchLoop()
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        let activeEngine = engine
        let activeProcessor = processor
        let hadTap = tapInstalled
        engine = nil
        processor = nil
        tapInstalled = false
        openDeviceUID = nil
        activeProcessor?.halt()
        if let activeEngine {
            if hadTap { activeEngine.inputNode.removeTap(onBus: 0) }
            activeEngine.stop()
            activeEngine.reset()
        }
        activeProcessor?.waitForCallbacksToFinish()

        let preserved: SampleBuffer?
        if state == .recording, let activeProcessor, activeProcessor.capturedFrameCount > 0 {
            preserved = activeProcessor.makeSampleBuffer()
        } else {
            preserved = nil
        }
        pendingTake = preserved
        hasCompletedTake = preserved != nil
        elapsed = preserved.map { min($0.duration, Self.maximumDuration) } ?? 0
        captureEndedForTake = true
        meter.resetPeak()
        if preserved == nil {
            state = .idle
        }
    }

    // MARK: Devices

    private func ensureDeviceObserver() {
        guard deviceObserver == nil else { return }
        deviceObserver = DeviceChangeObserver { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshDevices()
            }
        }
    }

    private func handleOpenDeviceDisappeared() {
        if state == .recording {
            endCapturePreservingTake()
        } else {
            cancel()
        }
    }

    private static func requestMicrophoneAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    deinit {
        watchTask?.cancel()
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        processor?.halt()
        if let activeEngine = engine {
            if tapInstalled { activeEngine.inputNode.removeTap(onBus: 0) }
            activeEngine.stop()
            activeEngine.reset()
        }
        processor?.waitForCallbacksToFinish()
    }
}
