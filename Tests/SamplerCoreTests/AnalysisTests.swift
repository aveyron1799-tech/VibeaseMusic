import Foundation
import Accelerate
import Testing
@testable import SamplerCore

private func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
}

private func referencePyramid(_ buffer: SampleBuffer) -> [[WaveBin]] {
    let baseFrames = WaveformPyramid.baseFrames
    let reduction = WaveformPyramid.reduction
    let count = (buffer.frameCount + baseFrames - 1) / baseFrames
    let lowCoefficient = Float(1 - exp(-2 * Double.pi * 200 / buffer.sampleRate))
    let highCoefficient = Float(1 - exp(-2 * Double.pi * 2500 / buffer.sampleRate))
    var lowState: Float = 0
    var midState: Float = 0
    var base = [WaveBin](repeating: WaveBin(), count: count)
    for index in 0..<count {
        let start = index * baseFrames
        let end = min(start + baseFrames, buffer.frameCount)
        var bin = WaveBin(min: .greatestFiniteMagnitude, max: -.greatestFiniteMagnitude)
        for frame in start..<end {
            let left = buffer.left[frame]
            let right = buffer.right[frame]
            bin.min = min(bin.min, min(left, right))
            bin.max = max(bin.max, max(left, right))
            let mono = (left + right) * 0.5
            lowState += lowCoefficient * (mono - lowState)
            midState += highCoefficient * (mono - midState)
            let mid = midState - lowState
            let high = mono - midState
            bin.rms += mono * mono
            bin.low += lowState * lowState
            bin.mid += mid * mid
            bin.high += high * high
        }
        let scale = 1 / Float(end - start)
        bin.rms *= scale
        bin.low *= scale
        bin.mid *= scale
        bin.high *= scale
        base[index] = bin
    }
    var levels = [base]
    while let last = levels.last, last.count > 256 {
        let next = stride(from: 0, to: last.count, by: reduction).map { start -> WaveBin in
            let slice = last[start..<min(start + reduction, last.count)]
            var result = slice.first!
            for bin in slice.dropFirst() {
                result.min = min(result.min, bin.min)
                result.max = max(result.max, bin.max)
                result.rms += bin.rms
                result.low += bin.low
                result.mid += bin.mid
                result.high += bin.high
            }
            let scale = 1 / Float(slice.count)
            result.rms *= scale
            result.low *= scale
            result.mid *= scale
            result.high *= scale
            return result
        }
        levels.append(next)
    }
    return levels
}

private func syntheticSignal(frames: Int, sampleRate: Double = 44_100) -> SampleBuffer {
    SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 2) { left, right in
        for frame in 0..<frames {
            let time = Double(frame) / sampleRate
            let leftValue = 0.55 * sin(2 * .pi * 110 * time) + 0.2 * sin(2 * .pi * 3_400 * time) + 0.08 * sin(2 * .pi * 9_000 * time)
            let rightValue = 0.5 * sin(2 * .pi * 110 * time + 0.3) + 0.25 * sin(2 * .pi * 5_100 * time)
            left[frame] = Float(leftValue)
            right[frame] = Float(rightValue)
        }
    }
}

@Test func waveformPyramidMatchesReference() async {
    let buffer = syntheticSignal(frames: 10_003)
    let actual = await WaveformPyramid.build(buffer)
    let expected = referencePyramid(buffer)
    #expect(actual.levels.count == expected.count)
    var maxError: Float = 0
    for level in 0..<expected.count {
        #expect(actual.levels[level].count == expected[level].count)
        for index in 0..<expected[level].count {
            let column = actual.levels[level][index]
            let reference = expected[level][index]
            maxError = max(maxError, abs(column.min - reference.min))
            maxError = max(maxError, abs(column.max - reference.max))
            maxError = max(maxError, abs(column.rms - reference.rms))
            maxError = max(maxError, abs(column.low - reference.low))
            maxError = max(maxError, abs(column.mid - reference.mid))
            maxError = max(maxError, abs(column.high - reference.high))
            #expect(abs(column.min - reference.min) < 1e-5)
            #expect(abs(column.max - reference.max) < 1e-5)
            #expect(abs(column.rms - reference.rms) < 1e-6)
            #expect(abs(column.low - reference.low) < 1e-6)
            #expect(abs(column.mid - reference.mid) < 1e-6)
            #expect(abs(column.high - reference.high) < 1e-6)
        }
    }
    print(String(format: "waveform_reference_max_error=%.3e", maxError))
}

@Test func waveformPyramidFiveMinutePerformance() async {
    let sampleRate = 44_100.0
    let frames = Int(300 * sampleRate)
    let buffer = syntheticSignal(frames: frames, sampleRate: sampleRate)
    let clock = ContinuousClock()
    let start = clock.now
    let pyramid = await WaveformPyramid.build(buffer)
    let elapsed = clock.now - start
    let overview = pyramid.overview(in: 0..<frames, count: 512)
    #expect(overview.count == 512)
    #expect(elapsed < .milliseconds(600), "5-minute pyramid took \(elapsed)")
    print(String(format: "waveform_5min_ms=%.1f", milliseconds(elapsed)))
}

private struct TestRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
    mutating func nextSigned() -> Float {
        Float(Int64(bitPattern: next())) / Float(Int64.max)
    }
}

@Test func onsetDetectionFindsAttacksWithinFiveMilliseconds() async {
    let sampleRate = 44_100.0
    let frames = Int(sampleRate * 5)
    let expectedFrames = [0, 11_025, 33_075, 66_150, 99_225, 165_375]
    let amplitudes: [Float] = [0.85, 1.0, 0.45, 0.75, 0.3, 0.6]
    var random = TestRandom(seed: 42)
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for (index, start) in expectedFrames.enumerated() {
            let length = Int(sampleRate * 0.12)
            for offset in 0..<length where start + offset < frames {
                let time = Double(offset) / sampleRate
                let noise = Double(random.nextSigned()) * 0.25
                let tone = sin(2 * .pi * 220 * time) * 0.75 + noise
                left[start + offset] = Float(tone * exp(-time * 28)) * amplitudes[index]
            }
        }
    }
    let onsets = await MusicAnalysis.onsets(buffer)
    #expect(!onsets.isEmpty)
    #expect(onsets.map(\.frame) == onsets.map(\.frame).sorted())
    #expect(onsets.allSatisfy { $0.strength >= 0 && $0.strength <= 1 })
    #expect(abs((onsets.map(\.strength).max() ?? 0) - 1) < 1e-5)
    var maxErrorFrames = 0
    for expected in expectedFrames {
        let nearest = onsets.min { abs($0.frame - expected) < abs($1.frame - expected) }
        #expect(nearest != nil)
        if let nearest {
            maxErrorFrames = max(maxErrorFrames, abs(nearest.frame - expected))
            #expect(abs(nearest.frame - expected) <= Int(sampleRate * 0.005),
                    "onset at \(nearest.frame), expected \(expected)")
        }
    }
    print(String(format: "onset_max_error_ms=%.3f", Double(maxErrorFrames) / sampleRate * 1_000))
}

@Test(arguments: [70.0, 92.5, 123.4, 140.0, 160.0])
private func tempoEstimatesTwoBarLoops(bpm: Double) async throws {
    let sampleRate = 44_100.0
    let beatFrames = 60 / bpm * sampleRate
    let frames = Int((beatFrames * 8).rounded())
    let buffer = rhythmicLoop(frames: frames, sampleRate: sampleRate, beatFrames: beatFrames)
    let onsets = await MusicAnalysis.onsets(buffer)
    let tempo = await MusicAnalysis.tempo(buffer, onsets: onsets)
    let estimate = try #require(tempo)
    #expect(abs(estimate.bpm - bpm) <= 0.1, "got \(estimate.bpm), expected \(bpm)")
    #expect(estimate.confidence > 0.3)
    let period = 60 / bpm * sampleRate
    let phase = estimate.firstBeatFrame.truncatingRemainder(dividingBy: period)
    let distance = min(phase, period - phase)
    #expect(distance < sampleRate * 0.03, "firstBeat phase \(distance) frames")
    print(String(format: "tempo_bpm=%.1f estimate=%.4f error_bpm=%.4f confidence=%.3f phase_error_ms=%.2f",
                 bpm, estimate.bpm, abs(estimate.bpm - bpm), estimate.confidence,
                 distance / sampleRate * 1_000))
}

@Test func tempoIsNilForSilenceAndNonRhythmicNoise() async {
    let sampleRate = 44_100.0
    let silence = SampleBuffer(frameCount: Int(sampleRate * 2), sampleRate: sampleRate, channelCount: 1) { _, _ in }
    #expect(await MusicAnalysis.onsets(silence).isEmpty)
    #expect(await MusicAnalysis.tempo(silence, onsets: []) == nil)
    #expect(await MusicAnalysis.key(silence) == nil)

    var random = TestRandom(seed: 7_713)
    let noise = SampleBuffer(frameCount: Int(sampleRate * 12), sampleRate: sampleRate, channelCount: 2) { left, right in
        for frame in 0..<Int(sampleRate * 12) {
            left[frame] = random.nextSigned() * 0.35
            right[frame] = random.nextSigned() * 0.35
        }
    }
    let onsets = await MusicAnalysis.onsets(noise)
    let tempo = await MusicAnalysis.tempo(noise, onsets: onsets)
    #expect(tempo == nil, "noise produced tempo \(String(describing: tempo))")
    #expect(await MusicAnalysis.key(noise) == nil)
}

private func rhythmicLoop(frames: Int, sampleRate: Double, beatFrames: Double) -> SampleBuffer {
    var random = TestRandom(seed: 99)
    return SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 2) { left, right in
        for beat in 0..<8 {
            let start = Int((Double(beat) * beatFrames).rounded())
            let isKick = beat % 2 == 0
            let length = Int(sampleRate * (isKick ? 0.35 : 0.22))
            for offset in 0..<length where start + offset < frames {
                let time = Double(offset) / sampleRate
                let value: Double
                if isKick {
                    let frequency = 48 + 110 * exp(-time * 32)
                    let phase = 2 * .pi * frequency * time
                    value = sin(phase) * exp(-time * 12) * 0.9 + Double(random.nextSigned()) * 0.08 * exp(-time * 80)
                } else {
                    let noise = Double(random.nextSigned())
                    value = (noise * 0.45 + sin(2 * .pi * 185 * time) * 0.35) * exp(-time * 22)
                }
                left[start + offset] += Float(value)
                right[start + offset] += Float(value * 0.92)
            }
            for half in 0..<2 {
                let hatStart = Int((Double(beat) * beatFrames + Double(half) * beatFrames * 0.5).rounded())
                let hatLength = Int(sampleRate * 0.05)
                for offset in 0..<hatLength where hatStart + offset < frames {
                    let time = Double(offset) / sampleRate
                    let noise = Double(random.nextSigned())
                    let value = noise * exp(-time * 90) * 0.16
                    left[hatStart + offset] += Float(value)
                    right[hatStart + offset] -= Float(value)
                }
            }
        }
    }
}

@Test func keyFindsTonalCentersAndRejectsPercussion() async {
    let sampleRate = 44_100.0
    let minor = tonalBuffer(sampleRate: sampleRate, pitches: [220, 261.63, 329.63, 440], seconds: 4, detuneCents: 0)
    let minorKey = await MusicAnalysis.key(minor)
    #expect(minorKey?.key == MusicalKey(tonic: 9, isMinor: true), "got \(String(describing: minorKey))")
    if let minorKey { #expect(minorKey.confidence > 0.03) }

    let majorDetuned = tonalBuffer(sampleRate: sampleRate, pitches: [261.63, 329.63, 392, 523.25], seconds: 4, detuneCents: 25)
    let majorKey = await MusicAnalysis.key(majorDetuned)
    #expect(majorKey?.key == MusicalKey(tonic: 0, isMinor: false), "got \(String(describing: majorKey))")

    var random = TestRandom(seed: 1234)
    let percussion = SampleBuffer(frameCount: Int(sampleRate * 4), sampleRate: sampleRate, channelCount: 1) { left, _ in
        for beat in 0..<8 {
            let start = Int(Double(beat) * sampleRate * 0.4)
            let length = Int(sampleRate * 0.25)
            for offset in 0..<length where start + offset < Int(sampleRate * 4) {
                let time = Double(offset) / sampleRate
                let kick = sin(2 * .pi * (50 + 120 * exp(-time * 40)) * time) * exp(-time * 18)
                let snare = Double(random.nextSigned()) * exp(-time * 35) * 0.6
                left[start + offset] += Float((kick + snare) * 0.7)
            }
        }
    }
    let percussionKey = await MusicAnalysis.key(percussion)
    #expect(percussionKey == nil, "percussion produced key \(String(describing: percussionKey))")
}

private func tonalBuffer(sampleRate: Double, pitches: [Double], seconds: Double, detuneCents: Double) -> SampleBuffer {
    let frames = Int(sampleRate * seconds)
    let factor = pow(2, detuneCents / 1200)
    return SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 2) { left, right in
        for frame in 0..<frames {
            let time = Double(frame) / sampleRate
            var value = 0.0
            for (index, pitch) in pitches.enumerated() {
                let frequency = pitch * factor
                let envelope = 0.55 + 0.45 * sin(2 * .pi * (0.11 + Double(index) * 0.02) * time + Double(index))
                value += (sin(2 * .pi * frequency * time) + 0.25 * sin(2 * .pi * frequency * 2 * time)) * envelope
            }
            value /= Double(pitches.count) * 1.4
            left[frame] = Float(value)
            right[frame] = Float(value * 0.9)
        }
    }
}

@Test func zeroCrossingUsesMonoSumAndNearestUpwardCrossing() {
    let buffer = SampleBuffer(frameCount: 9, sampleRate: 44_100, channelCount: 2) { left, right in
        let leftValues: [Float] = [-0.4, -0.2, 0.1, -0.2, 0.1, 0.1, 0.1, -0.2, 0.3]
        let rightValues: [Float] = [-0.4, -0.2, 0.1, -0.2, 0.1, 0.1, 0.1, -0.2, 0.3]
        for index in 0..<9 {
            left[index] = leftValues[index]
            right[index] = rightValues[index]
        }
    }
    #expect(MusicAnalysis.zeroCrossing(near: 1, in: buffer) == 2)
    #expect(MusicAnalysis.zeroCrossing(near: 5, in: buffer) == 4)
    #expect(MusicAnalysis.zeroCrossing(near: 7, in: buffer) == 8)
    #expect(MusicAnalysis.zeroCrossing(near: 6, in: buffer, radius: 1) == 6)

    let stereo = SampleBuffer(frameCount: 4, sampleRate: 44_100, channelCount: 2) { left, right in
        let leftValues: [Float] = [-0.2, 0.2, 0.2, 0.1]
        let rightValues: [Float] = [0.4, -0.4, -0.1, -0.3]
        for index in 0..<4 {
            left[index] = leftValues[index]
            right[index] = rightValues[index]
        }
    }
    #expect(MusicAnalysis.zeroCrossing(near: 2, in: stereo) == 2)
}

@Test func fiveMinuteSongOnsetsCompleteUnderTwoSeconds() async {
    let sampleRate = 44_100.0
    let loopFrames = Int(sampleRate * 2)
    let loopBuffer = rhythmicLoop(frames: loopFrames, sampleRate: sampleRate, beatFrames: sampleRate * 0.5)
    let totalFrames = Int(sampleRate * 300)
    let song = SampleBuffer(frameCount: totalFrames, sampleRate: sampleRate, channelCount: 2) { left, right in
        var written = 0
        while written < totalFrames {
            let count = min(loopFrames, totalFrames - written)
            left.advanced(by: written).update(from: loopBuffer.left, count: count)
            right.advanced(by: written).update(from: loopBuffer.right, count: count)
            written += count
        }
    }
    let clock = ContinuousClock()
    let start = clock.now
    let onsets = await MusicAnalysis.onsets(song)
    let elapsed = clock.now - start
    #expect(onsets.count > 500)
    #expect(elapsed < .seconds(2), "5-minute onsets took \(elapsed)")
    print(String(format: "onsets_5min_ms=%.1f count=%d", milliseconds(elapsed), onsets.count))
}

@Test func timeStretcherKeepsExactLengthAndPlainSliceAtOne() async throws {
    let sampleRate = 48_000.0
    let frames = 12_345
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 2) { left, right in
        for frame in 0..<frames {
            left[frame] = Float(sin(Double(frame) * 0.031))
            right[frame] = Float(cos(Double(frame) * 0.017))
        }
    }
    let plain = try await TimeStretcher.render(buffer, range: 200..<10_000, ratio: 1, semitones: 0)
    #expect(plain.frameCount == 9_800)
    for frame in 0..<9_800 {
        #expect(plain.left[frame] == buffer.left[200 + frame])
        #expect(plain.right[frame] == buffer.right[200 + frame])
    }
    for ratio in [0.25, 0.5, 1.5, 4.0] {
        let output = try await TimeStretcher.render(buffer, range: 200..<10_000, ratio: ratio, semitones: 0)
        #expect(output.frameCount == Int((9_800.0 * ratio).rounded()))
    }
}

@Test(arguments: [0.25, 0.5, 2.0, 4.0])
private func timeStretcherAlignsFirstTransient(ratio: Double) async throws {
    let sampleRate = 48_000.0
    let frames = Int(sampleRate * 2.5)
    let transient = 12_000
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for offset in 0..<4_000 {
            let time = Double(offset) / sampleRate
            let click = offset == 0 ? 0.85 : 0
            let tone = sin(2 * .pi * 620 * time) * 0.65 * exp(-time * 18)
            left[transient + offset] = Float(click + tone)
        }
    }
    let output = try await TimeStretcher.render(buffer, range: 0..<frames, ratio: ratio, semitones: 0)
    #expect(output.frameCount == Int((Double(frames) * ratio).rounded()))
    var peak: Float = 0
    vDSP_maxmgv(output.left, 1, &peak, vDSP_Length(output.frameCount))
    let threshold = max(peak * 0.1, 1e-4)
    let measured = (0..<output.frameCount).first { abs(output.left[$0]) >= threshold } ?? output.frameCount
    let expected = Int((Double(transient) * ratio).rounded())
    let tolerance = Int(sampleRate * 0.003)
    #expect(abs(measured - expected) <= tolerance,
            "ratio \(ratio): transient at \(measured), expected \(expected)")
    print(String(format: "transient_ratio=%.2f error_ms=%.3f",
                 ratio, Double(abs(measured - expected)) / sampleRate * 1_000))
}

@Test(arguments: [220.0, 330.0, 440.0])
private func timeStretcherKeepsPitchWhenStretching(frequency: Double) async throws {
    let sampleRate = 48_000.0
    let frames = Int(sampleRate * 1.5)
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for frame in 0..<frames {
            left[frame] = Float(sin(2 * .pi * frequency * Double(frame) / sampleRate) * 0.7)
        }
    }
    let output = try await TimeStretcher.render(buffer, range: 0..<frames, ratio: 2.0, semitones: 0)
    let estimate = upwardZeroCrossingFrequency(output, skip: Int(sampleRate * 0.1))
    #expect(abs(estimate - frequency) < 2.0, "pitch \(frequency) became \(estimate)")
}

@Test(arguments: [0.25, 0.5, 1.5, 4.0])
private func timeStretcherKeepsPitchAcrossRatios(ratio: Double) async throws {
    let sampleRate = 48_000.0
    let frames = Int(sampleRate * 1.5)
    let frequency = 330.0
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for frame in 0..<frames {
            left[frame] = Float(sin(2 * .pi * frequency * Double(frame) / sampleRate) * 0.7)
        }
    }
    let output = try await TimeStretcher.render(buffer, range: 0..<frames, ratio: ratio, semitones: 0)
    #expect(output.frameCount == Int((Double(frames) * ratio).rounded()))
    let estimate = upwardZeroCrossingFrequency(output, skip: Int(output.sampleRate * 0.05))
    #expect(abs(estimate - frequency) < 3.0, "ratio \(ratio): pitch \(estimate), expected \(frequency)")
}

@Test(arguments: [-12.0, 7.0, 12.0])
private func timeStretcherShiftsPitchIndependently(semitones: Double) async throws {
    let sampleRate = 48_000.0
    let frames = Int(sampleRate)
    let baseFrequency = 220.0
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for frame in 0..<frames {
            left[frame] = Float(sin(2 * .pi * baseFrequency * Double(frame) / sampleRate) * 0.7)
        }
    }
    let output = try await TimeStretcher.render(buffer, range: 0..<frames, ratio: 1.0, semitones: semitones)
    #expect(output.frameCount == frames)
    let expected = baseFrequency * pow(2, semitones / 12)
    let estimate = upwardZeroCrossingFrequency(output, skip: Int(sampleRate * 0.05))
    #expect(abs(estimate - expected) < max(3, expected * 0.01),
            "semitone \(semitones): pitch \(estimate), expected \(expected)")
}

@Test func timeStretcherCombinesRatioAndSemitones() async throws {
    let sampleRate = 48_000.0
    let frames = Int(sampleRate * 1.5)
    let baseFrequency = 330.0
    let buffer = SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: 1) { left, _ in
        for frame in 0..<frames {
            left[frame] = Float(sin(2 * .pi * baseFrequency * Double(frame) / sampleRate) * 0.7)
        }
    }
    for (ratio, semitones) in [(2.0, 7.0), (0.5, -5.0), (1.5, -12.0)] {
        let output = try await TimeStretcher.render(
            buffer, range: 0..<frames, ratio: ratio, semitones: semitones
        )
        #expect(output.frameCount == Int((Double(frames) * ratio).rounded()))
        let expected = baseFrequency * pow(2, semitones / 12)
        let estimate = upwardZeroCrossingFrequency(output, skip: Int(output.sampleRate * 0.05))
        #expect(abs(estimate - expected) < max(3, expected * 0.015),
                "ratio \(ratio), semitone \(semitones): pitch \(estimate), expected \(expected)")
    }
}

@Test func timeStretcherHonoursCancellation() async {
    let buffer = SampleBuffer(frameCount: 48_000, sampleRate: 48_000, channelCount: 1) { _, _ in }
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await TimeStretcher.render(buffer, range: 0..<48_000, ratio: 2, semitones: 0)
    }
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}

private func upwardZeroCrossingFrequency(_ buffer: SampleBuffer, skip: Int) -> Double {
    guard buffer.frameCount > skip * 2 else { return 0 }
    var crossings = 0
    let lower = max(skip, 1)
    let upper = buffer.frameCount
    for frame in lower..<upper {
        let previous = (buffer.left[frame - 1] + buffer.right[frame - 1]) * 0.5
        let current = (buffer.left[frame] + buffer.right[frame]) * 0.5
        if previous <= 0, current > 0 { crossings += 1 }
    }
    let duration = Double(upper - lower) / buffer.sampleRate
    return Double(crossings) / duration
}

