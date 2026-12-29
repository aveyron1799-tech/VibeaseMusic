import Accelerate
import Foundation
import Testing
@testable import SamplerCore

private let expectedNames = [
    "底鼓", "军鼓", "拍手", "边击", "闭合踩镲", "开放踩镲", "沙锤", "铃鼓",
    "低音通鼓", "中音通鼓", "高音通鼓", "牛铃", "吊镲", "节奏镲", "康加鼓", "808 低音",
]

private func monoMix(_ buffer: SampleBuffer) -> [Float] {
    var mono = [Float](repeating: 0, count: buffer.frameCount)
    for frame in 0..<buffer.frameCount {
        mono[frame] = (buffer.left[frame] + buffer.right[frame]) * 0.5
    }
    return mono
}

private func nextPowerOfTwo(_ value: Int) -> Int {
    var result = 1
    while result < value { result <<= 1 }
    return result
}

// Energy weighting keeps a wideband -70 dB noise floor from dominating sparse low drums.
private func powerSpectralCentroid(_ buffer: SampleBuffer) -> Double {
    let usable = min(buffer.frameCount, 32_768)
    guard usable > 0 else { return 0 }
    let size = nextPowerOfTwo(max(usable, 4_096))
    let half = size / 2
    let log2n = vDSP_Length(Int(log2(Double(size))))
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return 0 }
    defer { vDSP_destroy_fftsetup(setup) }

    var samples = [Float](repeating: 0, count: size)
    for frame in 0..<usable {
        samples[frame] = (buffer.left[frame] + buffer.right[frame]) * 0.5
    }
    var window = [Float](repeating: 0, count: size)
    vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_DENORM))
    vDSP_vmul(samples, 1, window, 1, &samples, 1, vDSP_Length(size))

    var real = [Float](repeating: 0, count: half)
    var imag = [Float](repeating: 0, count: half)
    var magnitude = [Float](repeating: 0, count: half)
    real.withUnsafeMutableBufferPointer { realBuffer in
        imag.withUnsafeMutableBufferPointer { imagBuffer in
            var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
            samples.withUnsafeBufferPointer { sampleBuffer in
                let complex = UnsafeRawPointer(sampleBuffer.baseAddress!).bindMemory(to: DSPComplex.self, capacity: half)
                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
            }
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            magnitude.withUnsafeMutableBufferPointer { magnitudeBuffer in
                vDSP_zvabs(&split, 1, magnitudeBuffer.baseAddress!, 1, vDSP_Length(half))
            }
        }
    }

    var weighted = 0.0
    var total = 0.0
    for bin in 0..<half {
        let value = Double(magnitude[bin])
        let power = value * value
        let frequency = Double(bin) * buffer.sampleRate / Double(size)
        weighted += frequency * power
        total += power
    }
    return total > 0 ? weighted / total : 0
}

private func decayTime(_ buffer: SampleBuffer, dropDb: Double = 20) -> Double {
    let mono = monoMix(buffer)
    guard !mono.isEmpty, buffer.sampleRate > 0 else { return 0 }
    let window = max(1, Int((buffer.sampleRate * 0.005).rounded()))
    var envelope: [Double] = []
    var start = 0
    while start < mono.count {
        let end = min(start + window, mono.count)
        var sum = 0.0
        for index in start..<end { sum += Double(mono[index]) * Double(mono[index]) }
        envelope.append((sum / Double(end - start)).squareRoot())
        start = end
    }
    guard let peak = envelope.max(), peak > 0 else { return 0 }
    let peakIndex = envelope.firstIndex(of: peak) ?? 0
    let threshold = peak * pow(10, -dropDb / 20)
    var last = peakIndex
    for index in peakIndex..<envelope.count where envelope[index] >= threshold {
        last = index
    }
    return Double((last - peakIndex + 1) * window) / buffer.sampleRate
}

private func peakMagnitude(_ buffer: SampleBuffer) -> Float {
    var peak: Float = 0
    for frame in 0..<buffer.frameCount {
        peak = max(peak, abs(buffer.left[frame]), abs(buffer.right[frame]))
    }
    return peak
}

private func mean(_ buffer: SampleBuffer) -> Float {
    var sum: Double = 0
    for frame in 0..<buffer.frameCount {
        sum += Double(buffer.left[frame]) + Double(buffer.right[frame])
    }
    let divisor = Double(max(1, buffer.frameCount * buffer.channelCount))
    return Float(sum / divisor)
}

private func containsHan(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) }
}

private func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
}

@Test func drumKitsHaveSixteenOrderedVoicesAndChokeGroups() {
    let kits = DrumSynth.kits()
    #expect(kits.count == 2)
    #expect(kits[0].name == "VS-16 基础鼓组")
    #expect(kits[1].name == "VS-16 灰尘鼓组")
    for (kitIndex, kit) in kits.enumerated() {
        #expect(kit.voices.count == 16)
        for (pad, voice) in kit.voices.enumerated() {
            #expect(voice.name.contains(expectedNames[pad]), "kit \(kitIndex) pad \(pad): \(voice.name)")
            #expect(voice.chokeGroup == ((pad == 4 || pad == 5) ? 1 : 0))
            #expect(!voice.tags.isEmpty)
            #expect(voice.tags.allSatisfy { containsHan($0) || $0 == "808" })
            #expect(voice.buffer.frameCount > 0)
            #expect(voice.buffer.sampleRate == 48_000)
            #expect(voice.buffer.channelCount == 1 || voice.buffer.channelCount == 2)
        }
        #expect(kit.voices[4].chokeGroup == kit.voices[5].chokeGroup)
    }
    #expect(kits[0].voices[0].tags.contains("底鼓"))
    #expect(kits[0].voices[1].tags.contains("军鼓"))
    #expect(kits[0].voices[4].tags.contains("踩镲"))
    #expect(kits[0].voices[15].tags.contains("808"))
    #expect(kits[1].voices[15].tags.contains("808"))
}

@Test func drumKitSynthesisIsDeterministicAndNormalised() {
    let first = DrumSynth.kits()
    let second = DrumSynth.kits()
    let target: Float = 0.707_945_8
    var maxPeakError: Float = 0
    var maxDCMagnitude: Float = 0
    for (kitA, kitB) in zip(first, second) {
        for (a, b) in zip(kitA.voices, kitB.voices) {
            #expect(a.buffer.frameCount == b.buffer.frameCount)
            #expect(a.buffer.channelCount == b.buffer.channelCount)
            var mismatch = false
            for frame in 0..<a.buffer.frameCount {
                if a.buffer.left[frame] != b.buffer.left[frame] { mismatch = true }
                if a.buffer.channelCount == 2 {
                    if a.buffer.right[frame] != b.buffer.right[frame] { mismatch = true }
                }
            }
            #expect(!mismatch, "\(a.name) is not deterministic")
            let peak = peakMagnitude(a.buffer)
            #expect(abs(peak - target) < 0.02, "\(a.name) peak \(peak)")
            let dc = mean(a.buffer)
            #expect(abs(dc) < 5e-4, "\(a.name) DC \(dc)")
            maxPeakError = max(maxPeakError, abs(peak - target))
            maxDCMagnitude = max(maxDCMagnitude, abs(dc))
            #expect(a.buffer.left[0] == 0)
            #expect(a.buffer.left[a.buffer.frameCount - 1] == 0)
            if a.buffer.channelCount == 2 {
                #expect(a.buffer.right[a.buffer.frameCount - 1] == 0)
            }
            let lastTenMs = max(1, Int(a.buffer.sampleRate * 0.010))
            var tailPeak: Float = 0
            for frame in (a.buffer.frameCount - lastTenMs)..<a.buffer.frameCount {
                tailPeak = max(tailPeak, abs(a.buffer.left[frame]), abs(a.buffer.right[frame]))
            }
            #expect(tailPeak > 1e-4, "\(a.name) appears to have trailing silence")
            #expect(a.buffer.duration > 0.08 && a.buffer.duration < 2.5, "\(a.name) duration \(a.buffer.duration)")
        }
    }
    for voice in first[1].voices {
        let checkFrames = max(1, voice.buffer.frameCount - 32)
        var maximumError: Float = 0
        for frame in 0..<checkFrames {
            let scaled = voice.buffer.left[frame] * 2047
            maximumError = max(maximumError, abs(scaled - scaled.rounded()))
        }
        #expect(maximumError < 2e-3, "\(voice.name) is not 12-bit quantised")
    }
    print(String(format: "drum_max_peak_error=%.5f max_dc=%.6f", maxPeakError, maxDCMagnitude))
}

@Test func drumVoicesHaveDrumlikeSpectraAndDecay() {
    let centroidRanges: [(Double, Double)] = [
        (35, 300), (500, 2_800), (900, 3_500), (450, 2_600),
        (3_500, 8_500), (3_000, 8_000), (3_200, 8_500), (3_500, 8_500),
        (55, 320), (85, 420), (120, 520), (450, 1_800),
        (2_500, 7_000), (2_200, 6_500), (120, 700), (25, 200),
    ]
    let decayRanges: [(Double, Double)] = [
        (0.12, 0.45), (0.07, 0.36), (0.08, 0.40), (0.012, 0.12),
        (0.012, 0.09), (0.10, 0.55), (0.04, 0.23), (0.08, 0.36),
        (0.15, 0.56), (0.12, 0.46), (0.10, 0.40), (0.07, 0.36),
        (0.45, 1.85), (0.35, 1.30), (0.05, 0.26), (0.40, 1.40),
    ]
    let kits = DrumSynth.kits()
    for kit in kits {
        for (pad, voice) in kit.voices.enumerated() {
            let centroid = powerSpectralCentroid(voice.buffer)
            let decay = decayTime(voice.buffer)
            let mono = monoMix(voice.buffer)
            let attackWindow = max(1, Int((voice.buffer.sampleRate * 0.005).rounded()))
            var envelope: [Double] = []
            var windowStart = 0
            while windowStart < mono.count {
                let windowEnd = min(windowStart + attackWindow, mono.count)
                var sum = 0.0
                for index in windowStart..<windowEnd {
                    sum += Double(mono[index] * mono[index])
                }
                envelope.append((sum / Double(windowEnd - windowStart)).squareRoot())
                windowStart = windowEnd
            }
            let envelopePeak = envelope.max() ?? 0
            let attackTime = Double(envelope.firstIndex { $0 >= envelopePeak * 0.9 } ?? 0) * 0.005
            let quarter = max(1, mono.count / 5)
            var firstSum = 0.0
            var lastSum = 0.0
            for index in 0..<quarter {
                firstSum += Double(mono[index] * mono[index])
                lastSum += Double(mono[mono.count - quarter + index] * mono[mono.count - quarter + index])
            }
            let firstRMS = (firstSum / Double(quarter)).squareRoot()
            let lastRMS = (lastSum / Double(quarter)).squareRoot()
            let (minCentroid, maxCentroid) = centroidRanges[pad]
            #expect((minCentroid...maxCentroid).contains(centroid),
                    "\(kit.name) \(voice.name) centroid \(centroid) outside \(minCentroid)...\(maxCentroid)")
            let (minDecay, maxDecay) = decayRanges[pad]
            #expect((minDecay...maxDecay).contains(decay),
                    "\(kit.name) \(voice.name) decay \(decay) outside \(minDecay)...\(maxDecay)")
            #expect(attackTime < 0.06, "\(kit.name) \(voice.name) attack took \(attackTime)s")
            #expect(lastRMS < firstRMS * 0.35, "\(kit.name) \(voice.name) tail did not decay")
        }
    }
    for pad in [4, 5, 6, 7, 12, 13] {
        let modern = powerSpectralCentroid(kits[0].voices[pad].buffer)
        let dusty = powerSpectralCentroid(kits[1].voices[pad].buffer)
        #expect(dusty < modern, "dusty pad \(pad) should be more band-limited: \(dusty) vs \(modern)")
    }
}

@Test func drumKitSynthesisFitsDebugBudgetAndSupportsOtherRates() {
    let clock = ContinuousClock()
    let start = clock.now
    let kits = DrumSynth.kits()
    let elapsed = clock.now - start
    #expect(kits.count == 2)
    #expect(elapsed < .seconds(3), "both kits took \(elapsed)")

    let otherStart = clock.now
    let otherRate = DrumSynth.kits(sampleRate: 44_100)
    let otherElapsed = clock.now - otherStart
    #expect(otherRate.count == 2)
    for kit in otherRate {
        #expect(kit.voices.count == 16)
        for voice in kit.voices {
            #expect(voice.buffer.sampleRate == 44_100)
            #expect(voice.buffer.frameCount > 0)
            #expect(abs(peakMagnitude(voice.buffer) - 0.707_945_8) < 0.02)
        }
    }
    print(String(format: "drum_kits_48k_ms=%.1f drum_kits_44k_ms=%.1f",
                 milliseconds(elapsed), milliseconds(otherElapsed)))
}
