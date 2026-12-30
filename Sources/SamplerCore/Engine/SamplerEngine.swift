import AVFoundation
import CoreAudio
import Foundation
import os
import SamplerDSP

public enum HitSource: UInt8, Sendable { case ui = 0, midi = 1, sequencer = 2 }

public struct PadHit: Sendable {
    public var pad: Int
    public var velocity: Double
    public var semitones: Double
    public var source: HitSource
    public var isRelease: Bool
    /// Transport position when the kernel started the voice.
    public var tick: Double
    public var absoluteTick: Double
    public var patternSlot: Int?
    /// Source deck playhead at the hit, when the deck was running.
    public var deckFrame: Double?
    public var transportPlaying: Bool

    public init(pad: Int, velocity: Double, semitones: Double = 0, source: HitSource,
                isRelease: Bool = false, tick: Double = 0, absoluteTick: Double = 0,
                patternSlot: Int? = nil, deckFrame: Double? = nil, transportPlaying: Bool = false) {
        self.pad = pad
        self.velocity = velocity
        self.semitones = semitones
        self.source = source
        self.isRelease = isRelease
        self.tick = tick
        self.absoluteTick = absoluteTick
        self.patternSlot = patternSlot
        self.deckFrame = deckFrame
        self.transportPlaying = transportPlaying
    }
}

public enum EngineError: LocalizedError {
    case outputUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .outputUnavailable(let reason): return String(localized: "无法打开音频输出：\(reason)")
        }
    }
}

/// Owns the kernel and its audio output. All members are main-thread only except those
/// marked otherwise.
public final class SamplerEngine: @unchecked Sendable {
    /// Buffer sizes offered in the audio settings menu.
    public static let bufferSizes = [64, 128, 256, 512]

    public private(set) var isRunning = false
    /// True when `isRunning` is true but CoreAudio HAL I/O is paused during silence to eliminate
    /// real-time audio interrupts and restore the system buffer size. Wakes automatically on audio activity.
    public private(set) var isStandby = false
    public private(set) var sampleRate: Double = 48_000
    /// Output latency in seconds: device + safety offset + buffer.
    public private(set) var outputLatency: TimeInterval = 0
    /// Called (possibly from the CoreMIDI thread) when audio/control activity should wake UI pumping.
    public var onActivity: (@Sendable () -> Void)?
    public var preferredBufferSize = 128 {
        didSet {
            guard preferredBufferSize != oldValue, isRunning, !isRebuilding else { return }
            if isStandby {
                standbyNeedsRebuild = true
                let device = defaultOutputDevice()
                if device != kAudioObjectUnknown {
                    outputLatency = computeOutputLatency(device: device, assumedBufferSize: UInt32(preferredBufferSize))
                }
                return
            }
            restoreBufferSizeIfNeeded()
            let device = defaultOutputDevice()
            guard device != kAudioObjectUnknown else { return }
            applyBufferSize(to: device)
            currentOutputDevice = device
            outputLatency = computeOutputLatency(device: device)
        }
    }

    let kernel: OpaquePointer

    private struct RealtimeStandbyState: Sendable {
        var isStandby = false
        var wakeDispatched = false
    }

    private let fixedFormat: AVAudioFormat
    private var audioEngine: AVAudioEngine?
    private var sourceNode: AVAudioSourceNode?
    private var configurationObserver: NSObjectProtocol?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    private var restoredBufferSize: (device: AudioDeviceID, size: UInt32)?
    private var currentOutputDevice: AudioDeviceID = kAudioObjectUnknown
    private var isRebuilding = false
    private var rebuildAttempts = 0
    private var rebuildWorkItem: DispatchWorkItem?
    private var configurationWorkItem: DispatchWorkItem?
    private var standbyWorkItem: DispatchWorkItem?
    private var standbyNeedsRebuild = false
    private var standbyDelaySeconds: TimeInterval = 1.2
    private let realtimeStandby = OSAllocatedUnfairLock(initialState: RealtimeStandbyState())

    private var retainedBuffers: [UInt64: SampleBuffer] = [:]
    private var nextToken: UInt64 = 1

    public init() {
        kernel = sd_create(48_000, 4096)
        fixedFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                    channels: 2, interleaved: false)!
    }

    deinit {
        standbyWorkItem?.cancel()
        rebuildWorkItem?.cancel()
        configurationWorkItem?.cancel()
        teardownAudioEngine(restoreBufferSize: true)
        sd_destroy(kernel)
    }

    /// True when the C++ kernel has no active voices, transport, deck readers, FX tails, or queued commands.
    public var isKernelIdle: Bool { sd_is_idle(kernel) }

    /// Opens the default output device. Safe to call again after a failure or device change.
    public func start() throws {
        if isRunning {
            if isStandby {
                wakeIfNeeded()
                return
            }
            if audioEngine?.isRunning == true { return }
        }
        cancelStandbyCheck()
        cancelRebuildRetry()
        configurationWorkItem?.cancel()
        configurationWorkItem = nil
        isStandby = false
        standbyNeedsRebuild = false
        realtimeStandby.withLock { $0.isStandby = false; $0.wakeDispatched = false }
        teardownAudioEngine(restoreBufferSize: true)
        do {
            try createAndStartEngine()
            isRunning = true
            rebuildAttempts = 0
            installObservers()
            scheduleStandbyCheck(after: standbyDelaySeconds)
        } catch {
            teardownAudioEngine(restoreBufferSize: true)
            isRunning = false
            isStandby = false
            outputLatency = 0
            throw EngineError.outputUnavailable(Self.reason(for: error))
        }
    }

    public func stop() {
        isRunning = false
        isStandby = false
        standbyNeedsRebuild = false
        realtimeStandby.withLock { $0.isStandby = false; $0.wakeDispatched = false }
        cancelStandbyCheck()
        cancelRebuildRetry()
        configurationWorkItem?.cancel()
        configurationWorkItem = nil
        teardownAudioEngine(restoreBufferSize: true)
        for pad in 0..<SamplerConstants.padCount {
            sd_set_pad_buffer(kernel, UInt32(pad), nil, nil, 0, 0, 0)
        }
        sd_deck_set_buffer(kernel, nil, nil, 0, 0, 0)
        sd_stop(kernel)
        sd_deck_stop(kernel)
        sd_all_notes_off(kernel)
        flushKernelOffline(frames: 4096)
        _ = pollKernelHits()
        pollReleasedTokens()
        outputLatency = 0
    }

    /// Schedules low-power standby once the kernel has been silent for `delay` seconds.
    public func scheduleStandbyCheck(after delay: TimeInterval? = nil) {
        guard isRunning, !isStandby else { return }
        if let delay { standbyDelaySeconds = max(0.15, delay) }
        let wait = max(0.15, delay ?? standbyDelaySeconds)
        standbyWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.standbyWorkItem = nil
            self.attemptEnterStandby()
        }
        standbyWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: item)
    }

    /// Immediately enters standby if the kernel is already silent (e.g. window minimized/hidden).
    @discardableResult
    public func enterStandbyIfIdle() -> Bool {
        guard isRunning, !isStandby, !isRebuilding else { return isStandby }
        guard sd_is_idle(kernel) else { return false }
        let s = status()
        guard s.masterPeakL < 1e-4, s.masterPeakR < 1e-4, s.activeVoices == 0, !s.playing, s.deckFrame < 0 else {
            return false
        }
        enterStandby()
        return true
    }

    /// Resumes the CoreAudio HAL stream if currently in low-power standby.
    public func wakeIfNeeded() {
        cancelStandbyCheck()
        guard isRunning, isStandby, !isRebuilding else { return }
        isStandby = false
        realtimeStandby.withLock { $0.isStandby = false; $0.wakeDispatched = false }

        let device = defaultOutputDevice()
        let sameDevice = device != kAudioObjectUnknown && device == currentOutputDevice
        if !standbyNeedsRebuild, sameDevice, let engine = audioEngine {
            applyBufferSize(to: device)
            engine.prepare()
            do {
                try engine.start()
                outputLatency = computeOutputLatency(device: device)
                return
            } catch {
                // Fall through to full rebuild if HAL invalidated the paused graph.
            }
        }
        standbyNeedsRebuild = false
        isRebuilding = true
        teardownAudioEngine(restoreBufferSize: false)
        do {
            try createAndStartEngine()
            rebuildAttempts = 0
            isRebuilding = false
            installObservers()
        } catch {
            isRebuilding = false
            outputLatency = 0
            scheduleRebuildRetry()
        }
    }

    private func attemptEnterStandby() {
        guard isRunning, !isStandby, !isRebuilding else { return }
        if enterStandbyIfIdle() { return }
        // Still ringing out or playing; re-check lightly once a second until idle.
        scheduleStandbyCheck(after: 1.0)
    }

    private func enterStandby() {
        cancelStandbyCheck()
        configurationWorkItem?.cancel()
        configurationWorkItem = nil
        isStandby = true
        realtimeStandby.withLock { $0.isStandby = true; $0.wakeDispatched = false }
        audioEngine?.pause()
        restoreBufferSizeIfNeeded()
        // Drain any commands that raced with pausing so the kernel stays completely synchronized.
        sd_process_commands(kernel)
    }

    private func cancelStandbyCheck() {
        standbyWorkItem?.cancel()
        standbyWorkItem = nil
    }

    private func drainStandbyCommandsIfNeeded() {
        guard isStandby else { return }
        sd_process_commands(kernel)
    }

    /// Lock-free. Any thread. Cheap enough to call once per display frame.
    public func status() -> SDStatus {
        var status = SDStatus()
        sd_get_status(kernel, &status)
        return status
    }

    /// Hits since the last call, in order. Also returns retired sample memory to ARC.
    public func drainHits() -> [PadHit] {
        drainStandbyCommandsIfNeeded()
        pollReleasedTokens()
        return pollKernelHits()
    }

    // MARK: Samples

    public func setBuffer(_ buffer: SampleBuffer?, pad: Int) {
        guard (0..<SamplerConstants.padCount).contains(pad) else { return }
        guard let buffer, buffer.frameCount > 0 else {
            sd_set_pad_buffer(kernel, UInt32(pad), nil, nil, 0, 0, 0)
            drainStandbyCommandsIfNeeded()
            onActivity?()
            return
        }
        let token = nextToken
        nextToken &+= 1
        retainedBuffers[token] = buffer
        sd_set_pad_buffer(kernel, UInt32(pad), buffer.left, buffer.right,
                          UInt32(buffer.frameCount), buffer.sampleRate, token)
        drainStandbyCommandsIfNeeded()
        onActivity?()
    }

    public func setParams(_ params: SDPadParams, pad: Int) {
        guard (0..<SamplerConstants.padCount).contains(pad) else { return }
        var value = params
        sd_set_pad_params(kernel, UInt32(pad), &value)
        drainStandbyCommandsIfNeeded()
    }

    // MARK: Performance (`source: .midi` may be called from the CoreMIDI thread)

    public func trigger(pad: Int, velocity: Double, semitones: Double = 0, source: HitSource) {
        guard (0..<SamplerConstants.padCount).contains(pad) else { return }
        sd_trigger(kernel, UInt32(source.rawValue), UInt32(pad), Float(velocity), Float(semitones))
        if source == .midi {
            let needsWake = realtimeStandby.withLock { state -> Bool in
                guard state.isStandby, !state.wakeDispatched else { return false }
                state.wakeDispatched = true
                return true
            }
            if needsWake {
                DispatchQueue.main.async { [weak self] in
                    self?.wakeIfNeeded()
                    self?.scheduleStandbyCheck()
                }
            }
            onActivity?()
        } else {
            wakeIfNeeded()
            scheduleStandbyCheck()
            onActivity?()
        }
    }

    public func release(pad: Int, semitones: Double = 0, source: HitSource) {
        guard (0..<SamplerConstants.padCount).contains(pad) else { return }
        sd_release_pad(kernel, UInt32(source.rawValue), UInt32(pad), Float(semitones))
        if source != .midi {
            drainStandbyCommandsIfNeeded()
        }
        onActivity?()
    }

    public func setBend(semitones: Double) {
        sd_set_bend(kernel, Float(semitones))
    }

    public func allNotesOff() {
        sd_all_notes_off(kernel)
        drainStandbyCommandsIfNeeded()
        scheduleStandbyCheck()
    }

    // MARK: Sequencer

    /// `armTicks` maps freshly recorded events to the absolute tick before which they stay silent.
    public func setPattern(_ pattern: Pattern?, slot: Int, armTicks: [UUID: Double] = [:]) {
        guard (0..<SamplerConstants.maxPatterns).contains(slot) else { return }
        guard let pattern else {
            sd_set_pattern(kernel, UInt32(slot), nil, 0, 0)
            drainStandbyCommandsIfNeeded()
            return
        }
        let length = UInt32(max(pattern.lengthTicks, 1))
        let events = KernelMapping.events(pattern, armTicks: armTicks)
        if events.isEmpty {
            sd_set_pattern(kernel, UInt32(slot), nil, 0, length)
        } else {
            events.withUnsafeBufferPointer { buffer in
                sd_set_pattern(kernel, UInt32(slot), buffer.baseAddress, UInt32(buffer.count), length)
            }
        }
        drainStandbyCommandsIfNeeded()
    }

    public func setSections(_ sections: [SDSection]) {
        if sections.isEmpty {
            sd_set_sections(kernel, nil, 0)
        } else {
            sections.withUnsafeBufferPointer { buffer in
                sd_set_sections(kernel, buffer.baseAddress, UInt32(buffer.count))
            }
        }
        drainStandbyCommandsIfNeeded()
    }

    public func setSongMode(_ enabled: Bool) {
        sd_set_mode(kernel, Int32(enabled ? SD_MODE_SONG : SD_MODE_PATTERN))
        drainStandbyCommandsIfNeeded()
    }

    public func selectPattern(slot: Int, immediately: Bool) {
        guard (0..<SamplerConstants.maxPatterns).contains(slot) else { return }
        sd_select_pattern(kernel, UInt32(slot), immediately)
        drainStandbyCommandsIfNeeded()
        onActivity?()
    }

    public func setTempo(_ bpm: Double) {
        sd_set_tempo(kernel, bpm)
        drainStandbyCommandsIfNeeded()
    }

    public func setSwing(_ amount: Double) {
        sd_set_swing(kernel, Float(amount))
        drainStandbyCommandsIfNeeded()
    }

    public func setMetronome(_ enabled: Bool, gain: Double = 0.5) {
        sd_set_metronome(kernel, enabled, Float(gain))
        drainStandbyCommandsIfNeeded()
    }

    public func play(countInBeats: Int = 0) {
        sd_play(kernel, UInt32(max(0, min(16, countInBeats))))
        wakeIfNeeded()
        onActivity?()
    }

    public func stopTransport() {
        sd_stop(kernel)
        drainStandbyCommandsIfNeeded()
        scheduleStandbyCheck()
        onActivity?()
    }

    public func locate(tick: Double) {
        sd_locate(kernel, tick)
        drainStandbyCommandsIfNeeded()
    }

    public func locate(section: Int) {
        guard section >= 0 else { return }
        sd_locate_section(kernel, UInt32(section))
        drainStandbyCommandsIfNeeded()
    }

    public func setMaster(_ params: SDMasterParams) {
        var value = params
        sd_set_master(kernel, &value)
        drainStandbyCommandsIfNeeded()
    }

    // MARK: Source deck

    public func setDeckBuffer(_ buffer: SampleBuffer?) {
        guard let buffer, buffer.frameCount > 0 else {
            sd_deck_set_buffer(kernel, nil, nil, 0, 0, 0)
            drainStandbyCommandsIfNeeded()
            onActivity?()
            return
        }
        let token = nextToken
        nextToken &+= 1
        retainedBuffers[token] = buffer
        sd_deck_set_buffer(kernel, buffer.left, buffer.right, UInt32(buffer.frameCount),
                           buffer.sampleRate, token)
        drainStandbyCommandsIfNeeded()
        onActivity?()
    }

    public func playDeck(_ range: Range<Int>, loop: Bool) {
        sd_deck_play(kernel, Double(range.lowerBound), Double(range.upperBound), loop)
        wakeIfNeeded()
        onActivity?()
    }

    public func setDeckRange(_ range: Range<Int>, loop: Bool) {
        sd_deck_set_range(kernel, Double(range.lowerBound), Double(range.upperBound), loop)
        drainStandbyCommandsIfNeeded()
    }

    public func stopDeck() {
        sd_deck_stop(kernel)
        drainStandbyCommandsIfNeeded()
        scheduleStandbyCheck()
        onActivity?()
    }

    public func setDeckPitch(semitones: Double) {
        sd_deck_set_pitch(kernel, Float(semitones))
        drainStandbyCommandsIfNeeded()
    }

    // MARK: Kernel output

    private func pollKernelHits() -> [PadHit] {
        var hits: [PadHit] = []
        var buffer = [SDHit](repeating: SDHit(), count: 256)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                sd_poll_hits(kernel, pointer.baseAddress, UInt32(pointer.count))
            }
            if count == 0 { break }
            hits.reserveCapacity(hits.count + Int(count))
            for index in 0..<Int(count) {
                let hit = buffer[index]
                let source = HitSource(rawValue: hit.lane) ?? .ui
                hits.append(PadHit(
                    pad: Int(hit.pad),
                    velocity: Double(hit.velocity),
                    semitones: Double(hit.semitones),
                    source: source,
                    isRelease: hit.isRelease,
                    tick: hit.tick,
                    absoluteTick: hit.absoluteTick,
                    patternSlot: hit.patternSlot >= 0 ? Int(hit.patternSlot) : nil,
                    deckFrame: hit.deckFrame >= 0 ? hit.deckFrame : nil,
                    transportPlaying: hit.transportPlaying))
            }
            if count < UInt32(buffer.count) { break }
        }
        return hits
    }

    private func pollReleasedTokens() {
        var tokens = [UInt64](repeating: 0, count: 64)
        while true {
            let count = tokens.withUnsafeMutableBufferPointer { pointer in
                sd_poll_released_tokens(kernel, pointer.baseAddress, UInt32(pointer.count))
            }
            if count == 0 { break }
            for index in 0..<Int(count) {
                retainedBuffers.removeValue(forKey: tokens[index])
            }
            if count < UInt32(tokens.count) { break }
        }
    }

    private func flushKernelOffline(frames: Int) {
        guard frames > 0 else { return }
        let chunk = 512
        var left = [Float](repeating: 0, count: chunk)
        var right = [Float](repeating: 0, count: chunk)
        var done = 0
        while done < frames {
            let count = min(chunk, frames - done)
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    sd_render(kernel, l.baseAddress, r.baseAddress, UInt32(count))
                }
            }
            done += count
        }
    }

    // MARK: Audio engine lifecycle

    private func createAndStartEngine() throws {
        let engine = AVAudioEngine()
        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        guard outputFormat.sampleRate > 0, outputFormat.channelCount > 0 else {
            throw EngineError.outputUnavailable(String(localized: "没有可用的音频输出设备"))
        }

        let device = defaultOutputDevice()
        guard device != kAudioObjectUnknown else {
            throw EngineError.outputUnavailable(String(localized: "没有可用的音频输出设备"))
        }
        currentOutputDevice = device
        applyBufferSize(to: device)

        let format = fixedFormat
        let rawKernel = kernel
        let node = AVAudioSourceNode(format: format) { isSilence, _, frameCount, audioBufferList -> OSStatus in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard buffers.count >= 2,
                  let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) else {
                for index in 0..<buffers.count {
                    if let data = buffers[index].mData {
                        memset(data, 0, Int(buffers[index].mDataByteSize))
                    }
                }
                isSilence.pointee = true
                return noErr
            }
            let active = renderKernelBlocks(rawKernel, left: left, right: right, frames: frameCount)
            isSilence.pointee = ObjCBool(!active)
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            engine.stop()
            engine.detach(node)
            throw error
        }
        audioEngine = engine
        sourceNode = node
        sampleRate = format.sampleRate
        outputLatency = computeOutputLatency(device: device)
    }

    private func teardownAudioEngine(restoreBufferSize: Bool) {
        removeObservers()
        if let engine = audioEngine {
            if let node = sourceNode {
                engine.stop()
                engine.detach(node)
            } else {
                engine.stop()
            }
        }
        audioEngine = nil
        sourceNode = nil
        if restoreBufferSize {
            restoreBufferSizeIfNeeded()
        }
    }

    private func installObservers() {
        removeObservers()
        guard let engine = audioEngine else { return }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }

        var address = defaultDeviceAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleConfigurationChange()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
        if status == noErr {
            defaultDeviceListener = listener
        }
    }

    private func removeObservers() {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        if let listener = defaultDeviceListener {
            var address = defaultDeviceAddress
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener)
            defaultDeviceListener = nil
        }
    }

    private func handleConfigurationChange() {
        guard isRunning, !isRebuilding, configurationWorkItem == nil else { return }
        if isStandby {
            standbyNeedsRebuild = true
            return
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.configurationWorkItem = nil
            guard self.isRunning, !self.isRebuilding, !self.isStandby else { return }
            self.rebuildAudioEngine()
        }
        configurationWorkItem = item
        DispatchQueue.main.async(execute: item)
    }

    private func rebuildAudioEngine() {
        guard isRunning, !isRebuilding else { return }
        cancelRebuildRetry()
        configurationWorkItem?.cancel()
        configurationWorkItem = nil
        isRebuilding = true
        teardownAudioEngine(restoreBufferSize: true)
        do {
            try createAndStartEngine()
            rebuildAttempts = 0
            isRebuilding = false
            installObservers()
        } catch {
            isRebuilding = false
            outputLatency = 0
            scheduleRebuildRetry()
        }
    }

    private func scheduleRebuildRetry() {
        guard isRunning, rebuildWorkItem == nil else { return }
        rebuildAttempts += 1
        let delay = min(2.0, 0.25 * pow(2.0, Double(min(rebuildAttempts - 1, 3))))
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.rebuildWorkItem = nil
            self.rebuildAudioEngine()
        }
        rebuildWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelRebuildRetry() {
        rebuildWorkItem?.cancel()
        rebuildWorkItem = nil
    }

    private static func reason(for error: Error) -> String {
        if let engineError = error as? EngineError {
            switch engineError {
            case .outputUnavailable(let reason): return reason
            }
        }
        return error.localizedDescription
    }

    // MARK: CoreAudio helpers

    private func defaultOutputDevice() -> AudioDeviceID {
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = defaultDeviceAddress
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr ? device : AudioDeviceID(kAudioObjectUnknown)
    }

    private func applyBufferSize(to device: AudioDeviceID) {
        guard device != kAudioObjectUnknown, device != 0 else { return }
        var range = AudioValueRange()
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        var rangeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSizeRange,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(device, &rangeAddress, 0, nil, &rangeSize, &range) == noErr
        else { return }

        var current: UInt32 = 0
        var sizeAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var currentSize = UInt32(MemoryLayout<UInt32>.size)
        let gotCurrent = AudioObjectGetPropertyData(
            device, &sizeAddress, 0, nil, &currentSize, &current) == noErr

        var wanted = Double(max(1, preferredBufferSize))
        if wanted < range.mMinimum { wanted = range.mMinimum }
        if wanted > range.mMaximum { wanted = range.mMaximum }
        let frames = UInt32(wanted.rounded())
        guard frames != current else { return }

        var value = frames
        let status = AudioObjectSetPropertyData(
            device, &sizeAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        if status == noErr, gotCurrent {
            restoredBufferSize = (device, current)
        }
    }

    private func restoreBufferSizeIfNeeded() {
        guard let saved = restoredBufferSize else { return }
        restoredBufferSize = nil
        var value = saved.size
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        _ = AudioObjectSetPropertyData(
            saved.device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
    }

    private func computeOutputLatency(device: AudioDeviceID, assumedBufferSize: UInt32? = nil) -> TimeInterval {
        guard device != kAudioObjectUnknown, device != 0 else { return 0 }
        let rate = deviceNominalSampleRate(device)
        guard rate > 0 else { return 0 }
        let latency = deviceUInt32(device, kAudioDevicePropertyLatency,
                                   scope: kAudioObjectPropertyScopeOutput)
        let safety = deviceUInt32(device, kAudioDevicePropertySafetyOffset,
                                  scope: kAudioObjectPropertyScopeOutput)
        let buffer = assumedBufferSize ?? deviceUInt32(device, kAudioDevicePropertyBufferFrameSize,
                                                       scope: kAudioObjectPropertyScopeGlobal)
        return (Double(latency) + Double(safety) + Double(buffer)) / rate
    }

    private func deviceNominalSampleRate(_ device: AudioDeviceID) -> Double {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate)
        return status == noErr ? rate : 0
    }

    private func deviceUInt32(_ device: AudioDeviceID, _ selector: AudioObjectPropertySelector,
                              scope: AudioObjectPropertyScope) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr {
            return value
        }
        if scope != kAudioObjectPropertyScopeGlobal {
            var globalAddress = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            size = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(device, &globalAddress, 0, nil, &size, &value) == noErr {
                return value
            }
        }
        return 0
    }
}

@inline(__always)
@discardableResult
func renderKernelBlocks(_ kernel: OpaquePointer, left: UnsafeMutablePointer<Float>,
                        right: UnsafeMutablePointer<Float>, frames: UInt32) -> Bool {
    var offset: UInt32 = 0
    var active = false
    while offset < frames {
        let chunk = min(frames - offset, 4096)
        if sd_render_block(kernel, left + Int(offset), right + Int(offset), chunk) {
            active = true
        }
        offset += chunk
    }
    return active
}

/// Conversions between the document model and kernel structs, shared by live playback and
/// offline rendering so an export always matches what was heard.
public enum KernelMapping {
    public static func gain(db: Double) -> Float { db <= -60 ? 0 : Float(pow(10, db / 20)) }

    /// `region` overrides the pad's own region, used when a tempo-synced buffer replaces the file.
    public static func params(_ pad: PadSettings, region: Range<Int>? = nil,
                              includesTune: Bool = true) -> SDPadParams {
        var p = SDPadParams()
        p.startFrame = Double(region?.lowerBound ?? pad.startFrame)
        p.endFrame = Double(region?.upperBound ?? pad.endFrame)
        p.gain = gain(db: pad.gainDb)
        p.pan = Float(pad.pan)
        p.semitones = includesTune ? Float(pad.semitones + pad.cents / 100) : 0
        p.attackMs = Float(pad.attackMs)
        p.releaseMs = Float(pad.releaseMs)
        p.cutoffHz = Float(pad.cutoffHz)
        p.resonance = Float(pad.resonance)
        p.drive = Float(pad.drive)
        p.crush = Float(pad.crush)
        p.delaySend = Float(pad.delaySend)
        p.reverbSend = Float(pad.reverbSend)
        p.velocitySensitivity = Float(pad.velocitySensitivity)
        p.playMode = Int32(pad.playMode.rawValue)
        p.filterType = Int32(pad.filter.rawValue)
        p.chokeGroup = Int32(pad.chokeGroup)
        p.reverse = pad.reverse
        p.mono = pad.mono
        p.mute = pad.mute
        p.solo = pad.solo
        return p
    }

    public static func master(_ m: MasterSettings) -> SDMasterParams {
        var p = SDMasterParams()
        p.gain = gain(db: m.gainDb)
        p.delayBeats = Float(m.delayBeats)
        p.delayFeedback = Float(m.delayFeedback)
        p.delayTone = Float(m.delayTone)
        p.reverbSize = Float(m.reverbSize)
        p.reverbDamping = Float(m.reverbDamping)
        p.compressor = Float(m.compressor)
        p.djFilter = Float(m.djFilter)
        p.limiter = m.limiter
        return p
    }

    public static func events(_ pattern: Pattern, armTicks: [UUID: Double] = [:]) -> [SDEvent] {
        pattern.events
            .filter { $0.tick >= 0 && $0.tick < pattern.lengthTicks && (0..<SamplerConstants.padCount).contains($0.pad) }
            .sorted { ($0.tick, $0.pad) < ($1.tick, $1.pad) }
            .map { event in
                var e = SDEvent()
                e.tick = UInt32(event.tick)
                e.durationTicks = UInt32(max(event.duration, 0))
                e.armTick = armTicks[event.id] ?? 0
                e.velocity = Float(event.velocity)
                e.semitones = Float(event.semitones)
                e.probability = Float(event.probability)
                e.pad = UInt16(event.pad)
                e.ratchet = UInt16(min(max(event.ratchet, 1), 8))
                return e
            }
    }

    public static func sections(_ project: SamplerProject) -> [SDSection] {
        project.arrangement.compactMap { section in
            guard let slot = project.patternIndex(section.patternID) else { return nil }
            var s = SDSection()
            s.patternSlot = UInt32(slot)
            s.repeats = UInt32(max(section.repeats, 1))
            s.mutedPads = section.mutedPads.reduce(into: UInt64(0)) { mask, pad in
                if (0..<64).contains(pad) { mask |= UInt64(1) << UInt64(pad) }
            }
            return s
        }
    }
}
