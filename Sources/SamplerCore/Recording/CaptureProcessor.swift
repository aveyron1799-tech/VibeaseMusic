import Accelerate
import AVFoundation
import Foundation
import Synchronization

enum CapturePhase: UInt32 {
    case monitoring = 0
    case armed = 1
    case recording = 2
}

/// Fixed-storage capture path. The audio callback only touches preallocated memory, vDSP and
/// atomics; main-thread readers poll the atomic mirrors and copy the take after callbacks stop.
final class CaptureProcessor: @unchecked Sendable {
    static let defaultMaximumDuration: TimeInterval = 300

    let sampleRate: Double
    let maximumDuration: TimeInterval
    let preRollFrames: Int
    let takeCapacity: Int
    let meter: RecorderMeter

    private let takeStorage: UnsafeMutablePointer<Float>
    private let preRollStorage: UnsafeMutablePointer<Float>
    private let blockStorage: UnsafeMutablePointer<Float>
    private let blockCapacity: Int

    private let command = Atomic<UInt64>(0)
    private let thresholdBits = Atomic<UInt32>(Float(0.015_848_931).bitPattern)
    private let phaseBits = Atomic<UInt32>(CapturePhase.monitoring.rawValue)
    private let appliedTakeIDAtomic = Atomic<UInt64>(0)
    private let capturedFrames = Atomic<UInt64>(0)
    private let limitReachedFlag = Atomic<Bool>(false)
    private let callbacksInFlight = Atomic<UInt32>(0)

    // Touched only while the audio callback is running (or before the tap is installed).
    private var armed = false
    private var recording = false
    private var preRollWrite = 0
    private var preRollFilled = 0
    private var takeCount = 0
    private var limitReached = false
    private var appliedCommand: UInt64 = 0
    private var appliedTakeID: UInt64 = 0

    init(sampleRate: Double,
         maximumDuration: TimeInterval = CaptureProcessor.defaultMaximumDuration,
         preRollSeconds: TimeInterval = 0.05,
         meter: RecorderMeter = RecorderMeter()) {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let duration = maximumDuration > 0 ? maximumDuration : Self.defaultMaximumDuration
        self.sampleRate = rate
        self.maximumDuration = duration
        self.meter = meter
        preRollFrames = max(1, Int((rate * max(0, preRollSeconds)).rounded()))
        takeCapacity = max(1, Int((rate * duration).rounded()))
        blockCapacity = max(4_096, Int((rate * 0.1).rounded()))
        takeStorage = UnsafeMutablePointer<Float>.allocate(capacity: takeCapacity)
        takeStorage.initialize(repeating: 0, count: takeCapacity)
        preRollStorage = UnsafeMutablePointer<Float>.allocate(capacity: preRollFrames)
        preRollStorage.initialize(repeating: 0, count: preRollFrames)
        blockStorage = UnsafeMutablePointer<Float>.allocate(capacity: blockCapacity)
        blockStorage.initialize(repeating: 0, count: blockCapacity)
    }

    deinit {
        takeStorage.deallocate()
        preRollStorage.deallocate()
        blockStorage.deallocate()
    }

    // MARK: Main-thread controls

    func setThresholdDb(_ decibels: Double) {
        let clamped = min(0, max(-90, decibels))
        let linear = Float(pow(10, clamped / 20))
        thresholdBits.store(linear.bitPattern, ordering: .releasing)
    }

    func arm(takeID: UInt64, thresholdDb: Double) {
        setThresholdDb(thresholdDb)
        command.store((takeID << 8) | 1, ordering: .releasing)
    }

    func recordImmediately(takeID: UInt64) {
        command.store((takeID << 8) | 2, ordering: .releasing)
    }

    func halt() {
        command.store(0, ordering: .releasing)
    }

    var phase: CapturePhase {
        CapturePhase(rawValue: phaseBits.load(ordering: .acquiring)) ?? .monitoring
    }

    var appliedTake: UInt64 {
        appliedTakeIDAtomic.load(ordering: .acquiring)
    }

    var capturedFrameCount: Int {
        Int(capturedFrames.load(ordering: .acquiring))
    }

    var capturedDuration: TimeInterval {
        Double(capturedFrameCount) / sampleRate
    }

    func capturedFrames(for takeID: UInt64) -> Int {
        guard appliedTakeIDAtomic.load(ordering: .acquiring) == takeID else { return 0 }
        return Int(capturedFrames.load(ordering: .acquiring))
    }

    var isLimitReached: Bool {
        limitReachedFlag.load(ordering: .acquiring)
    }

    func waitForCallbacksToFinish() {
        let deadline = Date().addingTimeInterval(5.0)
        while callbacksInFlight.load(ordering: .acquiring) > 0, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.0005)
        }
    }

    // MARK: Snapshots (call after callbacks have stopped)

    func makeSampleBuffer() -> SampleBuffer? {
        let count = min(capturedFrameCount, takeCapacity)
        guard count > 0 else { return nil }
        let source = takeStorage
        return SampleBuffer(frameCount: count, sampleRate: sampleRate, channelCount: 1) { left, _ in
            left.update(from: source, count: count)
        }
    }

    func copyCapturedSamples() -> [Float] {
        let count = min(capturedFrameCount, takeCapacity)
        guard count > 0 else { return [] }
        return Array(UnsafeBufferPointer(start: takeStorage, count: count))
    }

    // MARK: Audio callback

    func process(_ buffer: AVAudioPCMBuffer) {
        callbacksInFlight.wrappingAdd(1, ordering: .acquiringAndReleasing)
        defer { callbacksInFlight.wrappingAdd(UInt32.max, ordering: .acquiringAndReleasing) }
        guard let channels = buffer.floatChannelData else { return }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        guard frameCount > 0, channelCount > 0 else { return }
        let interleaved = buffer.format.isInterleaved
        var processed = 0
        while processed < frameCount {
            let chunk = min(blockCapacity, frameCount - processed)
            downmix(channels: channels, interleaved: interleaved, channelCount: channelCount,
                    offset: processed, frameCount: chunk)
            processChunk(blockStorage, frameCount: chunk)
            processed += chunk
        }
    }

    func processMono(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        callbacksInFlight.wrappingAdd(1, ordering: .acquiringAndReleasing)
        defer { callbacksInFlight.wrappingAdd(UInt32.max, ordering: .acquiringAndReleasing) }
        var offset = 0
        while offset < frameCount {
            let chunk = min(blockCapacity, frameCount - offset)
            processChunk(samples + offset, frameCount: chunk)
            offset += chunk
        }
    }

    private func downmix(channels: UnsafePointer<UnsafeMutablePointer<Float>>,
                         interleaved: Bool, channelCount: Int,
                         offset: Int, frameCount: Int) {
        // Use at most the first stereo pair so multi-channel interfaces with a single mic on ch 1
        // are not attenuated by unused channels.
        let activeChannels = min(channelCount, 2)
        if interleaved {
            let source = channels[0] + offset * channelCount
            let scale = 1 / Float(activeChannels)
            var frame = 0
            while frame < frameCount {
                var sum: Float = 0
                var channel = 0
                let frameBase = frame * channelCount
                while channel < activeChannels {
                    sum += source[frameBase + channel]
                    channel += 1
                }
                blockStorage[frame] = sum * scale
                frame += 1
            }
            return
        }
        if activeChannels == 1 {
            blockStorage.update(from: channels[0] + offset, count: frameCount)
            return
        }
        let length = vDSP_Length(frameCount)
        vDSP_vadd(channels[0] + offset, 1, channels[1] + offset, 1, blockStorage, 1, length)
        var scale: Float = 0.5
        vDSP_vsmul(blockStorage, 1, &scale, blockStorage, 1, length)
    }

    private func processChunk(_ samples: UnsafePointer<Float>, frameCount: Int) {
        applyCommandIfNeeded()
        let threshold = Float(bitPattern: thresholdBits.load(ordering: .acquiring))
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frameCount))
        var appendPeak = false

        if recording {
            let wasFull = limitReached
            appendBlock(samples, frameCount: frameCount)
            appendPeak = takeCount > 0 && !wasFull
        } else if armed, threshold > 0, peak >= threshold,
                  let trigger = firstTriggerIndex(samples, frameCount: frameCount, threshold: threshold) {
            startTake(triggerIndex: trigger, block: samples, blockCount: frameCount)
            armed = false
            recording = true
            phaseBits.store(CapturePhase.recording.rawValue, ordering: .releasing)
            appendPeak = takeCount > 0
        } else {
            appendPreRoll(samples, frameCount: frameCount)
        }

        meter.update(peak: peak, appendPeak: appendPeak)
    }

    private func applyCommandIfNeeded() {
        let value = command.load(ordering: .acquiring)
        guard value != appliedCommand else { return }
        appliedCommand = value
        let mode = value & 0xFF
        let takeID = value >> 8
        if mode == 1 || mode == 2 {
            takeCount = 0
            limitReached = false
            capturedFrames.store(0, ordering: .releasing)
            limitReachedFlag.store(false, ordering: .releasing)
            appliedTakeID = takeID
            appliedTakeIDAtomic.store(takeID, ordering: .releasing)
            if mode == 1 {
                armed = true
                recording = false
                phaseBits.store(CapturePhase.armed.rawValue, ordering: .releasing)
            } else {
                armed = false
                recording = true
                preRollWrite = 0
                preRollFilled = 0
                phaseBits.store(CapturePhase.recording.rawValue, ordering: .releasing)
            }
        } else {
            armed = false
            recording = false
            preRollWrite = 0
            preRollFilled = 0
            phaseBits.store(CapturePhase.monitoring.rawValue, ordering: .releasing)
        }
    }

    private func firstTriggerIndex(_ samples: UnsafePointer<Float>, frameCount: Int,
                                   threshold: Float) -> Int? {
        var index = 0
        while index < frameCount {
            if abs(samples[index]) >= threshold { return index }
            index += 1
        }
        return nil
    }

    private func appendPreRoll(_ samples: UnsafePointer<Float>, frameCount: Int) {
        guard frameCount > 0 else { return }
        if frameCount >= preRollFrames {
            preRollStorage.update(from: samples + (frameCount - preRollFrames), count: preRollFrames)
            preRollWrite = 0
            preRollFilled = preRollFrames
            return
        }
        var remaining = frameCount
        var source = samples
        while remaining > 0 {
            let chunk = min(remaining, preRollFrames - preRollWrite)
            (preRollStorage + preRollWrite).update(from: source, count: chunk)
            preRollWrite = (preRollWrite + chunk) % preRollFrames
            preRollFilled = min(preRollFrames, preRollFilled + chunk)
            source += chunk
            remaining -= chunk
        }
    }

    private func startTake(triggerIndex: Int, block: UnsafePointer<Float>, blockCount: Int) {
        takeCount = 0
        limitReached = false

        let availablePreRoll = min(preRollFilled, preRollFrames)
        let wantedPreRoll = min(preRollFrames, availablePreRoll + triggerIndex)
        let preRollToStore = min(wantedPreRoll, takeCapacity)
        let fromBlock = min(triggerIndex, preRollToStore)
        let fromRing = preRollToStore - fromBlock
        if fromRing > 0 {
            copyPreRollTail(count: fromRing, into: takeStorage)
        }
        var written = fromRing

        let blockPreStart = triggerIndex - fromBlock
        if fromBlock > 0 {
            (takeStorage + written).update(from: block + blockPreStart, count: fromBlock)
            written += fromBlock
        }

        let attackAvailable = blockCount - triggerIndex
        let attackCopy = min(attackAvailable, max(0, takeCapacity - written))
        if attackCopy > 0 {
            (takeStorage + written).update(from: block + triggerIndex, count: attackCopy)
            written += attackCopy
        }
        takeCount = written
        capturedFrames.store(UInt64(written), ordering: .releasing)
        if written >= takeCapacity || attackCopy < attackAvailable {
            limitReached = true
            limitReachedFlag.store(true, ordering: .releasing)
        }
    }

    private func appendBlock(_ samples: UnsafePointer<Float>, frameCount: Int) {
        let remaining = takeCapacity - takeCount
        guard remaining > 0 else {
            if !limitReached {
                limitReached = true
                limitReachedFlag.store(true, ordering: .releasing)
            }
            return
        }
        let copyCount = min(remaining, frameCount)
        if copyCount > 0 {
            (takeStorage + takeCount).update(from: samples, count: copyCount)
            takeCount += copyCount
            capturedFrames.store(UInt64(takeCount), ordering: .releasing)
        }
        if copyCount < frameCount || takeCount >= takeCapacity {
            limitReached = true
            limitReachedFlag.store(true, ordering: .releasing)
        }
    }

    private func copyPreRollTail(count: Int, into destination: UnsafeMutablePointer<Float>) {
        guard count > 0 else { return }
        let start = (preRollWrite - count + preRollFrames) % preRollFrames
        let firstChunk = min(count, preRollFrames - start)
        destination.update(from: preRollStorage + start, count: firstChunk)
        if firstChunk < count {
            (destination + firstChunk).update(from: preRollStorage, count: count - firstChunk)
        }
    }
}
