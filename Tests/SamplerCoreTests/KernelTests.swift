import Dispatch
import Foundation
import os
import SamplerDSP
import Testing

// MARK: - Test infrastructure

private final class TestAudio: @unchecked Sendable {
    let frameCount: Int
    let sampleRate: Double
    let left: UnsafePointer<Float>
    let right: UnsafePointer<Float>
    private let storage: UnsafeMutablePointer<Float>

    init(frameCount: Int, sampleRate: Double = 48_000, stereo: Bool = false,
         fill: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) -> Void) {
        let count = max(frameCount, 1)
        self.frameCount = count
        self.sampleRate = sampleRate
        let channels = stereo ? 2 : 1
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: count * channels)
        storage.initialize(repeating: 0, count: count * channels)
        let rightPointer = stereo ? storage + count : storage
        fill(storage, rightPointer)
        self.storage = storage
        left = UnsafePointer(storage)
        right = UnsafePointer(rightPointer)
    }

    convenience init(samples: [Float], sampleRate: Double = 48_000) {
        self.init(frameCount: samples.count, sampleRate: sampleRate) { left, _ in
            samples.withUnsafeBufferPointer { source in
                if let base = source.baseAddress {
                    left.update(from: base, count: samples.count)
                }
            }
        }
    }

    deinit {
        storage.deallocate()
    }

    static func impulse(frameCount: Int = 256, amplitude: Float = 1,
                        sampleRate: Double = 48_000) -> TestAudio {
        TestAudio(frameCount: frameCount, sampleRate: sampleRate) { left, _ in
            left[0] = amplitude
        }
    }

    static func constant(_ value: Float, frameCount: Int,
                         sampleRate: Double = 48_000) -> TestAudio {
        TestAudio(frameCount: frameCount, sampleRate: sampleRate) { left, _ in
            left.update(repeating: value, count: frameCount)
        }
    }

    static func stereoConstants(left leftValue: Float, right rightValue: Float,
                                frameCount: Int, sampleRate: Double = 48_000) -> TestAudio {
        TestAudio(frameCount: frameCount, sampleRate: sampleRate, stereo: true) { left, right in
            left.update(repeating: leftValue, count: frameCount)
            right.update(repeating: rightValue, count: frameCount)
        }
    }

    static func sine(frequency: Double, frameCount: Int, sampleRate: Double = 48_000,
                     amplitude: Float = 0.5) -> TestAudio {
        TestAudio(frameCount: frameCount, sampleRate: sampleRate) { left, _ in
            for index in 0..<frameCount {
                let phase = 2.0 * Double.pi * frequency * Double(index) / sampleRate
                left[index] = amplitude * Float(sin(phase))
            }
        }
    }

    static func ramp(frameCount: Int, from: Float = 0, to: Float = 1,
                     sampleRate: Double = 48_000) -> TestAudio {
        return TestAudio(frameCount: frameCount, sampleRate: sampleRate) { left, _ in
            for index in 0..<frameCount {
                left[index] = from + (to - from) * Float(index) / Float(max(frameCount, 1))
            }
        }
    }
}

private final class KernelHarness: @unchecked Sendable {
    let engine: OpaquePointer
    private var retainedAudio: [TestAudio] = []

    init(sampleRate: Double = 48_000, maxFrames: UInt32 = 4096) {
        guard let engine = sd_create(sampleRate, maxFrames) else {
            fatalError("sd_create returned nil")
        }
        self.engine = engine
    }

    deinit {
        sd_destroy(engine)
    }

    func setPadBuffer(_ pad: Int, _ buffer: TestAudio?, token: UInt64 = 0,
                      sampleRate: Double? = nil) {
        guard let buffer else {
            sd_set_pad_buffer(engine, UInt32(pad), nil, nil, 0, 0, 0)
            return
        }
        retainedAudio.append(buffer)
        sd_set_pad_buffer(engine, UInt32(pad), buffer.left, buffer.right,
                          UInt32(buffer.frameCount), sampleRate ?? buffer.sampleRate, token)
    }

    func setDeckBuffer(_ buffer: TestAudio?, token: UInt64 = 0, sampleRate: Double? = nil) {
        guard let buffer else {
            sd_deck_set_buffer(engine, nil, nil, 0, 0, 0)
            return
        }
        retainedAudio.append(buffer)
        sd_deck_set_buffer(engine, buffer.left, buffer.right, UInt32(buffer.frameCount),
                           sampleRate ?? buffer.sampleRate, token)
    }

    func setParams(_ pad: Int, _ params: SDPadParams) {
        var value = params
        sd_set_pad_params(engine, UInt32(pad), &value)
    }

    func setMaster(_ params: SDMasterParams) {
        var value = params
        sd_set_master(engine, &value)
    }

    func trigger(_ pad: Int, velocity: Float = 0.8, semitones: Float = 0,
                 lane: UInt32 = UInt32(SD_LANE_UI)) {
        sd_trigger(engine, lane, UInt32(pad), velocity, semitones)
    }

    func release(_ pad: Int, semitones: Float = 0, lane: UInt32 = UInt32(SD_LANE_UI)) {
        sd_release_pad(engine, lane, UInt32(pad), semitones)
    }

    func setPattern(slot: UInt32, events: [SDEvent], lengthTicks: UInt32 = 3840) {
        if events.isEmpty {
            sd_set_pattern(engine, slot, nil, 0, lengthTicks)
        } else {
            events.withUnsafeBufferPointer { buffer in
                sd_set_pattern(engine, slot, buffer.baseAddress, UInt32(buffer.count), lengthTicks)
            }
        }
    }

    func clearPattern(slot: UInt32) {
        sd_set_pattern(engine, slot, nil, 0, 0)
    }

    func setSections(_ sections: [SDSection]) {
        if sections.isEmpty {
            sd_set_sections(engine, nil, 0)
        } else {
            sections.withUnsafeBufferPointer { buffer in
                sd_set_sections(engine, buffer.baseAddress, UInt32(buffer.count))
            }
        }
    }

    func selectPattern(_ slot: UInt32, immediately: Bool) {
        sd_select_pattern(engine, slot, immediately)
    }

    func setTempo(_ bpm: Double) { sd_set_tempo(engine, bpm) }
    func setSwing(_ amount: Float) { sd_set_swing(engine, amount) }
    func setMetronome(_ enabled: Bool, gain: Float = 0.5) {
        sd_set_metronome(engine, enabled, gain)
    }
    func setSeed(_ seed: UInt64) { sd_set_seed(engine, seed) }
    func play(countIn: UInt32 = 0) { sd_play(engine, countIn) }
    func stop() { sd_stop(engine) }
    func locate(_ tick: Double) { sd_locate(engine, tick) }
    func locate(section: UInt32) { sd_locate_section(engine, section) }
    func setSongMode(_ enabled: Bool) {
        sd_set_mode(engine, Int32(enabled ? SD_MODE_SONG : SD_MODE_PATTERN))
    }
    func allNotesOff() { sd_all_notes_off(engine) }
    func setBend(_ semitones: Float) { sd_set_bend(engine, semitones) }
    func playDeck(from: Double, to: Double, loop: Bool) {
        sd_deck_play(engine, from, to, loop)
    }
    func setDeckRange(from: Double, to: Double, loop: Bool) {
        sd_deck_set_range(engine, from, to, loop)
    }
    func stopDeck() { sd_deck_stop(engine) }
    func setDeckGain(_ gain: Float) { sd_deck_set_gain(engine, gain) }

    func render(frames: Int, block: Int = 128) -> (left: [Float], right: [Float]) {
        guard frames > 0 else { return ([], []) }
        let leftPointer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let rightPointer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        leftPointer.initialize(repeating: 0, count: frames)
        rightPointer.initialize(repeating: 0, count: frames)
        var done = 0
        while done < frames {
            let chunk = min(block, frames - done)
            sd_render(engine, leftPointer + done, rightPointer + done, UInt32(chunk))
            done += chunk
        }
        let left = Array(UnsafeBufferPointer(start: leftPointer, count: frames))
        let right = Array(UnsafeBufferPointer(start: rightPointer, count: frames))
        leftPointer.deallocate()
        rightPointer.deallocate()
        return (left, right)
    }

    func renderRaw(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                   frames: UInt32) {
        sd_render(engine, left, right, frames)
    }

    func hits() -> [SDHit] {
        var result: [SDHit] = []
        let capacity = 512
        var buffer = [SDHit](repeating: SDHit(), count: capacity)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                sd_poll_hits(engine, pointer.baseAddress, UInt32(capacity))
            }
            if count == 0 { break }
            result.append(contentsOf: buffer[0..<Int(count)])
            if count < UInt32(capacity) { break }
        }
        return result
    }

    func tokens() -> [UInt64] {
        var result: [UInt64] = []
        let capacity = 256
        var buffer = [UInt64](repeating: 0, count: capacity)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { pointer in
                sd_poll_released_tokens(engine, pointer.baseAddress, UInt32(capacity))
            }
            if count == 0 { break }
            result.append(contentsOf: buffer[0..<Int(count)])
            if count < UInt32(capacity) { break }
        }
        return result
    }

    func status() -> SDStatus {
        var value = SDStatus()
        sd_get_status(engine, &value)
        return value
    }
}

private func makePad(
    startFrame: Double = 0, endFrame: Double = 0, gain: Float = 1, pan: Float = 0,
    semitones: Float = 0, attackMs: Float = 0, releaseMs: Float = 12,
    cutoffHz: Float = 20_000, resonance: Float = 0, drive: Float = 0, crush: Float = 0,
    delaySend: Float = 0, reverbSend: Float = 0, velocitySensitivity: Float = 0,
    playMode: Int = SD_PLAY_ONE_SHOT, filterType: Int = SD_FILTER_OFF,
    chokeGroup: Int32 = 0, reverse: Bool = false, mono: Bool = true,
    mute: Bool = false, solo: Bool = false
) -> SDPadParams {
    var p = SDPadParams()
    p.startFrame = startFrame
    p.endFrame = endFrame
    p.gain = gain
    p.pan = pan
    p.semitones = semitones
    p.attackMs = attackMs
    p.releaseMs = releaseMs
    p.cutoffHz = cutoffHz
    p.resonance = resonance
    p.drive = drive
    p.crush = crush
    p.delaySend = delaySend
    p.reverbSend = reverbSend
    p.velocitySensitivity = velocitySensitivity
    p.playMode = Int32(playMode)
    p.filterType = Int32(filterType)
    p.chokeGroup = chokeGroup
    p.reverse = reverse
    p.mono = mono
    p.mute = mute
    p.solo = solo
    return p
}

private func makeMaster(
    gain: Float = 1, delayBeats: Float = 0.75, delayFeedback: Float = 0.35,
    delayTone: Float = 0.5, reverbSize: Float = 0.45, reverbDamping: Float = 0.5,
    compressor: Float = 0, djFilter: Float = 0, limiter: Bool = false
) -> SDMasterParams {
    var p = SDMasterParams()
    p.gain = gain
    p.delayBeats = delayBeats
    p.delayFeedback = delayFeedback
    p.delayTone = delayTone
    p.reverbSize = reverbSize
    p.reverbDamping = reverbDamping
    p.compressor = compressor
    p.djFilter = djFilter
    p.limiter = limiter
    return p
}

private func makeEvent(
    pad: Int, tick: UInt32, durationTicks: UInt32 = 240, armTick: Double = 0,
    velocity: Float = 0.8, semitones: Float = 0, probability: Float = 1,
    ratchet: UInt16 = 1
) -> SDEvent {
    var e = SDEvent()
    e.tick = tick
    e.durationTicks = durationTicks
    e.armTick = armTick
    e.velocity = velocity
    e.semitones = semitones
    e.probability = probability
    e.pad = UInt16(pad)
    e.ratchet = ratchet
    return e
}

private func makeSection(slot: UInt32, repeats: UInt32 = 1, mutedPads: UInt64 = 0) -> SDSection {
    var s = SDSection()
    s.patternSlot = slot
    s.repeats = repeats
    s.mutedPads = mutedPads
    return s
}

private func padPlayhead(_ status: SDStatus, _ pad: Int) -> Float {
    withUnsafePointer(to: status.padPlayhead) { pointer in
        pointer.withMemoryRebound(to: Float.self, capacity: Int(SD_PAD_COUNT)) { $0[pad] }
    }
}

private func padPeak(_ status: SDStatus, _ pad: Int) -> Float {
    withUnsafePointer(to: status.padPeak) { pointer in
        pointer.withMemoryRebound(to: Float.self, capacity: Int(SD_PAD_COUNT)) { $0[pad] }
    }
}

private func firstNonZero(_ samples: [Float], threshold: Float = 1e-6) -> Int? {
    samples.firstIndex { abs($0) > threshold }
}

private func nonZeroIndices(_ samples: [Float], threshold: Float = 1e-4) -> [Int] {
    var result: [Int] = []
    for (index, value) in samples.enumerated() where abs(value) > threshold {
        result.append(index)
    }
    return result
}

private func maxStep(_ samples: [Float], from: Int = 0, to: Int? = nil) -> Float {
    let end = min(to ?? samples.count, samples.count)
    guard end - from >= 2 else { return 0 }
    var maximum: Float = 0
    for index in (from + 1)..<end {
        let delta = abs(samples[index] - samples[index - 1])
        if delta > maximum { maximum = delta }
    }
    return maximum
}

private func peak(_ samples: [Float], from: Int = 0, to: Int? = nil) -> Float {
    let end = min(to ?? samples.count, samples.count)
    guard from < end else { return 0 }
    var maximum: Float = 0
    for index in from..<end {
        let value = abs(samples[index])
        if value > maximum { maximum = value }
    }
    return maximum
}

private func rms(_ samples: [Float], from: Int = 0, to: Int? = nil) -> Double {
    let end = min(to ?? samples.count, samples.count)
    guard from < end else { return 0 }
    var sum = 0.0
    for index in from..<end {
        let value = Double(samples[index])
        sum += value * value
    }
    return sqrt(sum / Double(end - from))
}

private func zeroCrossingFrequency(_ samples: [Float], from: Int = 0, to: Int? = nil,
                                   sampleRate: Double = 48_000) -> Double {
    let end = min(to ?? samples.count, samples.count)
    guard end - from > 1 else { return 0 }
    var crossings = 0
    for index in (from + 1)..<end {
        if samples[index - 1] <= 0 && samples[index] > 0 { crossings += 1 }
    }
    let seconds = Double(end - from) / sampleRate
    return seconds > 0 ? Double(crossings) / seconds : 0
}

private func toneAmplitude(_ samples: [Float], frequency: Double,
                           from: Int = 0, to: Int? = nil, sampleRate: Double = 48_000) -> Double {
    let end = min(to ?? samples.count, samples.count)
    let count = end - from
    guard count > 0 else { return 0 }
    let omega = 2.0 * Double.pi * frequency / sampleRate
    var real = 0.0
    var imaginary = 0.0
    for index in 0..<count {
        let value = Double(samples[from + index])
        let phase = omega * Double(index)
        real += value * cos(phase)
        imaginary -= value * sin(phase)
    }
    return 2.0 * sqrt(real * real + imaginary * imaginary) / Double(count)
}

// MARK: - Kernel tests

@Suite("Kernel")
struct KernelTests {

    @Test func triggerTimingIsSampleAccurate() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 512)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setParams(0, makePad(pan: -1))

        harness.trigger(0, velocity: 1, lane: UInt32(SD_LANE_UI))
        let direct = harness.render(frames: 64)
        #expect(direct.left[0] == 1)
        #expect(direct.left[1] == 0)
        #expect(peak(direct.right) == 0)

        let midiHarness = KernelHarness()
        midiHarness.setPadBuffer(0, impulse, token: 1)
        midiHarness.setParams(0, makePad(pan: -1))
        midiHarness.trigger(0, velocity: 1, lane: UInt32(SD_LANE_MIDI))
        let midiDirect = midiHarness.render(frames: 64)
        #expect(midiDirect.left[0] == 1)
        #expect(midiDirect.left[1] == 0)

        let seq = KernelHarness()
        seq.setPadBuffer(0, impulse, token: 1)
        seq.setParams(0, makePad(pan: -1))
        seq.setTempo(120)
        seq.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 240)])
        seq.play()
        let rendered = seq.render(frames: 7000)
        #expect(firstNonZero(rendered.left) == 6000)
        #expect(rendered.left[6000] == 1)
        let hits = seq.hits()
        #expect(hits.count == 1)
        #expect(hits[0].pad == 0)
        #expect(hits[0].lane == UInt8(SD_LANE_SEQUENCER))
        #expect(abs(hits[0].tick - 240) < 1e-6)
        #expect(abs(hits[0].absoluteTick - 240) < 1e-6)
        #expect(hits[0].patternSlot == 0)
        #expect(hits[0].transportPlaying)
        #expect(!hits[0].isRelease)
    }

    @Test func tempoChangeKeepsMusicalPosition() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 512)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setParams(0, makePad(pan: -1))
        harness.setTempo(120)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 1440)])
        harness.play()

        let firstHalf = harness.render(frames: 24_000)
        #expect(firstNonZero(firstHalf.left) == nil)
        let midpoint = harness.status()
        #expect(abs(midpoint.tick - 960) < 1e-3)
        #expect(abs(midpoint.absoluteTick - 960) < 1e-3)

        harness.setTempo(60)
        let oneSample = harness.render(frames: 1)
        #expect(abs(oneSample.left[0]) < 1e-7)
        let afterOne = harness.status()
        #expect(abs(afterOne.tick - 960.02) < 1e-3)

        let secondHalf = harness.render(frames: 24_000)
        #expect(firstNonZero(secondHalf.left) == 23_999)
        let hits = harness.hits()
        #expect(hits.count == 1)
        #expect(abs(hits[0].tick - 1440) < 1e-6)
        #expect(abs(hits[0].absoluteTick - 1440) < 1e-6)

        let fast = KernelHarness()
        fast.setPadBuffer(0, impulse, token: 1)
        fast.setParams(0, makePad(pan: -1))
        fast.setTempo(240)
        fast.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 240)])
        fast.play()
        let fastRendered = fast.render(frames: 4000)
        #expect(firstNonZero(fastRendered.left) == 3000)
    }

    @Test func swingTimingAndInterpolation() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        let ticks: [UInt32] = [0, 60, 240, 300, 360, 480, 720, 840]
        for pad in 0..<ticks.count {
            harness.setPadBuffer(pad, impulse, token: 1)
            harness.setParams(pad, makePad(pan: -1))
        }
        harness.setTempo(120)
        harness.setSwing(0.625)
        let events = ticks.enumerated().map { index, tick in
            makeEvent(pad: index, tick: tick)
        }
        harness.setPattern(slot: 0, events: events)
        harness.play()

        let rendered = harness.render(frames: 25_000)
        let expectedFrames = [0, 1875, 7500, 8625, 9750, 12_000, 19_500, 21_750]
        #expect(nonZeroIndices(rendered.left) == expectedFrames)

        let hits = harness.hits()
        #expect(hits.count == ticks.count)
        #expect(hits.map(\.pad) == Array(0..<UInt16(ticks.count)))
        for (hit, tick) in zip(hits, ticks) {
            #expect(abs(hit.tick - Double(tick)) < 1e-6)
            #expect(abs(hit.absoluteTick - Double(tick)) < 1e-6)
        }
    }

    @Test func playModesEnvelopesAndRegions() {
        let oneShot = KernelHarness()
        let constant = TestAudio.constant(1, frameCount: 480)
        oneShot.setPadBuffer(0, constant, token: 1)
        oneShot.setParams(0, makePad(pan: -1, playMode: SD_PLAY_ONE_SHOT))
        oneShot.trigger(0, velocity: 1)
        let started = oneShot.render(frames: 100)
        #expect(abs(started.left[50] - 1) < 1e-5)
        oneShot.release(0)
        let afterRelease = oneShot.render(frames: 100)
        #expect(abs(afterRelease.left[50] - 1) < 1e-5)
        let releaseHits = oneShot.hits()
        #expect(releaseHits.contains { $0.isRelease && $0.pad == 0 })
        #expect(oneShot.status().activeVoices == 1)
        let tail = oneShot.render(frames: 700)
        #expect(oneShot.status().activeVoices == 0)
        #expect(abs(tail.left[600]) < 1e-6)

        let gate = KernelHarness()
        let longConstant = TestAudio.constant(1, frameCount: 2000)
        gate.setPadBuffer(0, longConstant, token: 1)
        gate.setParams(0, makePad(pan: -1, releaseMs: 4, playMode: SD_PLAY_GATE))
        gate.trigger(0, velocity: 1)
        let gateStart = gate.render(frames: 100)
        #expect(abs(gateStart.left[50] - 1) < 1e-5)
        gate.release(0)
        let gateRelease = gate.render(frames: 300)
        #expect(gateRelease.left[95] > 0.3 && gateRelease.left[95] < 0.7)
        #expect(abs(gateRelease.left[192]) < 1e-5)
        #expect(gate.status().activeVoices == 0)
        let afterGate = gate.render(frames: 500)
        #expect(peak(afterGate.left) < 1e-6)

        let loop = KernelHarness()
        let loopConstant = TestAudio.constant(1, frameCount: 1000)
        loop.setPadBuffer(0, loopConstant, token: 1)
        loop.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_LOOP))
        loop.trigger(0, velocity: 1)
        let looped = loop.render(frames: 5000)
        #expect(peak(looped.left, from: 200, to: 4800) > 0.99)
        #expect(loop.status().activeVoices == 1)
        loop.release(0)
        let loopRelease = loop.render(frames: 300)
        #expect(loop.status().activeVoices == 0)
        #expect(abs(loopRelease.left[200]) < 1e-5)

        let region = KernelHarness()
        let ramp = TestAudio.ramp(frameCount: 1000)
        region.setPadBuffer(0, ramp, token: 1)
        region.setParams(0, makePad(startFrame: 200, endFrame: 800, pan: -1))
        region.trigger(0, velocity: 1)
        let forward = region.render(frames: 700)
        #expect(abs(forward.left[0] - 0.2) < 1e-4)
        #expect(abs(forward.left[1] - 0.201) < 1e-4)
        #expect(abs(forward.left[100] - 0.3) < 1e-4)
        #expect(region.status().activeVoices == 0)

        let reverse = KernelHarness()
        reverse.setPadBuffer(0, ramp, token: 1)
        reverse.setParams(0, makePad(startFrame: 200, endFrame: 800, pan: -1, reverse: true))
        reverse.trigger(0, velocity: 1)
        let backward = reverse.render(frames: 700)
        #expect(abs(backward.left[0] - 0.799) < 1e-4)
        #expect(abs(backward.left[1] - 0.798) < 1e-4)
        #expect(abs(backward.left[100] - 0.699) < 1e-4)
        #expect(reverse.status().activeVoices == 0)

        let clamped = KernelHarness()
        clamped.setPadBuffer(0, TestAudio.constant(1, frameCount: 240), token: 1)
        clamped.setParams(0, makePad(startFrame: 0, endFrame: 10_000, pan: -1))
        clamped.trigger(0, velocity: 1)
        let clampedOut = clamped.render(frames: 500)
        #expect(clamped.status().activeVoices == 0)
        #expect(peak(clampedOut.left, from: 300) < 1e-5)

        let attack = KernelHarness()
        let shortConstant = TestAudio.constant(1, frameCount: 2000)
        attack.setPadBuffer(0, shortConstant, token: 1)
        attack.setParams(0, makePad(pan: -1, attackMs: 10))
        attack.trigger(0, velocity: 1)
        let attacked = attack.render(frames: 600)
        #expect(abs(attacked.left[0] - 1.0 / 480.0) < 1e-4)
        #expect(abs(attacked.left[239] - 0.5) < 1e-3)
        #expect(abs(attacked.left[479] - 1) < 1e-4)
        #expect(abs(attacked.left[500] - 1) < 1e-4)

        let velocity = KernelHarness()
        velocity.setPadBuffer(0, TestAudio.constant(1, frameCount: 2000), token: 1)
        velocity.setPadBuffer(1, TestAudio.constant(1, frameCount: 2000), token: 2)
        velocity.setParams(0, makePad(pan: -1, velocitySensitivity: 0))
        velocity.setParams(1, makePad(pan: 1, velocitySensitivity: 1))
        velocity.trigger(0, velocity: 0.25)
        velocity.trigger(1, velocity: 0.25)
        let velOut = velocity.render(frames: 16)
        #expect(abs(velOut.left[10] - 1) < 1e-4)
        #expect(abs(velOut.right[10] - 0.25) < 1e-4)
    }

    @Test func loopCrossfadeReverseAndBufferRates() {
        let loop = KernelHarness()
        let ramp = TestAudio.ramp(frameCount: 1000)
        loop.setPadBuffer(0, ramp, token: 1)
        loop.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_LOOP))
        loop.trigger(0, velocity: 1)
        let crossfaded = loop.render(frames: 4000)
        #expect(maxStep(crossfaded.left, from: 10) < 0.015)
        #expect(loop.status().activeVoices == 1)

        let shortLoop = KernelHarness()
        let shortRamp = TestAudio.ramp(frameCount: 200)
        shortLoop.setPadBuffer(0, shortRamp, token: 1)
        shortLoop.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_LOOP))
        shortLoop.trigger(0, velocity: 1)
        let shortRendered = shortLoop.render(frames: 2000)
        #expect(maxStep(shortRendered.left, from: 10) < 0.045)
        #expect(shortLoop.status().activeVoices == 1)

        let reverseLoop = KernelHarness()
        reverseLoop.setPadBuffer(0, ramp, token: 1)
        reverseLoop.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_LOOP,
                                         reverse: true))
        reverseLoop.trigger(0, velocity: 1)
        let reverseRendered = reverseLoop.render(frames: 3000)
        #expect(abs(reverseRendered.left[0] - 0.999) < 1e-4)
        #expect(abs(reverseRendered.left[1] - 0.998) < 1e-4)
        #expect(maxStep(reverseRendered.left, from: 10) < 0.015)

        let highRate = KernelHarness()
        let highBuffer = TestAudio.sine(frequency: 1000, frameCount: 48_000,
                                        sampleRate: 96_000, amplitude: 0.5)
        highRate.setPadBuffer(0, highBuffer, token: 1)
        highRate.setParams(0, makePad(pan: -1))
        highRate.trigger(0, velocity: 1)
        let highOut = highRate.render(frames: 26_000)
        let highFrequency = zeroCrossingFrequency(highOut.left, from: 2000, to: 20_000)
        #expect(abs(highFrequency - 1000) < 25)
        #expect(rms(highOut.left, from: 2000, to: 20_000) > 0.28)
        #expect(highRate.status().activeVoices == 0)

        let lowRate = KernelHarness()
        let lowBuffer = TestAudio.sine(frequency: 1000, frameCount: 12_000,
                                       sampleRate: 24_000, amplitude: 0.5)
        lowRate.setPadBuffer(0, lowBuffer, token: 1)
        lowRate.setParams(0, makePad(pan: -1))
        lowRate.trigger(0, velocity: 1)
        let lowHalf = lowRate.render(frames: 20_000)
        let lowFrequency = zeroCrossingFrequency(lowHalf.left, from: 2000, to: 18_000)
        #expect(abs(lowFrequency - 1000) < 25)
        #expect(lowRate.status().activeVoices == 1)
        _ = lowRate.render(frames: 5000)
        #expect(lowRate.status().activeVoices == 0)
    }

    @Test func driveCrushFilterAndPan() {
        let smallDrive = KernelHarness()
        smallDrive.setPadBuffer(0, TestAudio.sine(frequency: 440, frameCount: 20_000,
                                                  amplitude: 0.001), token: 1)
        smallDrive.setParams(0, makePad(pan: -1, drive: 1))
        smallDrive.trigger(0, velocity: 1)
        let smallOut = smallDrive.render(frames: 5000)
        let smallPeak = peak(smallOut.left, from: 500)
        #expect(smallPeak > 0.00098 && smallPeak < 0.00102)

        let largeDrive = KernelHarness()
        largeDrive.setPadBuffer(0, TestAudio.sine(frequency: 440, frameCount: 20_000,
                                                  amplitude: 0.5), token: 1)
        largeDrive.setParams(0, makePad(pan: -1, drive: 1))
        largeDrive.trigger(0, velocity: 1)
        let largeOut = largeDrive.render(frames: 5000)
        let largePeak = peak(largeOut.left, from: 500)
        #expect(largePeak > 0.06 && largePeak < 0.09)

        let clean = KernelHarness()
        clean.setPadBuffer(0, TestAudio.sine(frequency: 440, frameCount: 20_000,
                                             amplitude: 0.5), token: 1)
        clean.setParams(0, makePad(pan: -1, drive: 0))
        clean.trigger(0, velocity: 1)
        let cleanOut = clean.render(frames: 5000)
        #expect(abs(peak(cleanOut.left, from: 500) - 0.5) < 0.005)

        let crushed = KernelHarness()
        crushed.setPadBuffer(0, TestAudio.sine(frequency: 440, frameCount: 20_000,
                                               amplitude: 0.5), token: 1)
        crushed.setParams(0, makePad(pan: -1, crush: 1))
        crushed.trigger(0, velocity: 1)
        let crushedOut = crushed.render(frames: 4000)
        var heldPairsMatch = true
        var quantizationMatches = true
        for index in 400..<3800 {
            let scaled = crushedOut.left[index] * 128
            if abs(scaled - scaled.rounded()) > 2e-3 { quantizationMatches = false }
            if index % 6 == 0 && index + 5 < 3800 {
                if crushedOut.left[index] != crushedOut.left[index + 5] { heldPairsMatch = false }
            }
        }
        #expect(quantizationMatches)
        #expect(heldPairsMatch)

        let bypass = KernelHarness()
        bypass.setPadBuffer(0, TestAudio.sine(frequency: 440, frameCount: 20_000,
                                              amplitude: 0.5), token: 1)
        bypass.setParams(0, makePad(pan: -1, crush: 0))
        bypass.trigger(0, velocity: 1)
        let bypassOut = bypass.render(frames: 500)
        let expected = 0.5 * sin(2.0 * Double.pi * 440.0 * 100.0 / 48_000.0)
        #expect(abs(Double(bypassOut.left[100]) - expected) < 1e-4)

        for pan in [Float(-1), -0.5, 0, 0.5, 1] {
            let harness = KernelHarness()
            harness.setPadBuffer(0, TestAudio.constant(0.5, frameCount: 2000), token: 1)
            harness.setParams(0, makePad(pan: pan))
            harness.trigger(0, velocity: 1)
            let out = harness.render(frames: 16)
            let expectedL = 0.5 * cos((pan + 1) * Float.pi / 4)
            let expectedR = 0.5 * sin((pan + 1) * Float.pi / 4)
            #expect(abs(out.left[10] - expectedL) < 1e-4)
            #expect(abs(out.right[10] - expectedR) < 1e-4)
        }

        func filteredRMS(frequency: Double, cutoff: Float, type: Int,
                         resonance: Float = 0.2) -> Double {
            let harness = KernelHarness()
            harness.setPadBuffer(0, TestAudio.sine(frequency: frequency, frameCount: 16_000,
                                                   amplitude: 0.5), token: 1)
            harness.setParams(0, makePad(pan: -1, cutoffHz: cutoff, resonance: resonance,
                                         filterType: type))
            harness.trigger(0, velocity: 1)
            let out = harness.render(frames: 16_000)
            return rms(out.left, from: 2000, to: 16_000)
        }

        let lpLow = filteredRMS(frequency: 200, cutoff: 1000, type: SD_FILTER_LOW_PASS)
        let lpHigh = filteredRMS(frequency: 10_000, cutoff: 1000, type: SD_FILTER_LOW_PASS)
        let hpLow = filteredRMS(frequency: 200, cutoff: 1000, type: SD_FILTER_HIGH_PASS)
        let hpHigh = filteredRMS(frequency: 10_000, cutoff: 1000, type: SD_FILTER_HIGH_PASS)
        let bpMid = filteredRMS(frequency: 1000, cutoff: 1000, type: SD_FILTER_BAND_PASS)
        let bpLow = filteredRMS(frequency: 100, cutoff: 1000, type: SD_FILTER_BAND_PASS)
        let bpHigh = filteredRMS(frequency: 10_000, cutoff: 1000, type: SD_FILTER_BAND_PASS)
        #expect(lpLow > 0.25)
        #expect(lpHigh < 0.05)
        #expect(hpHigh > 0.25)
        #expect(hpLow < 0.05)
        #expect(bpMid > 0.15)
        #expect(bpMid > bpLow * 3)
        #expect(bpMid > bpHigh * 3)

        for type in [SD_FILTER_LOW_PASS, SD_FILTER_HIGH_PASS, SD_FILTER_BAND_PASS] {
            let harness = KernelHarness()
            harness.setPadBuffer(0, TestAudio.sine(frequency: 1000, frameCount: 24_000,
                                                   amplitude: 0.02), token: 1)
            harness.setParams(0, makePad(pan: -1, cutoffHz: 200, resonance: 1,
                                         filterType: type))
            harness.trigger(0, velocity: 1)
            let first = harness.render(frames: 12_000)
            harness.setParams(0, makePad(pan: -1, cutoffHz: 8000, resonance: 1,
                                         filterType: type))
            let second = harness.render(frames: 12_000)
            let combined = first.left + second.left
            #expect(combined.allSatisfy { $0.isFinite })
            #expect(peak(combined) < 5)
        }
    }

    @Test func chokeMonoAndStealing() {
        let choke = KernelHarness()
        let buffer = TestAudio.constant(0.25, frameCount: 4000)
        choke.setPadBuffer(0, buffer, token: 1)
        choke.setPadBuffer(1, TestAudio.constant(0.25, frameCount: 4000), token: 2)
        choke.setParams(0, makePad(pan: -1, chokeGroup: 1, mono: false))
        choke.setParams(1, makePad(pan: 1, chokeGroup: 1, mono: false))
        choke.trigger(0, velocity: 1)
        _ = choke.render(frames: 1000)
        choke.trigger(1, velocity: 1)
        let choked = choke.render(frames: 1000)
        #expect(maxStep(choked.left, from: 0, to: 400) < 0.005)
        #expect(abs(choked.left[400]) < 1e-5)
        #expect(abs(choked.right[400] - 0.25) < 1e-4)
        let chokeStatus = choke.status()
        #expect(padPlayhead(chokeStatus, 0) < 0)
        #expect(padPlayhead(chokeStatus, 1) >= 0)

        let mono = KernelHarness()
        mono.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 8000), token: 1)
        mono.setParams(0, makePad(pan: -1, attackMs: 5, mono: true))
        mono.trigger(0, velocity: 1)
        let monoBefore = mono.render(frames: 2000)
        mono.trigger(0, velocity: 1)
        let monoAfter = mono.render(frames: 1000)
        let monoCombined = monoBefore.left + monoAfter.left
        #expect(maxStep(monoCombined, from: 1800, to: 2400) < 0.005)
        #expect(mono.status().activeVoices == 1)

        let poly = KernelHarness()
        poly.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 8000), token: 1)
        poly.setParams(0, makePad(pan: -1, attackMs: 5, mono: false))
        poly.trigger(0, velocity: 1)
        _ = poly.render(frames: 2000)
        poly.trigger(0, velocity: 1)
        _ = poly.render(frames: 1000)
        #expect(poly.status().activeVoices == 2)

        let quietRelease = KernelHarness()
        let quietBuffer = TestAudio.constant(0.01, frameCount: 8000)
        for pad in 0..<64 {
            quietRelease.setPadBuffer(pad, quietBuffer, token: 1)
            quietRelease.setParams(pad, makePad(pan: -1, attackMs: 2,
                                                playMode: SD_PLAY_GATE, mono: false))
        }
        for pad in 0..<64 { quietRelease.trigger(pad, velocity: 1) }
        _ = quietRelease.render(frames: 500)
        quietRelease.release(10)
        quietRelease.trigger(0, velocity: 1)
        _ = quietRelease.render(frames: 128)
        let quietStatus = quietRelease.status()
        #expect(quietStatus.activeVoices == 64)
        #expect(padPlayhead(quietStatus, 10) < 0)
        #expect(padPlayhead(quietStatus, 0) >= 0)
        #expect(padPlayhead(quietStatus, 5) >= 0)

        let oldest = KernelHarness()
        let oldestBuffer = TestAudio.constant(0.01, frameCount: 8000)
        for pad in 0..<64 {
            oldest.setPadBuffer(pad, oldestBuffer, token: 1)
            oldest.setParams(pad, makePad(pan: -1, attackMs: 2, mono: false))
        }
        for pad in 0..<64 { oldest.trigger(pad, velocity: 1) }
        _ = oldest.render(frames: 500)
        oldest.trigger(0, velocity: 1)
        _ = oldest.render(frames: 128)
        let oldestStatus = oldest.status()
        #expect(oldestStatus.activeVoices == 64)
        for pad in 0..<64 {
            #expect(padPlayhead(oldestStatus, pad) >= 0)
        }
    }

    @Test func barQuantisedPatternChange() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setPadBuffer(1, impulse, token: 2)
        harness.setParams(0, makePad(pan: -1))
        harness.setParams(1, makePad(pan: 1))
        harness.setTempo(480)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        harness.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)])
        harness.selectPattern(0, immediately: true)
        harness.play()

        let first = harness.render(frames: 10_000)
        #expect(peak(first.left) > 0.9)
        harness.selectPattern(1, immediately: false)
        let probe = harness.render(frames: 1)
        #expect(harness.status().queuedPatternSlot == 1)
        let second = harness.render(frames: 14_999)
        let combinedLeft = first.left + probe.left + second.left
        let combinedRight = first.right + probe.right + second.right
        #expect(nonZeroIndices(combinedLeft) == [0])
        #expect(nonZeroIndices(combinedRight) == [24_000])
        #expect(harness.status().patternSlot == 1)
        #expect(harness.status().queuedPatternSlot == -1)
        let hits = harness.hits()
        #expect(hits.count == 2)
        #expect(hits[0].pad == 0)
        #expect(abs(hits[0].absoluteTick) < 1e-6)
        #expect(hits[1].pad == 1)
        #expect(abs(hits[1].absoluteTick - 3840) < 1e-6)
        #expect(hits[1].patternSlot == 1)

        let twoBar = KernelHarness()
        twoBar.setPadBuffer(0, impulse, token: 1)
        twoBar.setPadBuffer(1, impulse, token: 2)
        twoBar.setParams(0, makePad(pan: -1))
        twoBar.setParams(1, makePad(pan: 1))
        twoBar.setTempo(480)
        twoBar.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)], lengthTicks: 7680)
        twoBar.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)], lengthTicks: 3840)
        twoBar.selectPattern(0, immediately: true)
        twoBar.play()
        _ = twoBar.render(frames: 10_000)
        twoBar.selectPattern(1, immediately: false)
        let twoBarOut = twoBar.render(frames: 15_000)
        #expect(nonZeroIndices(twoBarOut.right) == [14_000])
        #expect(twoBar.status().patternSlot == 1)

        let stopped = KernelHarness()
        stopped.setPadBuffer(0, impulse, token: 1)
        stopped.setPadBuffer(1, impulse, token: 2)
        stopped.setParams(0, makePad(pan: -1))
        stopped.setParams(1, makePad(pan: 1))
        stopped.setTempo(480)
        stopped.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        stopped.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)])
        stopped.selectPattern(1, immediately: false)
        stopped.play()
        let stoppedOut = stopped.render(frames: 100)
        #expect(nonZeroIndices(stoppedOut.right) == [0])
        #expect(nonZeroIndices(stoppedOut.left).isEmpty)
    }

    @Test func songModeSectionsMutesAndFinish() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setPadBuffer(1, impulse, token: 2)
        harness.setParams(0, makePad(pan: -1))
        harness.setParams(1, makePad(pan: 1))
        harness.setTempo(480)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0),
                                             makeEvent(pad: 1, tick: 0)])
        harness.setPattern(slot: 1, events: [makeEvent(pad: 0, tick: 0),
                                             makeEvent(pad: 1, tick: 0)])
        harness.setSongMode(true)
        harness.setSections([makeSection(slot: 0, repeats: 2),
                             makeSection(slot: 1, repeats: 1, mutedPads: 1 << 1)])
        harness.play()

        let segment1 = harness.render(frames: 10_000)
        let status1 = harness.status()
        #expect(status1.playing)
        #expect(status1.sectionIndex == 0)
        #expect(status1.sectionRepeat == 0)
        let segment2 = harness.render(frames: 15_000)
        let status2 = harness.status()
        #expect(status2.sectionIndex == 0)
        #expect(status2.sectionRepeat == 1)
        let segment3 = harness.render(frames: 24_000)
        let status3 = harness.status()
        #expect(status3.sectionIndex == 1)
        #expect(status3.sectionRepeat == 0)
        let segment4 = harness.render(frames: 25_000)
        let status4 = harness.status()
        #expect(status4.songFinished)
        #expect(!status4.playing)
        #expect(status4.patternSlot == -1)
        #expect(status4.sectionIndex == 1)
        #expect(status4.tick == 0)

        let left = segment1.left + segment2.left + segment3.left + segment4.left
        let right = segment1.right + segment2.right + segment3.right + segment4.right
        #expect(nonZeroIndices(left) == [0, 24_000, 48_000])
        #expect(nonZeroIndices(right) == [0, 24_000])

        let hits = harness.hits()
        #expect(hits.count == 5)
        #expect(hits.map(\.pad) == [0, 1, 0, 1, 0])
        #expect(hits.map(\.patternSlot) == [0, 0, 0, 0, 1])
        #expect(abs(hits[0].absoluteTick) < 1e-6)
        #expect(abs(hits[1].absoluteTick) < 1e-6)
        #expect(abs(hits[2].absoluteTick - 3840) < 1e-6)
        #expect(abs(hits[3].absoluteTick - 3840) < 1e-6)
        #expect(abs(hits[4].absoluteTick - 7680) < 1e-6)
    }

    @Test func countInMetronomeAndArmTick() {
        let harness = KernelHarness()
        harness.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        harness.setParams(0, makePad(pan: -1))
        harness.setTempo(480)
        harness.setMetronome(true, gain: 1)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        harness.play(countIn: 4)

        let c1 = harness.render(frames: 1200)
        #expect(harness.status().countInBeatsLeft == 4)
        #expect(harness.status().playing)
        #expect(harness.hits().isEmpty)
        _ = c1

        let c2 = harness.render(frames: 5400)
        #expect(harness.status().countInBeatsLeft == 3)
        let c3 = harness.render(frames: 6000)
        #expect(harness.status().countInBeatsLeft == 2)
        let c4 = harness.render(frames: 6000)
        #expect(harness.status().countInBeatsLeft == 1)
        let c5 = harness.render(frames: 5400)
        #expect(harness.status().countInBeatsLeft == 0)
        #expect(harness.status().patternSlot == 0)
        let start = harness.render(frames: 100)
        let hits = harness.hits()
        #expect(hits.count == 1)
        #expect(hits[0].pad == 0)
        #expect(abs(hits[0].absoluteTick) < 1e-6)
        #expect(abs(hits[0].tick) < 1e-6)
        #expect(hits[0].transportPlaying)
        #expect(abs(start.left[0] - 1) < 1e-4)

        let clicks = c1.left + c2.left + c3.left + c4.left + c5.left
        let accentPeak = peak(clicks, from: 0, to: 400)
        let normalPeak = peak(clicks, from: 6000, to: 6400)
        #expect(accentPeak > normalPeak * 1.7)
        #expect(normalPeak > 0.35)
        let accentFrequency = zeroCrossingFrequency(clicks, from: 0, to: 600)
        let normalFrequency = zeroCrossingFrequency(clicks, from: 6000, to: 6600)
        #expect(abs(accentFrequency - 1600) < 150)
        #expect(abs(normalFrequency - 1000) < 120)

        let silent = KernelHarness()
        silent.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        silent.setParams(0, makePad(pan: -1))
        silent.setTempo(480)
        silent.setMetronome(false)
        silent.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        silent.play(countIn: 4)
        let silentOut = silent.render(frames: 24_100)
        #expect(nonZeroIndices(silentOut.left) == [24_000])
        #expect(silent.hits().count == 1)

        let armed = KernelHarness()
        armed.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        armed.setParams(0, makePad(pan: -1))
        armed.setTempo(480)
        armed.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 240, armTick: 1000)])
        armed.play()
        let armedOut = armed.render(frames: 26_000)
        #expect(firstNonZero(armedOut.left) == 25_500)
        let armedHits = armed.hits()
        #expect(armedHits.count == 1)
        #expect(abs(armedHits[0].tick - 240) < 1e-6)
        #expect(abs(armedHits[0].absoluteTick - 4080) < 1e-6)

        let toggled = KernelHarness()
        toggled.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        toggled.setParams(0, makePad(pan: -1))
        toggled.setTempo(480)
        toggled.setMetronome(false)
        toggled.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        toggled.play()
        _ = toggled.render(frames: 10_000)
        toggled.setMetronome(true, gain: 1)
        let silentLeadIn = toggled.render(frames: 100)
        #expect(peak(silentLeadIn.left) == 0)
        let clickOut = toggled.render(frames: 2000)
        #expect(firstNonZero(clickOut.left) == 1901)
    }

    @Test func deterministicProbability() {
        func run(seed: UInt64, probability: Float) -> (hits: [SDHit], audio: [Float]) {
            let harness = KernelHarness()
            let impulse = TestAudio.impulse(frameCount: 128)
            for pad in 0..<32 {
                harness.setPadBuffer(pad, impulse, token: 1)
                harness.setParams(pad, makePad(pan: -1))
            }
            harness.setTempo(480)
            harness.setSeed(seed)
            let events = (0..<32).map { index in
                makeEvent(pad: index, tick: UInt32(index * 240), probability: probability)
            }
            harness.setPattern(slot: 0, events: events, lengthTicks: 7680)
            harness.play()
            let out = harness.render(frames: 48_000)
            return (harness.hits(), out.left)
        }

        let first = run(seed: 12345, probability: 0.5)
        let second = run(seed: 12345, probability: 0.5)
        #expect(first.hits.count == second.hits.count)
        #expect(first.hits.map(\.pad) == second.hits.map(\.pad))
        #expect(first.hits.map(\.tick) == second.hits.map(\.tick))
        #expect(first.audio == second.audio)

        let other = run(seed: 54321, probability: 0.5)
        #expect(other.hits.map(\.pad) != first.hits.map(\.pad)
                || other.hits.count != first.hits.count)

        let zero = run(seed: 999, probability: 0)
        #expect(zero.hits.isEmpty)
        let always = run(seed: 999, probability: 1)
        #expect(always.hits.count == 32)
    }

    @Test func ratchets() {
        let oneShot = KernelHarness()
        oneShot.setPadBuffer(0, TestAudio.impulse(frameCount: 128), token: 1)
        oneShot.setParams(0, makePad(pan: -1, playMode: SD_PLAY_ONE_SHOT))
        oneShot.setTempo(480)
        oneShot.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0, durationTicks: 240,
                                                       ratchet: 4)])
        oneShot.play()
        let oneShotOut = oneShot.render(frames: 3000)
        #expect(nonZeroIndices(oneShotOut.left) == [0, 375, 750, 1125])
        let oneShotHits = oneShot.hits()
        #expect(oneShotHits.count == 4)
        #expect(oneShotHits.allSatisfy { !$0.isRelease })
        for (hit, tick) in zip(oneShotHits, [0.0, 60, 120, 180]) {
            #expect(abs(hit.absoluteTick - tick) < 1e-6)
        }

        let gate = KernelHarness()
        gate.setPadBuffer(0, TestAudio.constant(1, frameCount: 4000), token: 1)
        gate.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_GATE))
        gate.setTempo(480)
        gate.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0, durationTicks: 240,
                                                    ratchet: 4)])
        gate.play()
        _ = gate.render(frames: 4000)
        let gateHits = gate.hits()
        let triggers = gateHits.filter { !$0.isRelease }
        let releases = gateHits.filter { $0.isRelease }
        #expect(triggers.count == 4)
        #expect(releases.count == 4)
        for (hit, tick) in zip(triggers, [0.0, 60, 120, 180]) {
            #expect(abs(hit.absoluteTick - tick) < 1e-6)
        }
        for (hit, tick) in zip(releases, [60.0, 120, 180, 240]) {
            #expect(abs(hit.absoluteTick - tick) < 1e-6)
        }

        let ratchetZero = KernelHarness()
        ratchetZero.setPadBuffer(0, TestAudio.constant(1, frameCount: 4000), token: 1)
        ratchetZero.setParams(0, makePad(pan: -1, releaseMs: 3, playMode: SD_PLAY_GATE))
        ratchetZero.setTempo(480)
        ratchetZero.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0, durationTicks: 480,
                                                           ratchet: 0)])
        ratchetZero.play()
        _ = ratchetZero.render(frames: 4000)
        let zeroHits = ratchetZero.hits()
        #expect(zeroHits.count == 2)
        #expect(!zeroHits[0].isRelease)
        #expect(zeroHits[1].isRelease)
        #expect(abs(zeroHits[0].absoluteTick) < 1e-6)
        #expect(abs(zeroHits[1].absoluteTick - 240) < 1e-6)
    }

    @Test func livePatternEditsWithoutLostOrDoubledNotes() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        for pad in 0..<4 {
            harness.setPadBuffer(pad, impulse, token: UInt64(pad + 1))
            harness.setParams(pad, makePad(pan: -1))
        }
        harness.setTempo(120)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 480)])
        harness.play()

        let first = harness.render(frames: 6100)
        #expect(peak(first.left) == 0)
        harness.setPattern(slot: 0, events: [
            makeEvent(pad: 1, tick: 480),
            makeEvent(pad: 2, tick: 240),
        ])
        let second = harness.render(frames: 2900)
        #expect(peak(second.left) == 0)
        harness.setPattern(slot: 0, events: [
            makeEvent(pad: 2, tick: 480),
            makeEvent(pad: 3, tick: 600),
        ])
        let third = harness.render(frames: 8000)
        #expect(nonZeroIndices(third.left) == [3000, 6000])
        let hits = harness.hits()
        #expect(hits.count == 2)
        #expect(hits.map(\.pad) == [2, 3])
        #expect(abs(hits[0].absoluteTick - 480) < 1e-6)
        #expect(abs(hits[1].absoluteTick - 600) < 1e-6)
        #expect(abs(hits[0].tick - 480) < 1e-6)
        #expect(abs(hits[1].tick - 600) < 1e-6)
    }

    @Test func shortPatternStillQueuesUntilNextBar() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setPadBuffer(1, impulse, token: 2)
        harness.setParams(0, makePad(pan: -1))
        harness.setParams(1, makePad(pan: 1))
        harness.setTempo(480)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)], lengthTicks: 960)
        harness.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)])
        harness.selectPattern(0, immediately: true)
        harness.play()

        let start = harness.render(frames: 10_000)
        #expect(nonZeroIndices(start.left) == [0, 6000])

        harness.selectPattern(1, immediately: false)
        let rest = harness.render(frames: 20_000)
        let left = start.left + rest.left
        let right = start.right + rest.right
        #expect(nonZeroIndices(left) == [0, 6000, 12_000, 18_000])
        #expect(nonZeroIndices(right) == [24_000])
        #expect(harness.status().patternSlot == 1)
        #expect(harness.status().queuedPatternSlot == -1)

        let hits = harness.hits()
        #expect(hits.map(\.pad) == [0, 0, 0, 0, 1])
        #expect(hits.map(\.patternSlot) == [0, 0, 0, 0, 1])
        #expect(zip(hits.map(\.absoluteTick), [0.0, 960, 1920, 2880, 3840]).allSatisfy {
            abs($0 - $1) < 1e-6
        })
    }

    @Test func locateMovesPatternAndSection() {
        let harness = KernelHarness()
        let impulse = TestAudio.impulse(frameCount: 256)
        harness.setPadBuffer(0, impulse, token: 1)
        harness.setPadBuffer(1, impulse, token: 2)
        harness.setParams(0, makePad(pan: -1))
        harness.setParams(1, makePad(pan: 1))
        harness.setTempo(480)
        harness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 480)])
        harness.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)])
        harness.play()
        _ = harness.render(frames: 2000)
        harness.locate(480)
        let located = harness.render(frames: 100)
        #expect(nonZeroIndices(located.left) == [0])
        let locatedHits = harness.hits()
        #expect(locatedHits.count == 1)
        #expect(abs(locatedHits[0].tick - 480) < 1e-6)

        let stopped = KernelHarness()
        stopped.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        stopped.setParams(0, makePad(pan: -1))
        stopped.setTempo(480)
        stopped.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 720)])
        stopped.locate(480)
        _ = stopped.render(frames: 1)
        stopped.play()
        let stoppedOut = stopped.render(frames: 2000)
        #expect(nonZeroIndices(stoppedOut.left) == [1500])

        let song = KernelHarness()
        song.setPadBuffer(0, TestAudio.impulse(frameCount: 256), token: 1)
        song.setPadBuffer(1, TestAudio.impulse(frameCount: 256), token: 2)
        song.setParams(0, makePad(pan: -1))
        song.setParams(1, makePad(pan: 1))
        song.setTempo(480)
        song.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0)])
        song.setPattern(slot: 1, events: [makeEvent(pad: 1, tick: 0)])
        song.setSongMode(true)
        song.setSections([makeSection(slot: 0, repeats: 2), makeSection(slot: 1, repeats: 1)])
        song.play()
        _ = song.render(frames: 100)
        _ = song.hits()
        song.locate(section: 1)
        let sectionOut = song.render(frames: 100)
        #expect(nonZeroIndices(sectionOut.right) == [0])
        let sectionHits = song.hits()
        #expect(sectionHits.count == 1)
        #expect(sectionHits[0].pad == 1)
        #expect(sectionHits[0].patternSlot == 1)
        #expect(song.status().sectionIndex == 1)
        #expect(abs(song.status().tick - 16) < 1e-3)
        #expect(!song.status().songFinished)

        let gate = KernelHarness()
        gate.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 8000), token: 1)
        gate.setParams(0, makePad(pan: -1, releaseMs: 3,
                                  playMode: SD_PLAY_GATE, mono: false))
        gate.setTempo(480)
        gate.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0, durationTicks: 3840)])
        gate.play()
        let beforeLocate = gate.render(frames: 500)
        gate.locate(960)
        let afterLocate = gate.render(frames: 400)
        let locatedGate = beforeLocate.left + afterLocate.left
        #expect(gate.status().activeVoices == 0)
        #expect(maxStep(locatedGate, from: 450, to: 900) < 0.003)
        #expect(gate.hits().contains {
            $0.isRelease && $0.pad == 0 && $0.lane == UInt8(SD_LANE_SEQUENCER)
        })
    }

    @Test func bufferTokensReturnForReplaceDetachAndSharedUse() {
        let harness = KernelHarness()
        let audio = TestAudio.constant(0.2, frameCount: 4800)
        let other = TestAudio.constant(0.3, frameCount: 4800)
        var returned: [UInt64] = []
        func poll() {
            returned.append(contentsOf: harness.tokens())
        }

        harness.setPadBuffer(0, audio, token: 101)
        harness.setPadBuffer(1, audio, token: 102)
        harness.setDeckBuffer(audio, token: 103)
        _ = harness.render(frames: 1)
        poll()
        #expect(returned.isEmpty)

        harness.trigger(0, velocity: 1)
        _ = harness.render(frames: 100)
        harness.setPadBuffer(0, nil)
        _ = harness.render(frames: 100)
        poll()
        #expect(!returned.contains(101))
        _ = harness.render(frames: 300)
        poll()
        #expect(returned.contains(101))
        #expect(!returned.contains(102))

        harness.setPadBuffer(2, audio, token: 201)
        _ = harness.render(frames: 1)
        harness.trigger(2, velocity: 1)
        _ = harness.render(frames: 100)
        harness.setPadBuffer(2, other, token: 202)
        _ = harness.render(frames: 1)
        poll()
        #expect(!returned.contains(201))
        _ = harness.render(frames: 300)
        poll()
        #expect(returned.contains(201))
        harness.setPadBuffer(2, nil)
        _ = harness.render(frames: 1)
        poll()
        #expect(returned.contains(202))

        harness.setPadBuffer(3, audio, token: 301)
        harness.setPadBuffer(4, audio, token: 301)
        harness.setDeckBuffer(audio, token: 301)
        _ = harness.render(frames: 1)
        harness.setPadBuffer(3, nil)
        _ = harness.render(frames: 1)
        poll()
        #expect(!returned.contains(301))
        harness.setPadBuffer(4, nil)
        _ = harness.render(frames: 1)
        poll()
        #expect(!returned.contains(301))
        harness.setDeckBuffer(nil)
        _ = harness.render(frames: 1)
        poll()
        #expect(returned.filter { $0 == 301 }.count == 1)

        harness.setPadBuffer(1, nil)
        harness.setDeckBuffer(nil)
        _ = harness.render(frames: 1)
        poll()
        #expect(returned.contains(102))
        #expect(returned.contains(103))
    }

    @Test func sourceDeckOneShotLoopStopAndLiveRange() {
        let oneShot = KernelHarness()
        let constant = TestAudio.constant(0.25, frameCount: 20_000)
        oneShot.setDeckBuffer(constant, token: 50)
        _ = oneShot.render(frames: 1)
        oneShot.playDeck(from: 100, to: 1000, loop: false)
        let oneShotOut = oneShot.render(frames: 1400)
        #expect(peak(oneShotOut.left, from: 500, to: 800) > 0.24)
        #expect(maxStep(oneShotOut.left, from: 0, to: 1400) < 0.004)
        #expect(peak(oneShotOut.left, from: 1100) < 1e-5)
        #expect(oneShot.status().deckFrame < 0)
        #expect(oneShot.tokens().isEmpty)
        oneShot.setDeckBuffer(nil)
        _ = oneShot.render(frames: 1)
        #expect(oneShot.tokens() == [50])

        let loop = KernelHarness()
        let ramp = TestAudio.ramp(frameCount: 20_000)
        loop.setDeckBuffer(ramp, token: 51)
        _ = loop.render(frames: 1)
        loop.playDeck(from: 0, to: 1000, loop: true)
        let loopOut = loop.render(frames: 4000)
        #expect(maxStep(loopOut.left, from: 300, to: 3900) < 0.01)
        let loopStatus = loop.status()
        #expect(loopStatus.deckFrame >= 0 && loopStatus.deckFrame < 1000)
        loop.setDeckRange(from: 0, to: 4000, loop: true)
        let beforeKeep = loop.status().deckFrame
        let keptOut = loop.render(frames: 100)
        #expect(peak(keptOut.left) > 0.01)
        let afterKeep = loop.status().deckFrame
        #expect(afterKeep > beforeKeep - 2 && afterKeep < beforeKeep + 110)
        loop.setDeckRange(from: 10_000, to: 12_000, loop: true)
        let jumpOut = loop.render(frames: 600)
        #expect(maxStep(jumpOut.left, from: 0, to: 600) < 0.01)
        let jumped = loop.status().deckFrame
        #expect(jumped >= 10_000 && jumped < 10_650)
        loop.stopDeck()
        let stopOut = loop.render(frames: 500)
        let stopCombined = jumpOut.left + stopOut.left
        #expect(maxStep(stopCombined, from: 500, to: 1000) < 0.01)
        #expect(loop.status().deckFrame < 0)
        loop.setDeckBuffer(nil)
        _ = loop.render(frames: 1)
        #expect(loop.tokens().contains(51))
    }

    @Test func sourceDeckHitCarriesAudibleFrame() {
        let harness = KernelHarness()
        let deckAudio = TestAudio.sine(frequency: 440, frameCount: 48_000)
        let padAudio = TestAudio.impulse(frameCount: 64)
        harness.setDeckBuffer(deckAudio, token: 60)
        harness.setPadBuffer(0, padAudio, token: 61)
        harness.setParams(0, makePad(pan: -1))
        _ = harness.render(frames: 1)
        harness.playDeck(from: 1000, to: 5000, loop: true)
        _ = harness.render(frames: 100)
        harness.trigger(0, velocity: 1)
        _ = harness.render(frames: 2)
        let hits = harness.hits()
        #expect(hits.count == 1)
        #expect(abs(hits[0].deckFrame - 1100) < 3)
        let status = harness.status()
        #expect(status.deckFrame >= 1100 && status.deckFrame < 1105)
    }

    @Test func stealPrefersQuietestReleasingThenOldest() {
        func run(gains: (Float, Float), releasePads: [Int]) -> SDStatus {
            let harness = KernelHarness()
            let buffer = TestAudio.constant(0.25, frameCount: 8000)
            for pad in 0..<64 {
                harness.setPadBuffer(pad, buffer, token: 1)
                let value = pad == 62 ? gains.0 : (pad == 63 ? gains.1 : 0.2)
                harness.setParams(pad, makePad(gain: value, pan: -1, releaseMs: 100,
                                               playMode: SD_PLAY_GATE, mono: false))
            }
            for pad in 0..<64 { harness.trigger(pad, velocity: 1) }
            _ = harness.render(frames: 100)
            for pad in releasePads { harness.release(pad) }
            _ = harness.render(frames: 10)
            harness.trigger(0, velocity: 1)
            _ = harness.render(frames: 2)
            return harness.status()
        }

        let quietest = run(gains: (1.0, 0.1), releasePads: [62, 63])
        #expect(quietest.activeVoices == 64)
        #expect(padPlayhead(quietest, 62) >= 0)
        #expect(padPlayhead(quietest, 63) < 0)

        let oldest = run(gains: (0.5, 0.5), releasePads: [62, 63])
        #expect(oldest.activeVoices == 64)
        #expect(padPlayhead(oldest, 62) < 0)
        #expect(padPlayhead(oldest, 63) >= 0)
    }

    @Test func parameterAndTransportChangesAreClickFree() {
        let stopHarness = KernelHarness()
        stopHarness.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 8000), token: 1)
        stopHarness.setParams(0, makePad(pan: -1, releaseMs: 3,
                                         playMode: SD_PLAY_GATE, mono: false))
        stopHarness.setTempo(480)
        stopHarness.setPattern(slot: 0, events: [makeEvent(pad: 0, tick: 0, durationTicks: 3840)])
        stopHarness.play()
        let playing = stopHarness.render(frames: 500)
        stopHarness.stop()
        let stopping = stopHarness.render(frames: 500)
        let stopped = playing.left + stopping.left
        #expect(peak(playing.left, from: 200) > 0.24)
        #expect(maxStep(stopped, from: 400, to: 900) < 0.003)
        #expect(peak(stopping.left, from: 300) < 1e-4)

        let panicHarness = KernelHarness()
        panicHarness.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 4800), token: 1)
        panicHarness.setParams(0, makePad(pan: -1, mono: false))
        panicHarness.trigger(0, velocity: 1)
        let beforePanic = panicHarness.render(frames: 400)
        panicHarness.allNotesOff()
        let afterPanic = panicHarness.render(frames: 400)
        let panicOut = beforePanic.left + afterPanic.left
        #expect(maxStep(panicOut, from: 300, to: 800) < 0.003)
        #expect(panicHarness.status().activeVoices == 0)
        #expect(panicHarness.hits().contains { $0.isRelease && $0.pad == 0 })

        let detachHarness = KernelHarness()
        detachHarness.setPadBuffer(0, TestAudio.constant(0.25, frameCount: 4800), token: 7)
        detachHarness.setParams(0, makePad(pan: -1, mono: false))
        detachHarness.trigger(0, velocity: 1)
        let beforeDetach = detachHarness.render(frames: 400)
        detachHarness.setPadBuffer(0, nil)
        let afterDetach = detachHarness.render(frames: 400)
        let detached = beforeDetach.left + afterDetach.left
        #expect(maxStep(detached, from: 300, to: 800) < 0.003)
        #expect(detachHarness.tokens() == [7])

        let stealHarness = KernelHarness()
        let stealBuffer = TestAudio.constant(0.02, frameCount: 4800)
        for pad in 0..<64 {
            stealHarness.setPadBuffer(pad, stealBuffer, token: 1)
            stealHarness.setParams(pad, makePad(pan: -1, attackMs: 5, mono: false))
        }
        for pad in 0..<64 { stealHarness.trigger(pad, velocity: 1) }
        let beforeSteal = stealHarness.render(frames: 500)
        stealHarness.trigger(0, velocity: 1)
        let afterSteal = stealHarness.render(frames: 300)
        let stolen = beforeSteal.left + afterSteal.left
        #expect(stealHarness.status().activeVoices == 64)
        #expect(maxStep(stolen, from: 450, to: 700) < 0.001)

        let gainHarness = KernelHarness()
        gainHarness.setPadBuffer(0, TestAudio.constant(0.4, frameCount: 4800), token: 1)
        gainHarness.setParams(0, makePad(gain: 1, pan: -1, mono: false))
        gainHarness.trigger(0, velocity: 1)
        let g0 = gainHarness.render(frames: 500)
        gainHarness.setParams(0, makePad(gain: 0.25, pan: -1, mono: false))
        let g1 = gainHarness.render(frames: 500)
        gainHarness.setParams(0, makePad(gain: 1, pan: 1, mono: false))
        let g2 = gainHarness.render(frames: 500)
        let gainLeft = g0.left + g1.left + g2.left
        let gainRight = g0.right + g1.right + g2.right
        #expect(abs(g1.left[499] - 0.1) < 0.01)
        #expect(maxStep(gainLeft, from: 400, to: 1400) < 0.0045)
        #expect(maxStep(gainRight, from: 900, to: 1500) < 0.0045)

        let soloHarness = KernelHarness()
        soloHarness.setPadBuffer(0, TestAudio.constant(0.4, frameCount: 4800), token: 1)
        soloHarness.setPadBuffer(1, TestAudio.constant(0.4, frameCount: 4800), token: 2)
        soloHarness.setParams(0, makePad(pan: -1, mono: false))
        soloHarness.setParams(1, makePad(pan: 1, mono: false))
        soloHarness.trigger(0, velocity: 1)
        soloHarness.trigger(1, velocity: 1)
        let s0 = soloHarness.render(frames: 400)
        soloHarness.setParams(0, makePad(pan: -1, mono: false, mute: true))
        let s1 = soloHarness.render(frames: 400)
        soloHarness.setParams(0, makePad(pan: -1, mono: false))
        let s2 = soloHarness.render(frames: 400)
        soloHarness.setParams(0, makePad(pan: -1, mono: false, solo: true))
        let s3 = soloHarness.render(frames: 400)
        soloHarness.setParams(0, makePad(pan: -1, mono: false))
        let s4 = soloHarness.render(frames: 400)
        let leftAll = s0.left + s1.left + s2.left + s3.left + s4.left
        let rightAll = s0.right + s1.right + s2.right + s3.right + s4.right
        #expect(maxStep(leftAll, from: 300, to: 1900) < 0.0045)
        #expect(maxStep(rightAll, from: 1100, to: 1900) < 0.0045)

        let filterHarness = KernelHarness()
        filterHarness.setPadBuffer(0, TestAudio.sine(frequency: 300, frameCount: 4800,
                                                     amplitude: 0.4), token: 1)
        filterHarness.setParams(0, makePad(pan: -1, cutoffHz: 100, resonance: 0.7,
                                           filterType: SD_FILTER_LOW_PASS))
        filterHarness.trigger(0, velocity: 1)
        let f0 = filterHarness.render(frames: 1000)
        filterHarness.setParams(0, makePad(pan: -1, cutoffHz: 8000, resonance: 0.2,
                                           filterType: SD_FILTER_LOW_PASS))
        let f1 = filterHarness.render(frames: 1000)
        let filtered = f0.left + f1.left
        #expect(rms(f1.left, from: 500, to: 1000) > rms(f0.left, from: 500, to: 1000) * 1.5)
        #expect(maxStep(filtered, from: 900, to: 1400) < 0.04)

        let masterHarness = KernelHarness()
        masterHarness.setPadBuffer(0, TestAudio.constant(0.4, frameCount: 4800), token: 1)
        masterHarness.setParams(0, makePad(pan: -1))
        masterHarness.setMaster(makeMaster(gain: 1))
        masterHarness.trigger(0, velocity: 1)
        let m0 = masterHarness.render(frames: 500)
        masterHarness.setMaster(makeMaster(gain: 0.25))
        let m1 = masterHarness.render(frames: 500)
        masterHarness.setMaster(makeMaster(gain: 1))
        let m2 = masterHarness.render(frames: 500)
        let masterOut = m0.left + m1.left + m2.left
        #expect(maxStep(masterOut, from: 400, to: 1400) < 0.003)
    }

    @Test func nanAndInfinitySamplesNeverEscapeOrPoisonState() {
        let harness = KernelHarness()
        let bad = TestAudio(frameCount: 3000, sampleRate: 48_000) { left, _ in
            for index in 0..<1000 {
                if index % 3 == 0 { left[index] = .nan }
                else if index % 3 == 1 { left[index] = .infinity }
                else { left[index] = -.infinity }
            }
            left[1000] = 1e30
            for index in 1001..<3000 { left[index] = 0.5 }
        }
        harness.setPadBuffer(0, bad, token: 1)
        harness.setParams(0, makePad(pan: 0.2, cutoffHz: 1000, resonance: 0.8,
                                     drive: 1, crush: 1, delaySend: 1, reverbSend: 1,
                                     filterType: SD_FILTER_LOW_PASS))
        harness.trigger(0, velocity: 1)
        let first = harness.render(frames: 4000)
        #expect(first.left.allSatisfy { $0.isFinite && abs($0) <= 32 })
        #expect(first.right.allSatisfy { $0.isFinite && abs($0) <= 32 })
        #expect(peak(first.left, from: 1500, to: 2800) > 0.02)

        harness.setPadBuffer(1, TestAudio.constant(0.3, frameCount: 4000), token: 2)
        harness.setParams(1, makePad(pan: 0.1, cutoffHz: 4000,
                                     filterType: SD_FILTER_LOW_PASS))
        harness.setMaster(makeMaster(gain: 1, delayBeats: .nan, delayFeedback: .nan,
                                     delayTone: .nan, reverbSize: .nan,
                                     reverbDamping: .nan, compressor: .nan,
                                     djFilter: .nan, limiter: false))
        harness.trigger(1, velocity: 1)
        let second = harness.render(frames: 4000)
        #expect(second.left.allSatisfy { $0.isFinite && abs($0) <= 32 })
        #expect(second.right.allSatisfy { $0.isFinite && abs($0) <= 32 })
    }

    @Test func stemsSumToLinearMixWithin90dB() {
        let frames = 8000
        let buffer0 = TestAudio.sine(frequency: 220, frameCount: 16_000, amplitude: 0.35)
        let buffer1 = TestAudio.sine(frequency: 330, frameCount: 16_000, amplitude: 0.3)
        let pad0 = makePad(pan: -0.4, cutoffHz: 4000, resonance: 0.2, drive: 0.2,
                           delaySend: 0.4, reverbSend: 0.35,
                           filterType: SD_FILTER_LOW_PASS, mono: false)
        let pad1 = makePad(pan: 0.5, cutoffHz: 6000, drive: 0.1, delaySend: 0.25,
                           reverbSend: 0.5, filterType: SD_FILTER_HIGH_PASS, mono: false)
        let master = makeMaster(gain: 0.7, delayBeats: 0.5, delayFeedback: 0.3,
                                delayTone: 0.7, reverbSize: 0.5, reverbDamping: 0.4,
                                compressor: 0, djFilter: 0, limiter: false)

        func render(trigger0: Bool, trigger1: Bool) -> ([Float], [Float]) {
            let harness = KernelHarness()
            harness.setPadBuffer(0, buffer0, token: 1)
            harness.setPadBuffer(1, buffer1, token: 2)
            harness.setParams(0, pad0)
            harness.setParams(1, pad1)
            harness.setMaster(master)
            if trigger0 { harness.trigger(0, velocity: 1) }
            if trigger1 { harness.trigger(1, velocity: 1) }
            let out = harness.render(frames: frames)
            return (out.left, out.right)
        }

        let mix = render(trigger0: true, trigger1: true)
        let stem0 = render(trigger0: true, trigger1: false)
        let stem1 = render(trigger0: false, trigger1: true)

        func errorDb(_ mix: [Float], _ a: [Float], _ b: [Float]) -> Double {
            var error = 0.0
            var reference = 0.0
            for index in 0..<mix.count {
                let difference = Double(mix[index]) - (Double(a[index]) + Double(b[index]))
                error += difference * difference
                reference += Double(mix[index]) * Double(mix[index])
            }
            return 10.0 * log10(max(error, 1e-30) / max(reference, 1e-30))
        }

        let leftDb = errorDb(mix.0, stem0.0, stem1.0)
        let rightDb = errorDb(mix.1, stem0.1, stem1.1)
        print("STEM_ERROR_L_DB \(leftDb) R_DB \(rightDb)")
        #expect(leftDb < -90)
        #expect(rightDb < -90)
    }

    @Test func limiterEnforcesMinusPointThreeDbCeiling() {
        let ceiling = Float(pow(10.0, -0.3 / 20.0))
        let unlimited = KernelHarness()
        unlimited.setPadBuffer(0, TestAudio.constant(1.0, frameCount: 4800), token: 1)
        unlimited.setParams(0, makePad(gain: 2, pan: 0))
        unlimited.setMaster(makeMaster(gain: 1, limiter: false))
        unlimited.trigger(0, velocity: 1)
        let raw = unlimited.render(frames: 2000)
        #expect(peak(raw.left) > 1.3)

        let limited = KernelHarness()
        limited.setPadBuffer(0, TestAudio.constant(1.0, frameCount: 4800), token: 1)
        limited.setParams(0, makePad(gain: 2, pan: 0))
        limited.setMaster(makeMaster(gain: 1, limiter: true))
        limited.trigger(0, velocity: 1)
        let out = limited.render(frames: 4800)
        let leftPeak = peak(out.left, from: 500)
        let rightPeak = peak(out.right, from: 500)
        #expect(leftPeak <= ceiling + 1e-4)
        #expect(rightPeak <= ceiling + 1e-4)
        #expect(leftPeak > ceiling - 0.01)
        #expect(rightPeak > ceiling - 0.01)
        #expect(limited.status().gainReductionDb > 0.5)
    }

    @Test func bandLimitedPitchShiftDoesNotAliasBadly() {
        let pass = KernelHarness()
        pass.setPadBuffer(0, TestAudio.sine(frequency: 1000, frameCount: 24_000,
                                            amplitude: 0.5), token: 1)
        pass.setParams(0, makePad(pan: -1, semitones: 24))
        pass.trigger(0, velocity: 1)
        let passOut = pass.render(frames: 5000)
        let passed = toneAmplitude(passOut.left, frequency: 4000, from: 500, to: 4500)
        #expect(passed > 0.35)

        let octave = KernelHarness()
        octave.setPadBuffer(0, TestAudio.sine(frequency: 8000, frameCount: 24_000,
                                              amplitude: 0.5), token: 1)
        octave.setParams(0, makePad(pan: -1, semitones: 12))
        octave.trigger(0, velocity: 1)
        let octaveOut = octave.render(frames: 5000)
        let octaveTone = toneAmplitude(octaveOut.left, frequency: 16_000, from: 500, to: 4500)
        #expect(octaveTone > 0.3)

        let alias = KernelHarness()
        alias.setPadBuffer(0, TestAudio.sine(frequency: 8000, frameCount: 24_000,
                                             amplitude: 0.5), token: 1)
        alias.setParams(0, makePad(pan: -1, semitones: 24))
        alias.trigger(0, velocity: 1)
        let aliasOut = alias.render(frames: 5000)
        let reflected = toneAmplitude(aliasOut.left, frequency: 16_000, from: 500, to: 4500)
        #expect(reflected < 0.005)
    }

    @Test func statusMetersDecayAndRenderLoadIsSmoothed() {
        let harness = KernelHarness()
        harness.setPadBuffer(0, TestAudio.impulse(frameCount: 480, amplitude: 1), token: 1)
        harness.setParams(0, makePad(pan: -1))
        harness.trigger(0, velocity: 1)
        _ = harness.render(frames: 128)
        let initial = harness.status()
        #expect(initial.masterPeakL > 0.9)
        #expect(padPeak(initial, 0) > 0.9)

        _ = harness.render(frames: 14_400)
        let after300ms = harness.status()
        #expect(after300ms.masterPeakL > 0.08 && after300ms.masterPeakL < 0.12)
        #expect(padPeak(after300ms, 0) > 0.08 && padPeak(after300ms, 0) < 0.12)

        _ = harness.render(frames: 14_400)
        let after600ms = harness.status()
        #expect(after600ms.masterPeakL > 0.007 && after600ms.masterPeakL < 0.013)
        #expect(padPeak(after600ms, 0) > 0.007 && padPeak(after600ms, 0) < 0.013)

        let loadHarness = KernelHarness()
        let buffer = TestAudio.sine(frequency: 440, frameCount: 48_000, amplitude: 0.05)
        for pad in 0..<64 {
            loadHarness.setPadBuffer(pad, buffer, token: UInt64(pad + 1))
            loadHarness.setParams(pad, makePad(pan: (pad % 2 == 0 ? -0.5 : 0.5),
                                               cutoffHz: 2000, resonance: 0.4, drive: 0.5,
                                               delaySend: 0.3, reverbSend: 0.4,
                                               playMode: SD_PLAY_LOOP,
                                               filterType: SD_FILTER_LOW_PASS, mono: false))
            loadHarness.trigger(pad, velocity: 0.8)
        }
        _ = loadHarness.render(frames: 20 * 128)
        let busyLoad = loadHarness.status().renderLoad
        #expect(busyLoad.isFinite && busyLoad >= 0)
        loadHarness.allNotesOff()
        _ = loadHarness.render(frames: 4 * 128)
        let afterIdle = loadHarness.status().renderLoad
        #expect(afterIdle.isFinite && afterIdle >= 0)
        if busyLoad > 0.005 {
            #expect(afterIdle > busyLoad * 0.5)
        }
    }

    @Test func tempoSyncedDelayAndReverbTail() {
        let delay = KernelHarness()
        delay.setPadBuffer(0, TestAudio.impulse(frameCount: 480), token: 1)
        delay.setParams(0, makePad(pan: -1, delaySend: 1, reverbSend: 0))
        delay.setTempo(120)
        delay.setMaster(makeMaster(gain: 1, delayBeats: 0.5, delayFeedback: 0,
                                   delayTone: 1, reverbSize: 0, compressor: 0,
                                   limiter: false))
        _ = delay.render(frames: 2000)
        delay.trigger(0, velocity: 1)
        let echo = delay.render(frames: 14_000)
        let echoPeak = peak(echo.left, from: 11_990, to: 12_010)
        let beforeEcho = peak(echo.left, from: 100, to: 11_000)
        #expect(echoPeak > 0.5)
        #expect(beforeEcho < 1e-4)

        let feedback = KernelHarness()
        feedback.setPadBuffer(0, TestAudio.impulse(frameCount: 480), token: 1)
        feedback.setParams(0, makePad(pan: -1, delaySend: 1))
        feedback.setTempo(240)
        feedback.setMaster(makeMaster(gain: 1, delayBeats: 0.5, delayFeedback: 0.5,
                                      delayTone: 1, reverbSize: 0, compressor: 0,
                                      limiter: false))
        _ = feedback.render(frames: 2000)
        feedback.trigger(0, velocity: 1)
        let repeats = feedback.render(frames: 15_000)
        let firstEcho = peak(repeats.left, from: 5990, to: 6010)
        let secondEcho = peak(repeats.left, from: 11_990, to: 12_010)
        #expect(firstEcho > 0.5)
        #expect(secondEcho > 0.1 && secondEcho < firstEcho)

        let reverb = KernelHarness()
        reverb.setPadBuffer(0, TestAudio.impulse(frameCount: 480), token: 1)
        reverb.setParams(0, makePad(pan: 0, delaySend: 0, reverbSend: 1))
        reverb.setMaster(makeMaster(gain: 1, delayFeedback: 0, reverbSize: 0.6,
                                    reverbDamping: 0.2, compressor: 0, limiter: false))
        reverb.trigger(0, velocity: 1)
        let tail = reverb.render(frames: 12_000)
        let early = rms(tail.left, from: 2000, to: 5000)
        let late = rms(tail.left, from: 9000, to: 12_000)
        #expect(early > 0.001)
        #expect(late < early)
        let dense = (2000..<8000).filter { abs(tail.left[$0]) > 1e-5 }.count
        #expect(dense > 4000)
        var leftRightDot = 0.0
        var leftEnergy = 0.0
        var rightEnergy = 0.0
        for index in 2500..<7500 {
            let l = Double(tail.left[index])
            let r = Double(tail.right[index])
            leftRightDot += l * r
            leftEnergy += l * l
            rightEnergy += r * r
        }
        let correlation = leftRightDot / sqrt(max(leftEnergy * rightEnergy, 1e-30))
        #expect(abs(correlation) < 0.98)
    }

    @Test func compressorAndDjFilterShapeMaster() {
        func steady(_ input: Float, compressor: Float) -> (level: Float, status: SDStatus) {
            let harness = KernelHarness()
            harness.setPadBuffer(0, TestAudio.constant(input, frameCount: 8000), token: 1)
            harness.setParams(0, makePad(pan: -1))
            harness.setMaster(makeMaster(gain: 1, delayFeedback: 0, reverbSize: 0,
                                         compressor: compressor, limiter: false))
            harness.trigger(0, velocity: 1)
            let out = harness.render(frames: 6000)
            return (peak(out.left, from: 3000), harness.status())
        }
        let cleanLow = steady(0.1, compressor: 0).level
        let compLow = steady(0.1, compressor: 1)
        let cleanHigh = steady(0.5, compressor: 0).level
        let compHigh = steady(0.5, compressor: 1)
        #expect(abs(cleanLow - 0.1) < 0.005)
        #expect(abs(cleanHigh - 0.5) < 0.005)
        #expect(compLow.level > cleanLow * 1.5)
        #expect(compHigh.level < cleanHigh)
        #expect(compHigh.level / compLow.level < 3.0)
        #expect(compHigh.status.gainReductionDb > 1)

        func djRMS(_ amount: Float) -> Double {
            let harness = KernelHarness()
            harness.setPadBuffer(0, TestAudio.sine(frequency: 1000, frameCount: 16_000,
                                                   amplitude: 0.4), token: 1)
            harness.setParams(0, makePad(pan: -1))
            harness.setMaster(makeMaster(gain: 1, delayFeedback: 0, reverbSize: 0,
                                         compressor: 0, djFilter: amount, limiter: false))
            harness.trigger(0, velocity: 1)
            let out = harness.render(frames: 12_000)
            return rms(out.left, from: 6000, to: 12_000)
        }
        let bypass = djRMS(0)
        let lowMid = djRMS(-0.5)
        let lowClosed = djRMS(-1)
        let highMid = djRMS(0.5)
        let highClosed = djRMS(1)
        #expect(bypass > 0.2)
        #expect(lowMid < bypass * 0.8)
        #expect(highMid > 0.15)
        #expect(lowClosed < 0.02)
        #expect(highClosed < 0.02)
    }

    @Test func concurrentRenderControlMidiAndStatusStress() {
        let harness = KernelHarness()
        let engine = harness.engine
        let buffers = (0..<8).map { index in
            TestAudio.sine(frequency: 110 + Double(index) * 55, frameCount: 48_000,
                           amplitude: 0.08)
        }
        for pad in 0..<8 {
            harness.setPadBuffer(pad, buffers[pad], token: UInt64(pad + 1))
            harness.setParams(pad, makePad(pan: Float(pad % 4 - 2) / 3, cutoffHz: 3000,
                                           resonance: 0.3, drive: 0.3, delaySend: 0.2,
                                           reverbSend: 0.3, filterType: SD_FILTER_LOW_PASS,
                                           mono: false))
        }
        harness.setDeckBuffer(buffers[0], token: 100)
        harness.setMaster(makeMaster(gain: 0.8, delayFeedback: 0.4, reverbSize: 0.5,
                                     compressor: 0.2, limiter: true))
        _ = harness.render(frames: 128)
        harness.setTempo(140)
        harness.setSwing(0.55)
        let pattern0 = (0..<8).map { makeEvent(pad: $0, tick: UInt32($0 * 240),
                                               durationTicks: 240) }
        let pattern1 = (0..<8).map { makeEvent(pad: 7 - $0, tick: UInt32($0 * 240 + 120),
                                               durationTicks: 240) }
        let sections = [makeSection(slot: 0, repeats: 2, mutedPads: 1 << 1),
                        makeSection(slot: 1, repeats: 1)]
        pattern0.withUnsafeBufferPointer {
            sd_set_pattern(engine, 0, $0.baseAddress, UInt32($0.count), 3840)
        }
        harness.setSections(sections)
        _ = harness.render(frames: 128)

        let failed = OSAllocatedUnfairLock(initialState: false)
        DispatchQueue.concurrentPerform(iterations: 5) { worker in
            switch worker {
            case 0:
                let left = UnsafeMutablePointer<Float>.allocate(capacity: 64)
                let right = UnsafeMutablePointer<Float>.allocate(capacity: 64)
                left.initialize(repeating: 0, count: 64)
                right.initialize(repeating: 0, count: 64)
                for _ in 0..<300 {
                    sd_render(engine, left, right, 64)
                }
                left.deallocate()
                right.deallocate()

            case 1:
                for index in 0..<120 {
                    var params = makePad(pan: Float(index % 5 - 2) / 2,
                                         cutoffHz: 500 + Float((index * 97) % 6000),
                                         resonance: 0.4, drive: 0.4,
                                         delaySend: 0.2, reverbSend: 0.3,
                                         filterType: SD_FILTER_LOW_PASS, mono: false)
                    sd_set_pad_params(engine, UInt32(index % 8), &params)
                    var master = makeMaster(gain: 0.7 + Float(index % 3) * 0.1,
                                            delayFeedback: 0.35, reverbSize: 0.4,
                                            compressor: 0.2, limiter: index % 2 == 0)
                    sd_set_master(engine, &master)
                    pattern1.withUnsafeBufferPointer {
                        sd_set_pattern(engine, 1, $0.baseAddress, UInt32($0.count), 3840)
                    }
                    sections.withUnsafeBufferPointer {
                        sd_set_sections(engine, $0.baseAddress, UInt32($0.count))
                    }
                    sd_set_mode(engine, Int32(index % 2 == 0 ? SD_MODE_PATTERN : SD_MODE_SONG))
                    sd_select_pattern(engine, UInt32(index % 2), index % 3 == 0)
                    sd_set_tempo(engine, 110 + Double(index % 40))
                    sd_set_swing(engine, 0.5 + Float(index % 5) * 0.05)
                    if index % 4 == 0 { sd_play(engine, 0) }
                    else if index % 4 == 2 { sd_stop(engine) }
                    if index % 7 == 0 { sd_locate(engine, Double((index * 37) % 3840)) }
                    if index % 5 == 0 {
                        if index % 10 == 0 {
                            let buffer = buffers[0]
                            sd_set_pad_buffer(engine, 0, buffer.left, buffer.right,
                                              UInt32(buffer.frameCount), buffer.sampleRate, 1)
                        } else {
                            sd_set_pad_buffer(engine, 0, nil, nil, 0, 0, 0)
                        }
                    }
                    var hits = [SDHit](repeating: SDHit(), count: 64)
                    _ = hits.withUnsafeMutableBufferPointer {
                        sd_poll_hits(engine, $0.baseAddress, UInt32($0.count))
                    }
                }

            case 2:
                for index in 0..<200 {
                    let pad = UInt32(index % 8)
                    let semitones = Float((index % 12) - 6)
                    sd_trigger(engine, UInt32(SD_LANE_MIDI), pad,
                               0.5 + Float(index % 3) * 0.1, semitones)
                    if index % 2 == 0 {
                        sd_release_pad(engine, UInt32(SD_LANE_MIDI), pad, semitones)
                    }
                }

            default:
                for _ in 0..<1500 {
                    var status = SDStatus()
                    sd_get_status(engine, &status)
                    let valid = status.activeVoices <= 64
                        && status.countInBeatsLeft >= 0 && status.countInBeatsLeft <= 16
                        && status.patternSlot >= -1
                        && status.patternSlot < Int32(SD_PATTERN_SLOTS)
                        && status.queuedPatternSlot >= -1
                        && status.queuedPatternSlot < Int32(SD_PATTERN_SLOTS)
                        && status.sectionIndex >= -1 && status.sectionIndex < Int32(sections.count)
                        && status.sectionRepeat >= 0
                        && status.tick.isFinite && status.absoluteTick.isFinite
                        && status.deckFrame.isFinite
                        && status.masterPeakL.isFinite && status.masterPeakL >= 0
                        && status.masterPeakR.isFinite && status.masterPeakR >= 0
                        && status.gainReductionDb.isFinite && status.gainReductionDb >= 0
                        && status.renderLoad.isFinite && status.renderLoad >= 0
                    if !valid {
                        failed.withLock { $0 = true }
                    }
                }
            }
        }
        #expect(!failed.withLock { $0 })

        for pad in 0..<8 {
            sd_set_pad_buffer(engine, UInt32(pad), nil, nil, 0, 0, 0)
        }
        sd_deck_stop(engine)
        sd_deck_set_buffer(engine, nil, nil, 0, 0, 0)
        sd_stop(engine)
        sd_all_notes_off(engine)
        _ = harness.render(frames: 4096)
        _ = harness.hits()
        let returned = Set(harness.tokens())
        for token in UInt64(1)...UInt64(8) {
            #expect(returned.contains(token))
        }
        #expect(returned.contains(100))
    }

    @Test func idleFastPathAndFxSleepReturnToSilence() {
        let harness = KernelHarness()
        #expect(sd_is_idle(harness.engine))

        var l = [Float](repeating: 1, count: 128)
        var r = [Float](repeating: 1, count: 128)
        let silentInitial = l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                sd_render_block(harness.engine, lp.baseAddress, rp.baseAddress, 128)
            }
        }
        #expect(!silentInitial)
        #expect(l.allSatisfy { $0 == 0 } && r.allSatisfy { $0 == 0 })
        #expect(sd_is_idle(harness.engine))

        // Trigger a short impulse with reverb + delay sends, verify active -> decays back to idle.
        harness.setPadBuffer(0, TestAudio.impulse(frameCount: 256, amplitude: 0.5), token: 77)
        harness.setParams(0, makePad(delaySend: 0.25, reverbSend: 0.25))
        harness.setMaster(makeMaster(gain: 1, delayBeats: 0.25, delayFeedback: 0.15,
                                     reverbSize: 0.2, reverbDamping: 0.8, limiter: true))
        harness.trigger(0, velocity: 1)

        // Limiter has a 5 ms (240-sample) lookahead, so audio emerges within the first 3 blocks.
        var sawActiveOutput = false
        for blockIdx in 0..<3 {
            let blockActive = l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    sd_render_block(harness.engine, lp.baseAddress, rp.baseAddress, 128)
                }
            }
            if blockActive { sawActiveOutput = true }
            if blockIdx == 0 {
                #expect(!sd_is_idle(harness.engine))
            }
        }
        #expect(sawActiveOutput)

        // Render enough silence for delay + reverb + limiter tails to decay and clear.
        for _ in 0..<2500 {
            _ = l.withUnsafeMutableBufferPointer { lp in
                r.withUnsafeMutableBufferPointer { rp in
                    sd_render_block(harness.engine, lp.baseAddress, rp.baseAddress, 128)
                }
            }
        }
        #expect(sd_is_idle(harness.engine))
        let backToSilent = l.withUnsafeMutableBufferPointer { lp in
            r.withUnsafeMutableBufferPointer { rp in
                sd_render_block(harness.engine, lp.baseAddress, rp.baseAddress, 128)
            }
        }
        #expect(!backToSilent)

        // Verify sd_process_commands releases buffer tokens while audio stream is suspended.
        harness.setPadBuffer(0, nil)
        sd_process_commands(harness.engine)
        #expect(harness.tokens().contains(77))
    }
}
