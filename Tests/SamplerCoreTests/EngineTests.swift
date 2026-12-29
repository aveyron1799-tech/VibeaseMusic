import Dispatch
import Foundation
@testable import SamplerCore
import SamplerDSP
import Testing

private func makeSampleBuffer(frameCount: Int = 4800, sampleRate: Double = 48_000,
                              stereo: Bool = false, impulse: Bool = false) -> SampleBuffer {
    SampleBuffer(frameCount: frameCount, sampleRate: sampleRate,
                 channelCount: stereo ? 2 : 1) { left, right in
        if impulse, frameCount > 0 {
            left[0] = 1
            if stereo { right[0] = 1 }
        } else if frameCount > 0 {
            for index in 0..<frameCount {
                let phase = 2.0 * Double.pi * 440.0 * Double(index) / sampleRate
                let value = Float(0.05 * sin(phase))
                left[index] = value
                if stereo { right[index] = value }
            }
        }
    }
}

private func makePadParams(pan: Float = 0, gain: Float = 1, playMode: Int32 = Int32(SD_PLAY_ONE_SHOT),
                           mono: Bool = true) -> SDPadParams {
    var p = SDPadParams()
    p.startFrame = 0
    p.endFrame = 0
    p.gain = gain
    p.pan = pan
    p.semitones = 0
    p.attackMs = 0
    p.releaseMs = 12
    p.cutoffHz = 20_000
    p.resonance = 0
    p.drive = 0
    p.crush = 0
    p.delaySend = 0
    p.reverbSend = 0
    p.velocitySensitivity = 0
    p.playMode = playMode
    p.filterType = Int32(SD_FILTER_OFF)
    p.chokeGroup = 0
    p.reverse = false
    p.mono = mono
    p.mute = false
    p.solo = false
    return p
}

private func makeMasterParams(gain: Float = 1, limiter: Bool = false) -> SDMasterParams {
    var p = SDMasterParams()
    p.gain = gain
    p.delayBeats = 0.75
    p.delayFeedback = 0.35
    p.delayTone = 0.5
    p.reverbSize = 0.45
    p.reverbDamping = 0.5
    p.compressor = 0
    p.djFilter = 0
    p.limiter = limiter
    return p
}

@discardableResult
private func renderEngine(_ engine: SamplerEngine, frames: Int,
                          block: Int = 128) -> (left: [Float], right: [Float]) {
    guard frames > 0 else { return ([], []) }
    let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
    left.initialize(repeating: 0, count: frames)
    right.initialize(repeating: 0, count: frames)
    var done = 0
    while done < frames {
        let chunk = min(block, frames - done)
        sd_render(engine.kernel, left + done, right + done, UInt32(chunk))
        done += chunk
    }
    let result = (Array(UnsafeBufferPointer(start: left, count: frames)),
                  Array(UnsafeBufferPointer(start: right, count: frames)))
    left.deallocate()
    right.deallocate()
    return result
}

@Suite("Engine")
struct EngineTests {
    @Test func kernelMappingCoversEveryModelField() {
        var pad = PadSettings(colorIndex: 3)
        pad.startFrame = 120
        pad.endFrame = 900
        pad.gainDb = -6
        pad.pan = 0.25
        pad.semitones = 4
        pad.cents = 50
        pad.attackMs = 3
        pad.releaseMs = 40
        pad.filter = .bandPass
        pad.cutoffHz = 1500
        pad.resonance = 0.4
        pad.drive = 0.2
        pad.crush = 0.1
        pad.delaySend = 0.3
        pad.reverbSend = 0.4
        pad.velocitySensitivity = 0.7
        pad.playMode = .loop
        pad.reverse = true
        pad.mono = false
        pad.chokeGroup = 2
        pad.mute = true
        pad.solo = true

        let mapped = KernelMapping.params(pad)
        #expect(mapped.startFrame == 120)
        #expect(mapped.endFrame == 900)
        #expect(abs(mapped.gain - Float(pow(10.0, -6.0 / 20.0))) < 1e-5)
        #expect(mapped.pan == 0.25)
        #expect(mapped.semitones == 4.5)
        #expect(mapped.attackMs == 3)
        #expect(mapped.releaseMs == 40)
        #expect(mapped.cutoffHz == 1500)
        #expect(mapped.resonance == 0.4)
        #expect(mapped.drive == 0.2)
        #expect(mapped.crush == 0.1)
        #expect(mapped.delaySend == 0.3)
        #expect(mapped.reverbSend == 0.4)
        #expect(mapped.velocitySensitivity == 0.7)
        #expect(mapped.playMode == PlayMode.loop.rawValue)
        #expect(mapped.filterType == FilterType.bandPass.rawValue)
        #expect(mapped.chokeGroup == 2)
        #expect(mapped.reverse)
        #expect(!mapped.mono)
        #expect(mapped.mute)
        #expect(mapped.solo)

        let regional = KernelMapping.params(pad, region: 50..<150, includesTune: false)
        #expect(regional.startFrame == 50)
        #expect(regional.endFrame == 150)
        #expect(regional.semitones == 0)

        var master = MasterSettings()
        master.gainDb = -12
        master.delayBeats = 1.25
        master.delayFeedback = 0.6
        master.delayTone = 0.2
        master.reverbSize = 0.7
        master.reverbDamping = 0.3
        master.compressor = 0.8
        master.djFilter = -0.4
        master.limiter = true
        let mappedMaster = KernelMapping.master(master)
        #expect(abs(mappedMaster.gain - Float(pow(10.0, -12.0 / 20.0))) < 1e-5)
        #expect(mappedMaster.delayBeats == 1.25)
        #expect(mappedMaster.delayFeedback == 0.6)
        #expect(mappedMaster.delayTone == 0.2)
        #expect(mappedMaster.reverbSize == 0.7)
        #expect(mappedMaster.reverbDamping == 0.3)
        #expect(mappedMaster.compressor == 0.8)
        #expect(mappedMaster.djFilter == -0.4)
        #expect(mappedMaster.limiter)

        let armed = NoteEvent(pad: 2, tick: 240, duration: 480, velocity: 0.6,
                              semitones: 3, probability: 0.5, ratchet: 12)
        let clamped = NoteEvent(pad: 3, tick: 480, duration: 120, ratchet: 0)
        var pattern = Pattern(name: "A", bars: 4)
        pattern.events = [
            NoteEvent(pad: 64, tick: 0),
            NoteEvent(pad: 0, tick: -1),
            NoteEvent(pad: 0, tick: pattern.lengthTicks),
            NoteEvent(pad: 7, tick: 480),
            armed,
            clamped,
        ]
        let events = KernelMapping.events(pattern, armTicks: [armed.id: 1920])
        #expect(events.map(\.pad) == [2, 3, 7])
        #expect(events.map(\.tick) == [240, 480, 480])
        #expect(events[0].armTick == 1920)
        #expect(events[0].durationTicks == 480)
        #expect(events[0].velocity == 0.6)
        #expect(events[0].semitones == 3)
        #expect(events[0].probability == 0.5)
        #expect(events[0].ratchet == 8)
        #expect(events[1].ratchet == 1)

        let pattern0 = Pattern(name: "P0")
        let pattern1 = Pattern(name: "P1")
        var project = SamplerProject(name: "Song")
        project.patterns = [pattern0, pattern1]
        project.arrangement = [
            SongSection(patternID: pattern1.id, repeats: 0, mutedPads: [0, 63, 64, -1]),
            SongSection(patternID: UUID(), repeats: 2),
        ]
        let sections = KernelMapping.sections(project)
        #expect(sections.count == 1)
        #expect(sections[0].patternSlot == 1)
        #expect(sections[0].repeats == 1)
        #expect(sections[0].mutedPads == ((UInt64(1) << 63) | 1))
    }

    @Test func bufferOwnershipReturnsTokensAfterReplaceDetachAndStop() {
        let engine = SamplerEngine()

        var buffer: SampleBuffer? = makeSampleBuffer()
        weak let weakBuffer = buffer
        engine.setBuffer(buffer, pad: 0)
        engine.setBuffer(buffer, pad: 1)
        engine.setDeckBuffer(buffer)
        buffer = nil
        renderEngine(engine, frames: 128)
        engine.trigger(pad: 0, velocity: 1, source: .ui)
        engine.playDeck(0..<1000, loop: true)
        renderEngine(engine, frames: 128)
        #expect(weakBuffer != nil)

        engine.setBuffer(nil, pad: 0)
        engine.setDeckBuffer(nil)
        renderEngine(engine, frames: 512)
        _ = engine.drainHits()
        #expect(weakBuffer != nil)

        engine.setBuffer(nil, pad: 1)
        renderEngine(engine, frames: 128)
        _ = engine.drainHits()
        #expect(weakBuffer == nil)

        var first: SampleBuffer? = makeSampleBuffer()
        weak let weakFirst = first
        engine.setBuffer(first, pad: 2)
        first = nil
        renderEngine(engine, frames: 128)
        engine.trigger(pad: 2, velocity: 1, source: .ui)
        renderEngine(engine, frames: 128)

        var second: SampleBuffer? = makeSampleBuffer()
        weak let weakSecond = second
        engine.setBuffer(second, pad: 2)
        second = nil
        renderEngine(engine, frames: 128)
        _ = engine.drainHits()
        #expect(weakFirst != nil)
        renderEngine(engine, frames: 512)
        _ = engine.drainHits()
        #expect(weakFirst == nil)
        #expect(weakSecond != nil)
        engine.setBuffer(nil, pad: 2)
        renderEngine(engine, frames: 128)
        _ = engine.drainHits()
        #expect(weakSecond == nil)

        var stopped: SampleBuffer? = makeSampleBuffer()
        weak let weakStopped = stopped
        engine.setBuffer(stopped, pad: 3)
        engine.setDeckBuffer(stopped)
        stopped = nil
        engine.trigger(pad: 3, velocity: 1, source: .ui)
        engine.playDeck(0..<1000, loop: true)
        engine.stop()
        #expect(weakStopped == nil)
    }

    @Test func deckMethodsDriveKernelOffline() {
        let engine = SamplerEngine()
        let buffer = makeSampleBuffer(frameCount: 48_000)
        engine.setDeckBuffer(buffer)
        renderEngine(engine, frames: 128)
        engine.playDeck(100..<5000, loop: true)
        renderEngine(engine, frames: 200)
        let playing = engine.status()
        #expect(playing.deckFrame >= 100 && playing.deckFrame < 5000)
        engine.setDeckRange(1000..<3000, loop: true)
        renderEngine(engine, frames: 100)
        let ranged = engine.status()
        #expect(ranged.deckFrame >= 1000 && ranged.deckFrame < 3000)
        engine.stopDeck()
        renderEngine(engine, frames: 512)
        #expect(engine.status().deckFrame < 0)
        engine.setDeckBuffer(nil)
        renderEngine(engine, frames: 128)
        _ = engine.drainHits()
    }

    @Test func hitsMapInOrderWithSourceAndTransportFields() {
        let engine = SamplerEngine()
        engine.setBuffer(makeSampleBuffer(), pad: 0)
        engine.setBuffer(makeSampleBuffer(), pad: 1)
        engine.setParams(makePadParams(pan: -1), pad: 0)
        engine.setParams(makePadParams(pan: 1), pad: 1)
        renderEngine(engine, frames: 128)

        engine.trigger(pad: 0, velocity: 0.6, semitones: 2, source: .ui)
        engine.trigger(pad: 1, velocity: 0.7, semitones: -3, source: .midi)
        let audio = renderEngine(engine, frames: 128)
        #expect((audio.left + audio.right).contains { abs($0) > 0.001 })
        let hits = engine.drainHits()
        #expect(hits.count == 2)
        #expect(hits[0].pad == 0)
        #expect(hits[0].source == .ui)
        #expect(abs(hits[0].velocity - 0.6) < 1e-6)
        #expect(abs(hits[0].semitones - 2) < 1e-6)
        #expect(!hits[0].isRelease)
        #expect(hits[0].patternSlot == nil)
        #expect(hits[0].deckFrame == nil)
        #expect(!hits[0].transportPlaying)
        #expect(hits[1].pad == 1)
        #expect(hits[1].source == .midi)
        #expect(abs(hits[1].velocity - 0.7) < 1e-6)
        #expect(abs(hits[1].semitones + 3) < 1e-6)

        engine.release(pad: 0, semitones: 2, source: .ui)
        renderEngine(engine, frames: 64)
        let release = engine.drainHits()
        #expect(release.count == 1)
        #expect(release[0].isRelease)
        #expect(release[0].pad == 0)
        #expect(release[0].source == .ui)
        #expect(engine.status().activeVoices == 2)
    }

    @Test func setPatternUsesKernelMappingArmTicksAndRatchet() {
        let engine = SamplerEngine()
        engine.setBuffer(makeSampleBuffer(), pad: 0)
        engine.setParams(makePadParams(pan: -1), pad: 0)
        renderEngine(engine, frames: 128)
        engine.setTempo(480)
        let armed = NoteEvent(pad: 0, tick: 0, duration: 240, velocity: 0.5,
                              semitones: 1, probability: 1, ratchet: 2)
        let pattern = Pattern(name: "A", bars: 1, events: [armed])
        engine.play()
        engine.setPattern(pattern, slot: 0, armTicks: [armed.id: 1000])

        renderEngine(engine, frames: 7000)
        #expect(engine.drainHits().isEmpty)

        renderEngine(engine, frames: 20_000)
        let hits = engine.drainHits()
        #expect(hits.count == 2)
        #expect(hits.allSatisfy { $0.source == .sequencer && !$0.isRelease })
        #expect(hits.allSatisfy { $0.patternSlot == 0 && $0.transportPlaying })
        #expect(abs(hits[0].absoluteTick - 3840) < 1e-6)
        #expect(abs(hits[1].absoluteTick - 3960) < 1e-6)
        #expect(abs(hits[0].velocity - 0.5) < 1e-6)
        #expect(abs(hits[0].semitones - 1) < 1e-6)
    }

    @Test func renderKernelBlocksSplitsBuffersAboveMaxFrames() {
        let engine = SamplerEngine()
        engine.setBuffer(makeSampleBuffer(frameCount: 480, impulse: true), pad: 0)
        engine.setParams(makePadParams(pan: -1), pad: 0)
        engine.setTempo(120)
        var event = SDEvent()
        event.tick = 240
        event.durationTicks = 240
        event.velocity = 1
        event.probability = 1
        event.pad = 0
        event.ratchet = 1
        let events = [event]
        events.withUnsafeBufferPointer {
            sd_set_pattern(engine.kernel, 0, $0.baseAddress, 1, 3840)
        }
        engine.play()

        var left = [Float](repeating: 0, count: 7000)
        var right = [Float](repeating: 0, count: 7000)
        left.withUnsafeMutableBufferPointer { leftPointer in
            right.withUnsafeMutableBufferPointer { rightPointer in
                renderKernelBlocks(engine.kernel, left: leftPointer.baseAddress!,
                                   right: rightPointer.baseAddress!, frames: 7000)
            }
        }
        #expect(left.firstIndex { abs($0) > 1e-6 } == 6000)
        #expect(left[6000] == 1)
        let hits = engine.drainHits()
        #expect(hits.count == 1)
        #expect(abs(hits[0].tick - 240) < 1e-6)
        #expect(abs(hits[0].absoluteTick - 240) < 1e-6)
    }

    @Test func engineDefaultsAndErrorsAreReadableWithoutStartingOutput() {
        let engine = SamplerEngine()
        #expect(!engine.isRunning)
        #expect(engine.sampleRate == 48_000)
        #expect(engine.outputLatency == 0)
        #expect(SamplerEngine.bufferSizes == [64, 128, 256, 512])
        engine.preferredBufferSize = 256
        #expect(engine.preferredBufferSize == 256)
        #expect(!engine.isRunning)
        #expect(engine.outputLatency == 0)

        let error = EngineError.outputUnavailable("没有输出设备")
        let description = error.errorDescription ?? ""
        #expect(description.contains("无法打开音频输出"))
        #expect(description.contains("没有输出设备"))
    }
}

@Suite("AudioPerformance")
struct AudioPerformanceTests {
    @Test func sixtyFourVoicesStayWithinBudget() {
        guard let engine = sd_create(48_000, 4096) else {
            Issue.record("sd_create failed")
            return
        }
        defer { sd_destroy(engine) }

        let frames = 48_000
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        buffer.initialize(repeating: 0, count: frames * 2)
        for index in 0..<frames {
            let phase = 2.0 * Double.pi * 220.0 * Double(index) / 48_000.0
            let value = Float(0.05 * sin(phase))
            buffer[index] = value
            buffer[frames + index] = value
        }
        defer { buffer.deallocate() }

        for pad in 0..<64 {
            var params = makePadParams(pan: pad % 2 == 0 ? -0.5 : 0.5,
                                       playMode: Int32(SD_PLAY_LOOP),
                                       mono: false)
            params.cutoffHz = 2000
            params.resonance = 0.4
            params.drive = 0.5
            params.delaySend = 0.3
            params.reverbSend = 0.4
            params.filterType = Int32(SD_FILTER_LOW_PASS)
            sd_set_pad_buffer(engine, UInt32(pad), buffer, buffer + frames, UInt32(frames),
                              48_000, UInt64(pad + 1))
            sd_set_pad_params(engine, UInt32(pad), &params)
        }
        var master = makeMasterParams(gain: 0.7, limiter: false)
        master.delayBeats = 0.75
        master.delayFeedback = 0.35
        master.reverbSize = 0.45
        sd_set_master(engine, &master)
        for pad in 0..<64 {
            sd_trigger(engine, UInt32(SD_LANE_UI), UInt32(pad), 0.8, 0)
        }

        let block = 128
        let left = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: block)
        left.initialize(repeating: 0, count: block)
        right.initialize(repeating: 0, count: block)
        defer {
            left.deallocate()
            right.deallocate()
        }

        for _ in 0..<200 {
            sd_render(engine, left, right, UInt32(block))
        }
        var status = SDStatus()
        sd_get_status(engine, &status)
        #expect(status.activeVoices == 64)

        let measuredBlocks = 600
        let audioNanoseconds = Double(block) / 48_000.0 * 1_000_000_000.0
        var loads: [Double] = []
        loads.reserveCapacity(measuredBlocks)
        for _ in 0..<measuredBlocks {
            let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            sd_render(engine, left, right, UInt32(block))
            let elapsed = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start)
            loads.append(elapsed / audioNanoseconds)
        }
        let average = loads.reduce(0, +) / Double(measuredBlocks)
        let peak = loads.max() ?? 0
        let sorted = loads.sorted()
        let p95 = sorted[Int(Double(measuredBlocks) * 0.95)]
        sd_get_status(engine, &status)
        print(String(format: "PERF_64VOICES_128FRAMES avg=%.4f peak=%.4f p95=%.4f statusLoad=%.4f active=%u",
                     average, peak, p95, status.renderLoad, status.activeVoices))
        #expect(status.activeVoices == 64)
        #expect(average < 0.25)
        #expect(peak < 0.50)
    }
}
