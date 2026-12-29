import Accelerate
import Foundation

public struct Onset: Sendable, Hashable {
    /// Backtracked to the quiet point before the attack, so a slice keeps its transient.
    public var frame: Int
    /// 0...1 relative to the strongest onset in the analysed audio.
    public var strength: Float

    public init(frame: Int, strength: Float) {
        self.frame = frame
        self.strength = strength
    }
}

public struct TempoEstimate: Sendable, Hashable {
    public var bpm: Double
    /// 0...1. Below 0.3 the UI shows the value as uncertain.
    public var confidence: Double
    /// A beat position used to draw and snap to the beat grid.
    public var firstBeatFrame: Double

    public init(bpm: Double, confidence: Double, firstBeatFrame: Double) {
        self.bpm = bpm
        self.confidence = confidence
        self.firstBeatFrame = firstBeatFrame
    }
}

public struct KeyEstimate: Sendable, Hashable {
    public var key: MusicalKey
    public var confidence: Double

    public init(key: MusicalKey, confidence: Double) {
        self.key = key
        self.confidence = confidence
    }
}

/// Offline analysis. Every call is pure, cancellable and must run off the main thread.
public enum MusicAnalysis {
    /// All detectable onsets, ascending. The UI filters by strength for its sensitivity slider.
    public static func onsets(_ buffer: SampleBuffer) async -> [Onset] {
        guard buffer.frameCount > 0, buffer.sampleRate.isFinite, buffer.sampleRate > 0, !Task.isCancelled else { return [] }
        let sampleRate = buffer.sampleRate
        let frames = buffer.frameCount
        let mono = monoMix(buffer)
        if Task.isCancelled { return [] }

        let fftSize = nextPowerOfTwo(Int(sampleRate * 0.03), minimum: 1024, maximum: 4096)
        let half = fftSize / 2
        let log2n = vDSP_Length(integerLog2(fftSize))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }

        let hop = max(1, Int((sampleRate * 0.01).rounded()))
        let analysisFrames = frames / hop + 2
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        var flux = [Float](repeating: 0, count: analysisFrames)
        var windowed = [Float](repeating: 0, count: fftSize)
        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)
        var magnitude = [Float](repeating: 0, count: half)
        var previous = [Float](repeating: 0, count: half)
        var difference = [Float](repeating: 0, count: half)
        var zero: Float = 0
        var epsilon: Float = 1e-6
        var fftScale = Float(1 / Double(fftSize))

        realp.withUnsafeMutableBufferPointer { realBuffer in
            imagp.withUnsafeMutableBufferPointer { imagBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                windowed.withUnsafeMutableBufferPointer { windowedBuffer in
                    magnitude.withUnsafeMutableBufferPointer { magnitudeBuffer in
                        previous.withUnsafeMutableBufferPointer { previousBuffer in
                            difference.withUnsafeMutableBufferPointer { differenceBuffer in
                                window.withUnsafeBufferPointer { windowBuffer in
                                    let magnitudePointer = magnitudeBuffer.baseAddress!
                                    let previousPointer = previousBuffer.baseAddress!
                                    let differencePointer = differenceBuffer.baseAddress!
                                    let windowedPointer = windowedBuffer.baseAddress!
                                    let length = vDSP_Length(half)

                                    for index in 0..<analysisFrames {
                                        let end = min(index * hop, frames)
                                        let start = end - fftSize
                                        vDSP_vclr(windowedPointer, 1, vDSP_Length(fftSize))
                                        let sourceStart = max(0, start)
                                        let sourceEnd = min(end, frames)
                                        let count = sourceEnd - sourceStart
                                        if count > 0 {
                                            let destinationOffset = sourceStart - start
                                            mono.withUnsafeBufferPointer { monoBuffer in
                                                vDSP_vmul(
                                                    monoBuffer.baseAddress! + sourceStart, 1,
                                                    windowBuffer.baseAddress! + destinationOffset, 1,
                                                    windowedPointer + destinationOffset, 1,
                                                    vDSP_Length(count)
                                                )
                                            }
                                        }

                                        if let complex = UnsafeRawPointer(windowedPointer)?.bindMemory(to: DSPComplex.self, capacity: half) {
                                            vDSP_ctoz(complex, 2, &split, 1, length)
                                        }
                                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
                                        vDSP_zvabs(&split, 1, magnitudePointer, 1, length)
                                        vDSP_vsmul(magnitudePointer, 1, &fftScale, magnitudePointer, 1, length)
                                        vDSP_vthr(magnitudePointer, 1, &epsilon, magnitudePointer, 1, length)
                                        vDSP_vsub(previousPointer, 1, magnitudePointer, 1, differencePointer, 1, length)
                                        vDSP_vthr(differencePointer, 1, &zero, differencePointer, 1, length)
                                        differencePointer[0] = 0
                                        var sum: Float = 0
                                        vDSP_sve(differencePointer, 1, &sum, length)
                                        flux[index] = sum
                                        previousPointer.update(from: magnitudePointer, count: half)

                                        if index & 0x7F == 0, Task.isCancelled {
                                            return
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if Task.isCancelled { return [] }

        var globalMax: Float = 0
        vDSP_maxv(flux, 1, &globalMax, vDSP_Length(analysisFrames))
        guard globalMax.isFinite, globalMax > 1e-5 else { return [] }

        var prefix = [Double](repeating: 0, count: analysisFrames + 1)
        var prefixSquares = [Double](repeating: 0, count: analysisFrames + 1)
        for index in 0..<analysisFrames {
            let value = Double(flux[index])
            prefix[index + 1] = prefix[index] + value
            prefixSquares[index + 1] = prefixSquares[index] + value * value
        }

        let radius = max(6, Int((sampleRate * 0.25 / Double(hop)).rounded()))
        let floor = max(globalMax * 0.012, 1e-6)
        var candidates: [(index: Int, value: Float)] = []
        if analysisFrames > 2 {
            for index in 1..<(analysisFrames - 1) {
                let value = flux[index]
                guard value >= floor, value >= flux[index - 1], value > flux[index + 1] else { continue }
                let lower = max(0, index - radius)
                let upper = min(analysisFrames, index + radius + 1)
                let count = Double(upper - lower)
                let mean = (prefix[upper] - prefix[lower]) / count
                let secondMoment = (prefixSquares[upper] - prefixSquares[lower]) / count
                let variance = max(0, secondMoment - mean * mean)
                let threshold = mean * 1.12 + 0.45 * variance.squareRoot() + Double(floor)
                if Double(value) >= threshold {
                    candidates.append((index, value))
                }
            }
        }

        let minimumSpacing = max(1, Int((sampleRate * 0.03 / Double(hop)).rounded()))
        var picked: [(index: Int, value: Float)] = []
        for candidate in candidates {
            if let last = picked.last, candidate.index - last.index < minimumSpacing {
                if candidate.value > last.value {
                    picked[picked.count - 1] = candidate
                }
            } else {
                picked.append(candidate)
            }
        }
        if Task.isCancelled { return [] }

        let maxStrength = picked.map(\.value).max() ?? globalMax
        var result: [Onset] = []
        result.reserveCapacity(picked.count)
        for candidate in picked {
            if Task.isCancelled { return [] }
            let center = min(candidate.index * hop, frames)
            let frame = backtrackOnset(mono: mono, frameCount: frames, sampleRate: sampleRate,
                                       candidate: center, fftSize: fftSize)
            let strength = min(max(candidate.value / maxStrength, 0), 1)
            result.append(Onset(frame: frame, strength: strength))
        }
        result.sort { $0.frame < $1.frame }

        var deduplicated: [Onset] = []
        let mergeDistance = max(1, Int((sampleRate * 0.004).rounded()))
        for onset in result {
            if let last = deduplicated.last, onset.frame - last.frame < mergeDistance {
                if onset.strength > last.strength {
                    deduplicated[deduplicated.count - 1] = onset
                }
            } else {
                deduplicated.append(onset)
            }
        }
        return deduplicated
    }

    /// Folds half and double time into 70...160.
    public static func tempo(_ buffer: SampleBuffer, onsets: [Onset]) async -> TempoEstimate? {
        guard buffer.frameCount > 0, buffer.sampleRate.isFinite, buffer.sampleRate > 0, !Task.isCancelled else { return nil }
        var leftPeak: Float = 0
        var rightPeak: Float = 0
        vDSP_maxmgv(buffer.left, 1, &leftPeak, vDSP_Length(buffer.frameCount))
        vDSP_maxmgv(buffer.right, 1, &rightPeak, vDSP_Length(buffer.frameCount))
        guard leftPeak.isFinite, rightPeak.isFinite, max(leftPeak, rightPeak) > 1e-4 else { return nil }

        var source = onsets.filter {
            $0.strength >= 0.03 && $0.frame >= 0 && $0.frame < buffer.frameCount
        }
        if source.isEmpty {
            source = await MusicAnalysis.onsets(buffer)
        }
        if Task.isCancelled { return nil }
        guard source.count >= 4 else { return nil }
        source.sort { $0.frame < $1.frame }

        let frames = source.map { Double($0.frame) }
        let weights = source.map { max(Double($0.strength), 0.05) }
        let sampleRate = buffer.sampleRate
        guard let minFrame = frames.first, let maxFrame = frames.last, maxFrame > minFrame else { return nil }

        let coarseStep = 0.25
        let candidates = stride(from: 70.0, through: 160.0, by: coarseStep).map { $0 }
        var coarseScores: [(bpm: Double, score: Double, phase: Double)] = []
        coarseScores.reserveCapacity(candidates.count)
        for bpm in candidates {
            if Task.isCancelled { return nil }
            if let result = tempoScore(bpm: bpm, frames: frames, weights: weights, sampleRate: sampleRate) {
                coarseScores.append((bpm, result.score, result.phase))
            }
        }
        guard !coarseScores.isEmpty else { return nil }

        var top: [(bpm: Double, score: Double)] = []
        for item in coarseScores.sorted(by: { $0.score > $1.score }) {
            if top.allSatisfy({ abs($0.bpm - item.bpm) > 0.6 }) {
                top.append((item.bpm, item.score))
                if top.count == 4 { break }
            }
        }

        var bestBpm = top[0].bpm
        var bestScore = -Double.infinity
        var bestPhase = 0.0
        for seed in top {
            let start = max(70.0, seed.bpm - 0.4)
            let end = min(160.0, seed.bpm + 0.4)
            var bpm = start
            while bpm <= end + 0.0001 {
                if Task.isCancelled { return nil }
                if let result = tempoScore(bpm: bpm, frames: frames, weights: weights, sampleRate: sampleRate),
                   result.score > bestScore {
                    bestScore = result.score
                    bestBpm = (bpm * 10_000).rounded() / 10_000
                    bestPhase = result.phase
                }
                bpm += 0.01
            }
        }
        guard bestScore > 0 else { return nil }

        let sortedScores = coarseScores.map(\.score).sorted()
        let median = sortedScores[sortedScores.count / 2]
        let prominence = clamp((bestScore - median) / max(1 - median, 0.05), 0, 1)

        let period = sampleRate * 60 / bestBpm
        let hitTolerance = min(0.035 * sampleRate, period * 0.15)
        var alignedWeight = 0.0
        var totalWeight = 0.0
        for (frame, weight) in zip(frames, weights) {
            let beat = ((frame - bestPhase) / period).rounded()
            let distance = abs(frame - (bestPhase + beat * period))
            if distance <= hitTolerance { alignedWeight += weight }
            totalWeight += weight
        }
        let hitFraction = totalWeight > 0 ? alignedWeight / totalWeight : 0
        let chance = min(0.85, 2 * (hitTolerance / sampleRate) * bestBpm / 60)
        let excess = clamp((hitFraction - chance) / max(1 - chance, 0.05), 0, 1)
        let confidence = clamp(0.5 * prominence + 0.5 * excess, 0, 1)

        let spanBeats = (maxFrame - minFrame) / period
        guard source.count >= 4, spanBeats >= 3, bestScore >= 0.32, confidence >= 0.3 else { return nil }

        let maxWeight = weights.max() ?? 1
        let anchorIndex = weights.firstIndex(where: { $0 >= maxWeight * 0.4 }) ?? 0
        let anchorFrame = frames[anchorIndex]
        let beatIndex = ((anchorFrame - bestPhase) / period).rounded()
        var firstBeat = bestPhase + beatIndex * period
        if firstBeat < 0 { firstBeat += ceil(-firstBeat / period) * period }
        return TempoEstimate(bpm: bestBpm, confidence: confidence, firstBeatFrame: firstBeat)
    }

    public static func key(_ buffer: SampleBuffer) async -> KeyEstimate? {
        guard buffer.frameCount > 0, buffer.sampleRate.isFinite, buffer.sampleRate > 0, !Task.isCancelled else { return nil }
        var leftPeak: Float = 0
        var rightPeak: Float = 0
        vDSP_maxmgv(buffer.left, 1, &leftPeak, vDSP_Length(buffer.frameCount))
        vDSP_maxmgv(buffer.right, 1, &rightPeak, vDSP_Length(buffer.frameCount))
        guard leftPeak.isFinite, rightPeak.isFinite, max(leftPeak, rightPeak) > 1e-4 else { return nil }

        let sampleRate = buffer.sampleRate
        let frames = buffer.frameCount
        let fftSize = nextPowerOfTwo(Int(sampleRate * 0.17), minimum: 2048, maximum: 16_384)
        let half = fftSize / 2
        let hop = max(1, fftSize / 2)
        let log2n = vDSP_Length(integerLog2(fftSize))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        let minimumFrequency = 55.0
        let maximumFrequency = min(2_000.0, sampleRate * 0.45)
        let bandStart = max(1, Int(ceil(minimumFrequency * Double(fftSize) / sampleRate)))
        let bandEnd = min(half, Int(floor(maximumFrequency * Double(fftSize) / sampleRate)) + 1)
        guard bandEnd - bandStart > 4 else { return nil }

        var binMidi = [Double](repeating: 0, count: half)
        var binMidiStep = [Double](repeating: 0, count: half)
        for bin in 1..<half {
            let frequency = Double(bin) * sampleRate / Double(fftSize)
            binMidi[bin] = 69 + 12 * log2(frequency / 440)
            binMidiStep[bin] = 12 * log2(Double(bin + 1) / Double(bin))
        }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        var windowed = [Float](repeating: 0, count: fftSize)
        var mono = [Float](repeating: 0, count: fftSize)
        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)
        var magnitude = [Float](repeating: 0, count: half)
        var halfFloat: Float = 0.5

        func loadMagnitude(frameIndex: Int, split: inout DSPSplitComplex,
                           windowedPointer: UnsafeMutablePointer<Float>,
                           monoPointer: UnsafeMutablePointer<Float>,
                           magnitudePointer: UnsafeMutablePointer<Float>,
                           windowPointer: UnsafePointer<Float>) -> Float {
            let start = frameIndex * hop
            let count = min(fftSize, frames - start)
            vDSP_vclr(windowedPointer, 1, vDSP_Length(fftSize))
            if count > 0 {
                vDSP_vadd(buffer.left + start, 1, buffer.right + start, 1, monoPointer, 1, vDSP_Length(count))
                vDSP_vsmul(monoPointer, 1, &halfFloat, monoPointer, 1, vDSP_Length(count))
                vDSP_vmul(monoPointer, 1, windowPointer, 1, windowedPointer, 1, vDSP_Length(count))
            }
            if let complex = UnsafeRawPointer(windowedPointer)?.bindMemory(to: DSPComplex.self, capacity: half) {
                vDSP_ctoz(complex, 2, &split, 1, vDSP_Length(half))
            }
            vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
            vDSP_zvabs(&split, 1, magnitudePointer, 1, vDSP_Length(half))
            var frameMax: Float = 0
            vDSP_maxv(magnitudePointer + bandStart, 1, &frameMax, vDSP_Length(bandEnd - bandStart))
            return frameMax
        }

        let totalFrames = max(1, (frames - 1) / hop + 1)
        var tuningHistogram = [Double](repeating: 0, count: 100)
        var tuningCos = 0.0
        var tuningSin = 0.0
        var tuningWeight = 0.0
        let tuningStride = max(1, totalFrames / 160)
        var tuningPeakSum: Float = 0

        realp.withUnsafeMutableBufferPointer { realBuffer in
            imagp.withUnsafeMutableBufferPointer { imagBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                windowed.withUnsafeMutableBufferPointer { windowedBuffer in
                    mono.withUnsafeMutableBufferPointer { monoBuffer in
                        magnitude.withUnsafeMutableBufferPointer { magnitudeBuffer in
                            window.withUnsafeBufferPointer { windowBuffer in
                                let mag = magnitudeBuffer.baseAddress!
                                for frameIndex in stride(from: 0, to: totalFrames, by: tuningStride) {
                                    if Task.isCancelled { return }
                                    let frameMax = loadMagnitude(
                                        frameIndex: frameIndex, split: &split,
                                        windowedPointer: windowedBuffer.baseAddress!,
                                        monoPointer: monoBuffer.baseAddress!,
                                        magnitudePointer: mag,
                                        windowPointer: windowBuffer.baseAddress!
                                    )
                                    tuningPeakSum += frameMax
                                    guard frameMax > 1e-4 else { continue }
                                    let peakFloor = frameMax * 0.06
                                    for bin in (bandStart + 1)..<(bandEnd - 1) {
                                        let value = mag[bin]
                                        guard value > peakFloor, value > mag[bin - 1], value > mag[bin + 1] else { continue }
                                        let denominator = mag[bin - 1] - 2 * value + mag[bin + 1]
                                        let delta = denominator != 0
                                            ? max(-0.5, min(0.5, 0.5 * (mag[bin - 1] - mag[bin + 1]) / denominator))
                                            : 0
                                        let midi = binMidi[bin] + Double(delta) * binMidiStep[bin]
                                        var cents = (midi - midi.rounded()) * 100
                                        while cents < -50 { cents += 100 }
                                        while cents >= 50 { cents -= 100 }
                                        let weight = Double(value) * Double(value)
                                        let index = max(0, min(99, Int((cents + 50).rounded(.down))))
                                        tuningHistogram[index] += weight
                                        let angle = 2 * Double.pi * (cents / 100)
                                        tuningCos += weight * cos(angle)
                                        tuningSin += weight * sin(angle)
                                        tuningWeight += weight
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if Task.isCancelled || tuningWeight <= 1e-6 { return nil }

        var bestTuningBin = 0
        var bestTuningScore = -Double.infinity
        for index in 0..<100 {
            var score = 0.0
            for offset in -4...4 {
                let weight = exp(-0.5 * pow(Double(offset) / 2, 2))
                score += weight * tuningHistogram[(index + offset + 100) % 100]
            }
            if score > bestTuningScore {
                bestTuningScore = score
                bestTuningBin = index
            }
        }
        var moment = 0.0
        var momentWeight = 0.0
        for offset in -4...4 {
            let weight = tuningHistogram[(bestTuningBin + offset + 100) % 100]
            moment += Double(offset) * weight
            momentWeight += weight
        }
        var tuningCents = -50 + Double(bestTuningBin) + 0.5 + (momentWeight > 0 ? moment / momentWeight : 0)
        while tuningCents < -50 { tuningCents += 100 }
        while tuningCents >= 50 { tuningCents -= 100 }
        let tuningResultant = tuningWeight > 0
            ? (tuningCos * tuningCos + tuningSin * tuningSin).squareRoot() / tuningWeight
            : 0

        var chroma = [Double](repeating: 0, count: 12)
        var totalPitchWeight = 0.0
        var activeFrames = 0
        realp.withUnsafeMutableBufferPointer { realBuffer in
            imagp.withUnsafeMutableBufferPointer { imagBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imagBuffer.baseAddress!)
                windowed.withUnsafeMutableBufferPointer { windowedBuffer in
                    mono.withUnsafeMutableBufferPointer { monoBuffer in
                        magnitude.withUnsafeMutableBufferPointer { magnitudeBuffer in
                            window.withUnsafeBufferPointer { windowBuffer in
                                let mag = magnitudeBuffer.baseAddress!
                                for frameIndex in 0..<totalFrames {
                                    if frameIndex & 0x1F == 0, Task.isCancelled { return }
                                    let frameMax = loadMagnitude(
                                        frameIndex: frameIndex, split: &split,
                                        windowedPointer: windowedBuffer.baseAddress!,
                                        monoPointer: monoBuffer.baseAddress!,
                                        magnitudePointer: mag,
                                        windowPointer: windowBuffer.baseAddress!
                                    )
                                    guard frameMax > 1e-4 else { continue }
                                    activeFrames += 1
                                    let binFloor = max(frameMax * 0.004, 1e-7)
                                    for bin in bandStart..<bandEnd {
                                        let value = mag[bin]
                                        guard value > binFloor else { continue }
                                        let adjusted = binMidi[bin] - tuningCents / 100
                                        let nearest = adjusted.rounded()
                                        guard abs(adjusted - nearest) <= 0.38 else { continue }
                                        var pitchClass = Int(nearest) % 12
                                        if pitchClass < 0 { pitchClass += 12 }
                                        let weight = Double(value)
                                        chroma[pitchClass] += weight
                                        totalPitchWeight += weight
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if Task.isCancelled || activeFrames < 2 || totalPitchWeight <= 1e-6 { return nil }

        let sum = chroma.reduce(0, +)
        guard sum > 0 else { return nil }
        let normalized = chroma.map { $0 / sum }
        let maxChroma = normalized.max() ?? 0
        let maxRatio = maxChroma * 12
        guard maxRatio >= 1.18, tuningResultant >= 0.06 else { return nil }

        let major: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
        let minor: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]
        let chromaMean = normalized.reduce(0, +) / 12
        let chromaDeviation = normalized.reduce(0) { $0 + ($1 - chromaMean) * ($1 - chromaMean) }
        guard chromaDeviation > 0 else { return nil }

        var bestKey = MusicalKey(tonic: 0, isMinor: false)
        var bestCorrelation = -Double.infinity
        var runnerUp = -Double.infinity
        for tonic in 0..<12 {
            for (isMinor, profile) in [(false, major), (true, minor)] {
                let profileMean = profile.reduce(0, +) / 12
                var dot = 0.0
                var profileDeviation = 0.0
                for pitchClass in 0..<12 {
                    let profileValue = profile[(pitchClass - tonic + 12) % 12]
                    let chromaValue = normalized[pitchClass]
                    dot += (chromaValue - chromaMean) * (profileValue - profileMean)
                    profileDeviation += (profileValue - profileMean) * (profileValue - profileMean)
                }
                guard profileDeviation > 0 else { continue }
                let correlation = dot / (chromaDeviation * profileDeviation).squareRoot()
                if correlation > bestCorrelation {
                    runnerUp = bestCorrelation
                    bestCorrelation = correlation
                    bestKey = MusicalKey(tonic: tonic, isMinor: isMinor)
                } else if correlation > runnerUp {
                    runnerUp = correlation
                }
            }
        }
        let confidence = clamp(bestCorrelation - runnerUp, 0, 1)
        guard bestCorrelation >= 0.45, confidence >= 0.045 else { return nil }
        return KeyEstimate(key: bestKey, confidence: confidence)
    }

    /// Nearest upward zero crossing within `radius` frames, else `frame`.
    public static func zeroCrossing(near frame: Int, in buffer: SampleBuffer, radius: Int = 512) -> Int {
        guard buffer.frameCount > 1, radius >= 0 else { return frame }
        let lower = max(1, frame - radius)
        let upper = min(buffer.frameCount - 1, frame + radius)
        guard lower <= upper else { return frame }
        let left = buffer.left
        let right = buffer.right
        var nearest: Int?
        var nearestDistance = Int.max
        for candidate in lower...upper {
            let previous = (left[candidate - 1] + right[candidate - 1]) * 0.5
            let current = (left[candidate] + right[candidate]) * 0.5
            guard previous <= 0, current > 0 else { continue }
            let distance = abs(candidate - frame)
            if distance < nearestDistance {
                nearestDistance = distance
                nearest = candidate
                if distance == 0 { break }
            }
        }
        return nearest ?? frame
    }
}

private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
    min(max(value, lower), upper)
}

private func integerLog2(_ value: Int) -> Int {
    var number = max(value, 1)
    var result = 0
    while number > 1 {
        number >>= 1
        result += 1
    }
    return result
}

private func nextPowerOfTwo(_ value: Int, minimum: Int, maximum: Int) -> Int {
    var result = max(minimum, 1)
    while result < value && result < maximum {
        result <<= 1
    }
    return min(result, maximum)
}

private func monoMix(_ buffer: SampleBuffer) -> [Float] {
    var mono = [Float](repeating: 0, count: buffer.frameCount)
    guard buffer.frameCount > 0 else { return mono }
    var half: Float = 0.5
    vDSP_vadd(buffer.left, 1, buffer.right, 1, &mono, 1, vDSP_Length(buffer.frameCount))
    vDSP_vsmul(mono, 1, &half, &mono, 1, vDSP_Length(buffer.frameCount))
    return mono
}

private func backtrackOnset(mono: [Float], frameCount: Int, sampleRate: Double,
                            candidate: Int, fftSize: Int) -> Int {
    guard frameCount > 0 else { return 0 }
    let searchStart = max(0, candidate - Int((sampleRate * 0.09).rounded()))
    let searchEnd = min(frameCount, candidate + Int((sampleRate * 0.02).rounded()) + 1)
    guard searchEnd > searchStart else { return min(max(candidate, 0), frameCount - 1) }

    let blockSize = max(1, Int((sampleRate * 0.002).rounded()))
    let blockCount = (searchEnd - searchStart + blockSize - 1) / blockSize
    var envelope = [Float](repeating: 0, count: blockCount)
    mono.withUnsafeBufferPointer { monoBuffer in
        let pointer = monoBuffer.baseAddress!
        for block in 0..<blockCount {
            let start = searchStart + block * blockSize
            let length = min(blockSize, searchEnd - start)
            var peak: Float = 0
            vDSP_maxmgv(pointer + start, 1, &peak, vDSP_Length(length))
            envelope[block] = peak
        }
    }
    guard let peakBlock = envelope.indices.max(by: { envelope[$0] < envelope[$1] }),
          envelope[peakBlock] > 1e-5 else {
        return min(max(candidate, 0), frameCount - 1)
    }
    let peakValue = envelope[peakBlock]
    if peakBlock == 0 {
        guard searchStart == 0 else { return min(max(candidate, 0), frameCount - 1) }
        let threshold = peakValue * 0.06
        let scanEnd = min(frameCount, searchStart + blockSize)
        for frame in searchStart..<scanEnd where abs(mono[frame]) >= threshold {
            return frame
        }
        return min(max(candidate, 0), frameCount - 1)
    }
    var floorBlock = 0
    var floorValue = envelope[0]
    for block in 1...peakBlock where envelope[block] < floorValue {
        floorValue = envelope[block]
        floorBlock = block
    }
    let riseThreshold = floorValue + 0.10 * (peakValue - floorValue)
    var riseBlock = peakBlock
    for block in floorBlock...peakBlock where envelope[block] >= riseThreshold {
        riseBlock = block
        break
    }

    let sampleThreshold = floorValue + 0.06 * (peakValue - floorValue)
    let scanStart = max(0, searchStart + riseBlock * blockSize - blockSize)
    let scanEnd = min(frameCount, searchStart + (riseBlock + 1) * blockSize)
    for frame in scanStart..<scanEnd {
        if abs(mono[frame]) >= sampleThreshold {
            return frame
        }
    }
    return min(max(searchStart + riseBlock * blockSize, 0), frameCount - 1)
}

private func tempoScore(bpm: Double, frames: [Double], weights: [Double],
                        sampleRate: Double) -> (score: Double, phase: Double)? {
    let period = sampleRate * 60 / bpm
    guard period > 0 else { return nil }
    let bins = 64
    var histogram = [Double](repeating: 0, count: bins)
    for (frame, weight) in zip(frames, weights) {
        var phase = (frame / period).truncatingRemainder(dividingBy: 1)
        if phase < 0 { phase += 1 }
        let bin = min(bins - 1, Int(phase * Double(bins)))
        histogram[bin] += weight
    }
    var smoothed = [Double](repeating: 0, count: bins)
    for bin in 0..<bins {
        var value = histogram[bin]
        for offset in 1...2 {
            let kernel = exp(-0.5 * pow(Double(offset) / 1.2, 2))
            value += kernel * (histogram[(bin + offset) % bins] + histogram[(bin - offset + bins) % bins])
        }
        smoothed[bin] = value
    }

    var seeds: [Int] = []
    for bin in smoothed.indices.sorted(by: { smoothed[$0] > smoothed[$1] }) {
        if seeds.allSatisfy({ candidate in
            let distance = abs(candidate - bin)
            return min(distance, bins - distance) >= 3
        }) {
            seeds.append(bin)
            if seeds.count == 3 { break }
        }
    }

    let tolerance = min(sampleRate * 0.04, period * 0.12)
    let sigma = min(sampleRate * 0.014, period * 0.045)
    var bestScore = -Double.infinity
    var bestPhase = 0.0
    for seed in seeds {
        var phase = (Double(seed) + 0.5) / Double(bins) * period
        for _ in 0..<2 {
            var numerator = 0.0
            var denominator = 0.0
            for (frame, weight) in zip(frames, weights) {
                let index = ((frame - phase) / period).rounded()
                let residual = frame - (phase + index * period)
                guard abs(residual) <= tolerance else { continue }
                let gaussian = exp(-0.5 * (residual / sigma) * (residual / sigma))
                numerator += weight * gaussian * residual
                denominator += weight * gaussian
            }
            if denominator > 0 { phase += numerator / denominator }
            phase = phase.truncatingRemainder(dividingBy: period)
            if phase < 0 { phase += period }
        }

        guard let minFrame = frames.first, let maxFrame = frames.last else { return nil }
        let firstBeat = Int(((minFrame - phase) / period).rounded(.down))
        let lastBeat = Int(((maxFrame - phase) / period).rounded(.up))
        let slotCount = max(1, lastBeat - firstBeat + 1)
        var slotMax = [Double](repeating: 0, count: slotCount)
        var matchedWeight = 0.0
        var totalWeight = 0.0
        for (frame, weight) in zip(frames, weights) {
            totalWeight += weight
            let index = Int(((frame - phase) / period).rounded())
            let residual = frame - (phase + Double(index) * period)
            guard abs(residual) <= tolerance else { continue }
            let aligned = weight * exp(-0.5 * (residual / sigma) * (residual / sigma))
            matchedWeight += aligned
            let slot = index - firstBeat
            if slot >= 0, slot < slotCount, aligned > slotMax[slot] {
                slotMax[slot] = aligned
            }
        }
        let precision = Double(slotMax.reduce(0, +)) / Double(slotCount)
        let recall = totalWeight > 0 ? matchedWeight / totalWeight : 0
        let score = precision + recall > 0 ? 2 * precision * recall / (precision + recall) : 0
        if score > bestScore {
            bestScore = score
            bestPhase = phase
        }
    }
    guard bestScore.isFinite, bestScore > 0 else { return nil }
    return (bestScore, bestPhase)
}

public enum TimeStretcher {
    /// Renders `range` with length multiplied by `ratio` and pitch shifted by `semitones`,
    /// independently. Output length is exactly `round(range.count * ratio)` frames.
    public static func render(_ buffer: SampleBuffer, range: Range<Int>, ratio: Double,
                              semitones: Double) async throws -> SampleBuffer {
        try Task.checkCancellation()
        let clamped = range.clamped(to: 0..<buffer.frameCount)
        let inputCount = clamped.count
        if abs(ratio - 1) < 1e-9, abs(semitones) < 1e-9 {
            return buffer.slice(clamped)
        }
        let empty = SampleBuffer(frameCount: 0, sampleRate: buffer.sampleRate,
                                 channelCount: buffer.channelCount) { _, _ in }
        guard inputCount > 0, buffer.sampleRate.isFinite, buffer.sampleRate > 0,
              ratio.isFinite, ratio > 0, semitones.isFinite else { return empty }
        let scaledCount = Double(inputCount) * ratio
        guard scaledCount.isFinite, scaledCount <= Double(Int.max) else { return empty }
        let outputCount = max(0, Int(scaledCount.rounded()))
        guard outputCount > 0 else { return empty }

        let pitchFactor = pow(2, semitones / 12)
        guard pitchFactor.isFinite, pitchFactor > 0 else { return empty }
        let scaledIntermediate = abs(semitones) < 1e-9
            ? Double(outputCount)
            : Double(outputCount) * pitchFactor
        guard scaledIntermediate.isFinite, scaledIntermediate <= Double(Int.max) else {
            return empty
        }
        let intermediateCount = abs(semitones) < 1e-9
            ? outputCount
            : max(1, Int(scaledIntermediate.rounded()))
        let intermediate = try await wsola(buffer, range: clamped, targetCount: intermediateCount)
        if intermediateCount == outputCount, abs(semitones) < 1e-9 {
            return intermediate
        }
        try Task.checkCancellation()
        return resample(intermediate, to: outputCount)
    }

    private static func wsola(_ buffer: SampleBuffer, range: Range<Int>,
                              targetCount: Int) async throws -> SampleBuffer {
        let inputCount = range.count
        let sampleRate = buffer.sampleRate
        let frameSize: Int
        if sampleRate >= 32_000 {
            frameSize = 1024
        } else {
            var size = 256
            while size < Int(sampleRate * 0.022), size < 1024 { size <<= 1 }
            frameSize = size
        }
        let hop = frameSize / 2
        let seek = min(Int((sampleRate * 0.002).rounded()), hop / 3)
        let anchor = firstTransient(buffer, range: range)

        var window = [Float](repeating: 0, count: frameSize)
        vDSP_hann_window(&window, vDSP_Length(frameSize), Int32(vDSP_HANN_DENORM))
        var anchorWindow = [Float](repeating: 0, count: hop)
        var one: Float = 1
        window.withUnsafeBufferPointer { windowBuffer in
            anchorWindow.withUnsafeMutableBufferPointer { anchorBuffer in
                vDSP_vsub(windowBuffer.baseAddress!, 1, &one, 0, anchorBuffer.baseAddress!, 1, vDSP_Length(hop))
            }
        }

        let anchorOutput = min(targetCount, max(0, Int((Double(anchor) * Double(targetCount) / Double(inputCount)).rounded())))
        var outL = [Float](repeating: 0, count: targetCount)
        var outR = [Float](repeating: 0, count: targetCount)
        var weights = [Float](repeating: 0, count: targetCount)
        let left = buffer.left + range.lowerBound
        let right = buffer.right + range.lowerBound

        if anchor > 0 {
            let segmentIsSilent = peak(left, count: anchor) < 1e-6 && peak(right, count: anchor) < 1e-6
            if !segmentIsSilent, anchorOutput > 0 {
                try renderSegment(
                    left: left, right: right, inputCount: anchor,
                    outputStart: 0, outputCount: anchorOutput,
                    frameSize: frameSize, hop: hop, seek: seek, window: window, anchorWindow: nil,
                    outL: &outL, outR: &outR, weights: &weights
                )
            }
        }

        if anchor < inputCount, anchorOutput < targetCount {
            try renderSegment(
                left: left + anchor, right: right + anchor, inputCount: inputCount - anchor,
                outputStart: anchorOutput, outputCount: targetCount - anchorOutput,
                frameSize: frameSize, hop: hop, seek: seek, window: window, anchorWindow: anchorWindow,
                outL: &outL, outR: &outR, weights: &weights
            )
        }

        return SampleBuffer(frameCount: targetCount, sampleRate: sampleRate,
                            channelCount: buffer.channelCount) { destinationL, destinationR in
            outL.withUnsafeBufferPointer { destinationL.update(from: $0.baseAddress!, count: targetCount) }
            if buffer.channelCount == 2 {
                outR.withUnsafeBufferPointer { destinationR.update(from: $0.baseAddress!, count: targetCount) }
            }
        }
    }

    private static func renderSegment(
        left: UnsafePointer<Float>, right: UnsafePointer<Float>, inputCount: Int,
        outputStart: Int, outputCount: Int, frameSize: Int, hop: Int, seek: Int,
        window: [Float], anchorWindow: [Float]?,
        outL: inout [Float], outR: inout [Float], weights: inout [Float]
    ) throws {
        guard inputCount > 0, outputCount > 0 else { return }
        let stretch = Double(outputCount) / Double(inputCount)
        let frameCount = (outputCount + hop - 1) / hop
        let correlationLength = min(hop / 2, 256)
        let maxStart = max(0, inputCount - frameSize)
        var previousStart = 0
        var frameL = [Float](repeating: 0, count: frameSize)
        var frameR = [Float](repeating: 0, count: frameSize)

        for frameIndex in 0..<frameCount {
            if frameIndex & 0x3F == 0 { try Task.checkCancellation() }
            let outputOffset = frameIndex * hop
            guard outputOffset < outputCount else { break }
            let start: Int
            if frameIndex == 0 {
                start = 0
            } else {
                let nominal = min(maxStart, max(0, Int((Double(outputOffset) / stretch).rounded())))
                start = chooseStart(
                    left: left, right: right, inputCount: inputCount,
                    nominal: nominal, templateStart: previousStart + hop,
                    seek: seek, maxStart: maxStart, length: correlationLength,
                    minimum: previousStart
                )
            }
            previousStart = start

            let outputLength = min(frameSize, outputCount - outputOffset)
            let inputLength = min(frameSize, inputCount - start)
            vDSP_vclr(&frameL, 1, vDSP_Length(frameSize))
            vDSP_vclr(&frameR, 1, vDSP_Length(frameSize))
            if inputLength > 0 {
                frameL.withUnsafeMutableBufferPointer { frame in
                    frame.baseAddress!.update(from: left + start, count: inputLength)
                }
                if right != left {
                    frameR.withUnsafeMutableBufferPointer { frame in
                        frame.baseAddress!.update(from: right + start, count: inputLength)
                    }
                }
            }
            frameL.withUnsafeMutableBufferPointer { frame in
                window.withUnsafeBufferPointer { windowPointer in
                    vDSP_vmul(frame.baseAddress!, 1, windowPointer.baseAddress!, 1,
                              frame.baseAddress!, 1, vDSP_Length(frameSize))
                }
            }
            if right != left {
                frameR.withUnsafeMutableBufferPointer { frame in
                    window.withUnsafeBufferPointer { windowPointer in
                        vDSP_vmul(frame.baseAddress!, 1, windowPointer.baseAddress!, 1,
                                  frame.baseAddress!, 1, vDSP_Length(frameSize))
                    }
                }
            }
            outL.withUnsafeMutableBufferPointer { output in
                frameL.withUnsafeBufferPointer { frame in
                    vDSP_vadd(output.baseAddress! + outputStart + outputOffset, 1,
                              frame.baseAddress!, 1,
                              output.baseAddress! + outputStart + outputOffset, 1,
                              vDSP_Length(outputLength))
                }
            }
            if right != left {
                outR.withUnsafeMutableBufferPointer { output in
                    frameR.withUnsafeBufferPointer { frame in
                        vDSP_vadd(output.baseAddress! + outputStart + outputOffset, 1,
                                  frame.baseAddress!, 1,
                                  output.baseAddress! + outputStart + outputOffset, 1,
                                  vDSP_Length(outputLength))
                    }
                }
            }
            window.withUnsafeBufferPointer { windowPointer in
                weights.withUnsafeMutableBufferPointer { weightBuffer in
                    vDSP_vadd(weightBuffer.baseAddress! + outputStart + outputOffset, 1,
                              windowPointer.baseAddress!, 1,
                              weightBuffer.baseAddress! + outputStart + outputOffset, 1,
                              vDSP_Length(outputLength))
                }
            }

            if frameIndex == 0, let anchorWindow {
                let anchorLength = min(min(hop, inputCount), outputLength)
                guard anchorLength > 0 else { continue }
                frameL.withUnsafeMutableBufferPointer { frame in
                    frame.baseAddress!.update(from: left, count: anchorLength)
                }
                if right != left {
                    frameR.withUnsafeMutableBufferPointer { frame in
                        frame.baseAddress!.update(from: right, count: anchorLength)
                    }
                }
                frameL.withUnsafeMutableBufferPointer { frame in
                    anchorWindow.withUnsafeBufferPointer { windowPointer in
                        vDSP_vmul(frame.baseAddress!, 1, windowPointer.baseAddress!, 1,
                                  frame.baseAddress!, 1, vDSP_Length(anchorLength))
                    }
                }
                if right != left {
                    frameR.withUnsafeMutableBufferPointer { frame in
                        anchorWindow.withUnsafeBufferPointer { windowPointer in
                            vDSP_vmul(frame.baseAddress!, 1, windowPointer.baseAddress!, 1,
                                      frame.baseAddress!, 1, vDSP_Length(anchorLength))
                        }
                    }
                }
                outL.withUnsafeMutableBufferPointer { output in
                    frameL.withUnsafeBufferPointer { frame in
                        vDSP_vadd(output.baseAddress! + outputStart, 1,
                                  frame.baseAddress!, 1,
                                  output.baseAddress! + outputStart, 1,
                                  vDSP_Length(anchorLength))
                    }
                }
                if right != left {
                    outR.withUnsafeMutableBufferPointer { output in
                        frameR.withUnsafeBufferPointer { frame in
                            vDSP_vadd(output.baseAddress! + outputStart, 1,
                                      frame.baseAddress!, 1,
                                      output.baseAddress! + outputStart, 1,
                                      vDSP_Length(anchorLength))
                        }
                    }
                }
                anchorWindow.withUnsafeBufferPointer { windowPointer in
                    weights.withUnsafeMutableBufferPointer { weightBuffer in
                        vDSP_vadd(weightBuffer.baseAddress! + outputStart, 1,
                                  windowPointer.baseAddress!, 1,
                                  weightBuffer.baseAddress! + outputStart, 1,
                                  vDSP_Length(anchorLength))
                    }
                }
            }
        }

        let range = outputStart..<(outputStart + outputCount)
        var floor: Float = 1e-6
        var safeWeights = Array(weights[range])
        safeWeights.withUnsafeMutableBufferPointer { buffer in
            vDSP_vthr(buffer.baseAddress!, 1, &floor, buffer.baseAddress!, 1, vDSP_Length(outputCount))
        }
        outL.withUnsafeMutableBufferPointer { output in
            safeWeights.withUnsafeBufferPointer { weightPointer in
                vDSP_vdiv(weightPointer.baseAddress!, 1,
                          output.baseAddress! + outputStart, 1,
                          output.baseAddress! + outputStart, 1, vDSP_Length(outputCount))
            }
        }
        if right != left {
            outR.withUnsafeMutableBufferPointer { output in
                safeWeights.withUnsafeBufferPointer { weightPointer in
                    vDSP_vdiv(weightPointer.baseAddress!, 1,
                              output.baseAddress! + outputStart, 1,
                              output.baseAddress! + outputStart, 1, vDSP_Length(outputCount))
                }
            }
        }
    }

    private static func chooseStart(
        left: UnsafePointer<Float>, right: UnsafePointer<Float>, inputCount: Int,
        nominal: Int, templateStart: Int, seek: Int, maxStart: Int,
        length: Int, minimum: Int
    ) -> Int {
        guard maxStart > 0, length > 16, templateStart >= 0, templateStart + length <= inputCount else {
            return max(minimum, min(maxStart, nominal))
        }
        var templateEnergy: Float = 0
        vDSP_dotpr(left + templateStart, 1, left + templateStart, 1, &templateEnergy, vDSP_Length(length))
        if right != left {
            var rightEnergy: Float = 0
            vDSP_dotpr(right + templateStart, 1, right + templateStart, 1, &rightEnergy, vDSP_Length(length))
            templateEnergy += rightEnergy
        }
        guard templateEnergy > 1e-8 else { return max(minimum, min(maxStart, nominal)) }

        let step = 4
        let lower = max(minimum, max(0, nominal - seek))
        let upper = min(maxStart, nominal + seek)
        guard lower <= upper else { return max(minimum, min(maxStart, nominal)) }
        var bestStart = max(lower, min(upper, nominal))
        var bestScore = -Float.greatestFiniteMagnitude
        var candidate = lower
        while candidate <= upper {
            var dot: Float = 0
            vDSP_dotpr(left + candidate, 1, left + templateStart, 1, &dot, vDSP_Length(length))
            var energy: Float = 0
            vDSP_dotpr(left + candidate, 1, left + candidate, 1, &energy, vDSP_Length(length))
            if right != left {
                var rightDot: Float = 0
                var rightEnergy: Float = 0
                vDSP_dotpr(right + candidate, 1, right + templateStart, 1, &rightDot, vDSP_Length(length))
                vDSP_dotpr(right + candidate, 1, right + candidate, 1, &rightEnergy, vDSP_Length(length))
                dot += rightDot
                energy += rightEnergy
            }
            let score = dot / max((energy * templateEnergy).squareRoot(), 1e-9)
            if score > bestScore {
                bestScore = score
                bestStart = candidate
            }
            candidate += step
        }
        return bestStart
    }

    private static func resample(_ input: SampleBuffer, to outputCount: Int) -> SampleBuffer {
        guard outputCount > 0, input.frameCount > 0 else {
            return SampleBuffer(frameCount: 0, sampleRate: input.sampleRate,
                                channelCount: input.channelCount) { _, _ in }
        }
        let inCount = input.frameCount
        let lastIndex = inCount - 1
        let isStereo = input.channelCount == 2
        let srcL = input.left
        let srcR = input.right
        return SampleBuffer(frameCount: outputCount, sampleRate: input.sampleRate,
                            channelCount: input.channelCount) { destinationL, destinationR in
            if inCount == 1 {
                let l0 = srcL[0]
                let r0 = srcR[0]
                for index in 0..<outputCount {
                    destinationL[index] = l0
                    if isStereo { destinationR[index] = r0 }
                }
                return
            }
            let step = Double(inCount) / Double(outputCount)
            let maxPos = Double(lastIndex)
            for index in 0..<outputCount {
                let position = min(Double(index) * step, maxPos)
                let i0 = Int(position)
                let i1 = min(i0 + 1, lastIndex)
                let frac = Float(position - Double(i0))
                let l0 = srcL[i0]
                destinationL[index] = l0 + (srcL[i1] - l0) * frac
                if isStereo {
                    let r0 = srcR[i0]
                    destinationR[index] = r0 + (srcR[i1] - r0) * frac
                }
            }
        }
    }

    private static func firstTransient(_ buffer: SampleBuffer, range: Range<Int>) -> Int {
        let count = range.count
        guard count > 0 else { return 0 }
        let sampleRate = buffer.sampleRate
        let blockSize = max(1, Int((sampleRate * 0.001).rounded()))
        let blockCount = (count + blockSize - 1) / blockSize
        var peaks = [Float](repeating: 0, count: blockCount)
        let left = buffer.left + range.lowerBound
        let right = buffer.right + range.lowerBound
        peaks.withUnsafeMutableBufferPointer { stored in
            for block in 0..<blockCount {
                let start = block * blockSize
                let length = min(blockSize, count - start)
                var leftPeak: Float = 0
                var rightPeak: Float = 0
                vDSP_maxmgv(left + start, 1, &leftPeak, vDSP_Length(length))
                vDSP_maxmgv(right + start, 1, &rightPeak, vDSP_Length(length))
                stored[block] = max(leftPeak, rightPeak)
            }
        }
        let globalPeak = peaks.max() ?? 0
        guard globalPeak > 1e-5 else { return 0 }
        if peaks[0] >= globalPeak * 0.08 { return 0 }

        for block in 1..<blockCount {
            let baseline = peaks[max(0, block - 3)..<block].max() ?? 0
            if peaks[block] > max(baseline * 2.2 + 1e-5, globalPeak * 0.05) {
                let searchStart = max(0, (block - 1) * blockSize)
                let searchEnd = min(count, block * blockSize + blockSize)
                let threshold = baseline + 0.12 * (peaks[block] - baseline)
                for frame in searchStart..<searchEnd {
                    if max(abs(left[frame]), abs(right[frame])) >= threshold {
                        return frame
                    }
                }
                return (block * blockSize)
            }
        }
        return 0
    }

    private static func peak(_ pointer: UnsafePointer<Float>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var value: Float = 0
        vDSP_maxmgv(pointer, 1, &value, vDSP_Length(count))
        return value
    }
}
