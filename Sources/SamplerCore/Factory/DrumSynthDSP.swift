import Accelerate
import Foundation

enum DrumFlavor {
    case modern
    case dusty
}

struct DrumNoise {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func next() -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        let top = Int32(truncatingIfNeeded: value >> 40)
        return Float(top - 0x80_0000) / Float(0x80_0000)
    }
}

enum DrumDSP {
    static let targetPeak: Float = 0.707_945_8

    static func frameCount(_ seconds: Double, _ sampleRate: Double) -> Int {
        max(1, Int((seconds * sampleRate).rounded()))
    }

    static func zeros(_ count: Int) -> [Float] {
        [Float](repeating: 0, count: count)
    }

    static func time(_ count: Int, _ sampleRate: Double) -> [Float] {
        var result = [Float](repeating: 0, count: count)
        var start: Float = 0
        var step = Float(1 / sampleRate)
        vDSP_vramp(&start, &step, &result, 1, vDSP_Length(count))
        return result
    }

    static func vectorExp(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        var result = [Float](repeating: 0, count: values.count)
        var count = Int32(values.count)
        values.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                vvexpf(output.baseAddress!, input.baseAddress!, &count)
            }
        }
        return result
    }

    static func vectorSin(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        var result = [Float](repeating: 0, count: values.count)
        var count = Int32(values.count)
        values.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                vvsinf(output.baseAddress!, input.baseAddress!, &count)
            }
        }
        return result
    }

    static func vectorTanh(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        var result = [Float](repeating: 0, count: values.count)
        var count = Int32(values.count)
        values.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                vvtanhf(output.baseAddress!, input.baseAddress!, &count)
            }
        }
        return result
    }

    static func scale(_ values: inout [Float], by factor: Float) {
        guard !values.isEmpty else { return }
        var scalar = factor
        vDSP_vsmul(values, 1, &scalar, &values, 1, vDSP_Length(values.count))
    }

    static func addScalar(_ values: inout [Float], _ amount: Float) {
        guard !values.isEmpty else { return }
        var scalar = amount
        vDSP_vsadd(values, 1, &scalar, &values, 1, vDSP_Length(values.count))
    }

    static func add(_ other: [Float], to values: inout [Float]) {
        guard !other.isEmpty else { return }
        vDSP_vadd(values, 1, other, 1, &values, 1, vDSP_Length(other.count))
    }

    static func addScaled(_ other: [Float], to values: inout [Float], gain: Float) {
        guard !other.isEmpty, gain != 0 else { return }
        var scalar = gain
        other.withUnsafeBufferPointer { source in
            values.withUnsafeMutableBufferPointer { destination in
                vDSP_vsma(
                    source.baseAddress!, 1, &scalar,
                    destination.baseAddress!, 1, destination.baseAddress!, 1,
                    vDSP_Length(other.count)
                )
            }
        }
    }

    static func multiply(_ lhs: [Float], _ rhs: [Float]) -> [Float] {
        guard !lhs.isEmpty else { return [] }
        var result = lhs
        vDSP_vmul(lhs, 1, rhs, 1, &result, 1, vDSP_Length(lhs.count))
        return result
    }

    static func sum(_ parts: [(values: [Float], gain: Float)], count: Int) -> [Float] {
        var result = zeros(count)
        for part in parts {
            addScaled(part.values, to: &result, gain: part.gain)
        }
        return result
    }

    static func noise(_ count: Int, seed: UInt64) -> [Float] {
        var result = zeros(count)
        var generator = DrumNoise(seed: seed)
        result.withUnsafeMutableBufferPointer { buffer in
            let pointer = buffer.baseAddress!
            for index in 0..<count {
                pointer[index] = generator.next()
            }
        }
        return result
    }

    static func decayEnvelope(_ count: Int, sampleRate: Double, rate: Double) -> [Float] {
        let t = time(count, sampleRate)
        let exponent = scaled(t, by: Float(-rate))
        return vectorExp(exponent)
    }

    static func attackDecayEnvelope(_ count: Int, sampleRate: Double,
                                    attackSeconds: Double, decayRate: Double) -> [Float] {
        var envelope = decayEnvelope(count, sampleRate: sampleRate, rate: decayRate)
        let attackFrames = min(count, max(1, Int((attackSeconds * sampleRate).rounded())))
        envelope.withUnsafeMutableBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            if attackFrames > 1 {
                let divisor = Float(attackFrames - 1)
                for frame in 0..<attackFrames {
                    base[frame] *= Float(frame) / divisor
                }
            } else {
                base[0] = 0
            }
        }
        return envelope
    }

    static func burstEnvelope(_ count: Int, sampleRate: Double,
                              onsets: [(time: Double, gain: Float, decayRate: Double)],
                              attackMs: Double) -> [Float] {
        var result = zeros(count)
        let attackFrames = max(1, Int((attackMs * 0.001 * sampleRate).rounded()))
        for burst in onsets {
            let onset = min(count, max(0, Int((burst.time * sampleRate).rounded())))
            let remaining = count - onset
            guard remaining > 0 else { continue }
            var envelope = decayEnvelope(remaining, sampleRate: sampleRate, rate: burst.decayRate)
            let rampFrames = min(remaining, attackFrames)
            envelope.withUnsafeMutableBufferPointer { pointer in
                guard let base = pointer.baseAddress else { return }
                if rampFrames > 1 {
                    let divisor = Float(rampFrames - 1)
                    for frame in 0..<rampFrames {
                        base[frame] *= Float(frame) / divisor
                    }
                } else {
                    base[0] = 0
                }
            }
            var gain = burst.gain
            envelope.withUnsafeBufferPointer { source in
                result.withUnsafeMutableBufferPointer { destination in
                    vDSP_vsma(
                        source.baseAddress!, 1, &gain,
                        destination.baseAddress! + onset, 1, destination.baseAddress! + onset, 1,
                        vDSP_Length(remaining)
                    )
                }
            }
        }
        return result
    }

    static func sweepPhase(_ count: Int, sampleRate: Double,
                           startFrequency: Double, endFrequency: Double,
                           sweepRate: Double, phaseOffset: Double = 0) -> [Float] {
        let t = time(count, sampleRate)
        if sweepRate <= 0 || abs(startFrequency - endFrequency) < 1e-9 {
            var phase = scaled(t, by: Float(endFrequency))
            if phaseOffset != 0 {
                addScalar(&phase, Float(phaseOffset))
            }
            return phase
        }
        let exponent = scaled(t, by: Float(-sweepRate))
        let decay = vectorExp(exponent)
        var tail = scaled(decay, by: -1)
        addScalar(&tail, 1)
        scale(&tail, by: Float((startFrequency - endFrequency) / sweepRate))
        var phase = scaled(t, by: Float(endFrequency))
        add(tail, to: &phase)
        if phaseOffset != 0 {
            addScalar(&phase, Float(phaseOffset))
        }
        return phase
    }

    static func sweepSine(_ count: Int, sampleRate: Double,
                          startFrequency: Double, endFrequency: Double,
                          sweepRate: Double, phaseOffset: Double = 0) -> [Float] {
        let phase = sweepPhase(count, sampleRate: sampleRate,
                               startFrequency: startFrequency,
                               endFrequency: endFrequency,
                               sweepRate: sweepRate,
                               phaseOffset: phaseOffset)
        return vectorSin(scaled(phase, by: Float(2 * Double.pi)))
    }

    static func sine(_ count: Int, sampleRate: Double,
                     frequency: Double, phaseOffset: Double = 0) -> [Float] {
        let t = time(count, sampleRate)
        var radians = scaled(t, by: Float(2 * Double.pi * frequency))
        if phaseOffset != 0 {
            addScalar(&radians, Float(phaseOffset))
        }
        return vectorSin(radians)
    }

    static func square(_ count: Int, sampleRate: Double,
                       frequency: Double, drive: Float = 6) -> [Float] {
        var value = sine(count, sampleRate: sampleRate, frequency: frequency)
        scale(&value, by: drive)
        return vectorTanh(value)
    }

    static func fm(_ count: Int, sampleRate: Double,
                   carrierStart: Double, carrierEnd: Double, sweepRate: Double,
                   ratio: Double, index: Double, indexDecay: Double) -> [Float] {
        let carrier = sweepPhase(count, sampleRate: sampleRate,
                                 startFrequency: carrierStart, endFrequency: carrierEnd,
                                 sweepRate: sweepRate)
        let modulatorPhase = scaled(carrier, by: Float(2 * Double.pi * ratio))
        var modulator = vectorSin(modulatorPhase)
        if indexDecay > 0 {
            let indexEnvelope = vectorExp(scaled(time(count, sampleRate), by: Float(-indexDecay)))
            modulator = multiply(modulator, scaled(indexEnvelope, by: Float(index)))
        } else {
            scale(&modulator, by: Float(index))
        }
        var radians = scaled(carrier, by: Float(2 * Double.pi))
        add(modulator, to: &radians)
        return vectorSin(radians)
    }

    static func scaled(_ values: [Float], by factor: Float) -> [Float] {
        var result = values
        scale(&result, by: factor)
        return result
    }

    static func softClip(_ values: [Float], drive: Float) -> [Float] {
        var scaled = scaled(values, by: drive)
        scaled = vectorTanh(scaled)
        return scaled
    }

    static func highPass(_ values: [Float], sampleRate: Double,
                         cutoff: Double, q: Double = 0.707_106_78) -> [Float] {
        biquad(values, coefficients: highPassCoefficients(sampleRate: sampleRate, cutoff: cutoff, q: q))
    }

    static func lowPass(_ values: [Float], sampleRate: Double,
                        cutoff: Double, q: Double = 0.707_106_78) -> [Float] {
        biquad(values, coefficients: lowPassCoefficients(sampleRate: sampleRate, cutoff: cutoff, q: q))
    }

    static func bandPass(_ values: [Float], sampleRate: Double,
                         center: Double, q: Double) -> [Float] {
        biquad(values, coefficients: bandPassCoefficients(sampleRate: sampleRate, center: center, q: q))
    }

    private static func biquad(_ values: [Float], coefficients: [Float]) -> [Float] {
        let count = values.count
        guard count > 1 else { return values }
        var input = zeros(count + 2)
        var output = zeros(count + 2)
        input.withUnsafeMutableBufferPointer { destination in
            values.withUnsafeBufferPointer { source in
                destination.baseAddress!.advanced(by: 2)
                    .update(from: source.baseAddress!, count: count)
            }
        }
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                vDSP_deq22(
                    source.baseAddress!, 1, coefficients,
                    destination.baseAddress!, 1, vDSP_Length(count)
                )
            }
        }
        return Array(output[2...])
    }

    private static func bandPassCoefficients(sampleRate: Double, center: Double, q: Double) -> [Float] {
        let frequency = min(max(center, 10), sampleRate * 0.45)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * max(q, 0.05))
        let cosW0 = cos(w0)
        let a0 = 1 + alpha
        let b0 = alpha / a0
        let b2 = -alpha / a0
        let a1 = -2 * cosW0 / a0
        let a2 = (1 - alpha) / a0
        return [Float(b0), 0, Float(b2), Float(a1), Float(a2)]
    }

    private static func highPassCoefficients(sampleRate: Double, cutoff: Double, q: Double) -> [Float] {
        let frequency = min(max(cutoff, 5), sampleRate * 0.45)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * max(q, 0.05))
        let cosW0 = cos(w0)
        let a0 = 1 + alpha
        let b0 = (1 + cosW0) / 2 / a0
        let b1 = -(1 + cosW0) / a0
        let a1 = -2 * cosW0 / a0
        let a2 = (1 - alpha) / a0
        return [Float(b0), Float(b1), Float(b0), Float(a1), Float(a2)]
    }

    private static func lowPassCoefficients(sampleRate: Double, cutoff: Double, q: Double) -> [Float] {
        let frequency = min(max(cutoff, 5), sampleRate * 0.45)
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * max(q, 0.05))
        let cosW0 = cos(w0)
        let a0 = 1 + alpha
        let b0 = (1 - cosW0) / 2 / a0
        let b1 = (1 - cosW0) / a0
        let a1 = -2 * cosW0 / a0
        let a2 = (1 - alpha) / a0
        return [Float(b0), Float(b1), Float(b0), Float(a1), Float(a2)]
    }

    static func removeDC(_ values: inout [Float]) {
        guard !values.isEmpty else { return }
        var mean: Float = 0
        vDSP_meanv(values, 1, &mean, vDSP_Length(values.count))
        addScalar(&values, -mean)
    }

    static func normalize(_ values: inout [Float], toPeak target: Float) {
        guard !values.isEmpty else { return }
        var peak: Float = 0
        vDSP_maxmgv(values, 1, &peak, vDSP_Length(values.count))
        guard peak > 1e-7 else { return }
        scale(&values, by: target / peak)
    }

    static func quantize12Bit(_ values: inout [Float]) {
        guard !values.isEmpty else { return }
        let steps: Float = 2047
        scale(&values, by: steps)
        var result = values
        var count = Int32(values.count)
        values.withUnsafeBufferPointer { input in
            result.withUnsafeMutableBufferPointer { output in
                vvintf(output.baseAddress!, input.baseAddress!, &count)
            }
        }
        scale(&result, by: 1 / steps)
        values = result
    }

    static func sampleAndHold(_ values: inout [Float], factor: Int) {
        guard factor > 1, values.count > 1 else { return }
        let count = values.count
        values.withUnsafeMutableBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            var start = 0
            while start < count {
                let held = base[start]
                let end = min(start + factor, count)
                var fill = start + 1
                while fill < end {
                    base[fill] = held
                    fill += 1
                }
                start += factor
            }
        }
    }

    static func finish(_ channels: [[Float]], sampleRate: Double, flavor: DrumFlavor,
                       fadeInMs: Double = 0.3, fadeOutMs: Double = 18,
                       dustyLowPass: Double = 6_500, dustyDrive: Float = 1.35) -> SampleBuffer {
        guard let count = channels.first?.count, count > 0 else {
            return SampleBuffer(frameCount: 0, sampleRate: sampleRate, channelCount: 1) { _, _ in }
        }
        var processed = channels.map { channel -> [Float] in
            var copy = channel
            removeDC(&copy)
            if flavor == .dusty {
                copy = softClip(copy, drive: dustyDrive)
                copy = highPass(copy, sampleRate: sampleRate, cutoff: 32)
                sampleAndHold(&copy, factor: 2)
                copy = lowPass(copy, sampleRate: sampleRate,
                               cutoff: min(dustyLowPass, sampleRate * 0.24))
                removeDC(&copy)
            }
            applyFades(&copy, sampleRate: sampleRate, fadeInMs: fadeInMs, fadeOutMs: fadeOutMs)
            return copy
        }

        var sharedPeak: Float = 0
        for channel in processed {
            var peak: Float = 0
            vDSP_maxmgv(channel, 1, &peak, vDSP_Length(count))
            sharedPeak = max(sharedPeak, peak)
        }
        let gain = sharedPeak > 1e-7 ? targetPeak / sharedPeak : 1
        for index in processed.indices {
            scale(&processed[index], by: gain)
            if flavor == .dusty {
                quantize12Bit(&processed[index])
            }
        }

        let keep = trimmedFrameCount(processed)
        if !processed.isEmpty, keep < count {
            processed = processed.map { Array($0.prefix(keep)) }
        }
        let fadeFrames = min(keep, 32)
        if fadeFrames > 1 {
            let divisor = Float(fadeFrames - 1)
            for index in processed.indices {
                processed[index].withUnsafeMutableBufferPointer { pointer in
                    guard let base = pointer.baseAddress else { return }
                    for offset in 0..<fadeFrames {
                        let position = keep - fadeFrames + offset
                        base[position] *= 1 - Float(offset) / divisor
                    }
                    base[keep - 1] = 0
                }
            }
        }

        return SampleBuffer(frameCount: keep, sampleRate: sampleRate,
                            channelCount: processed.count) { left, right in
            processed[0].withUnsafeBufferPointer { source in
                left.update(from: source.baseAddress!, count: keep)
            }
            if processed.count > 1 {
                processed[1].withUnsafeBufferPointer { source in
                    right.update(from: source.baseAddress!, count: keep)
                }
            }
        }
    }

    private static func applyFades(_ values: inout [Float], sampleRate: Double,
                                   fadeInMs: Double, fadeOutMs: Double) {
        let count = values.count
        let fadeIn = min(count, max(1, Int((fadeInMs * 0.001 * sampleRate).rounded())))
        let fadeOut = min(count, max(1, Int((fadeOutMs * 0.001 * sampleRate).rounded())))
        values.withUnsafeMutableBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            if fadeIn > 1 {
                let divisor = Float(fadeIn - 1)
                for frame in 0..<fadeIn {
                    base[frame] *= Float(frame) / divisor
                }
            } else {
                base[0] = 0
            }
            if fadeOut > 1 {
                let divisor = Float(fadeOut - 1)
                for offset in 0..<fadeOut {
                    base[count - fadeOut + offset] *= 1 - Float(offset) / divisor
                }
            } else {
                base[count - 1] = 0
            }
            base[count - 1] = 0
        }
    }

    private static func trimmedFrameCount(_ channels: [[Float]]) -> Int {
        guard let count = channels.first?.count, count > 0 else { return 0 }
        let threshold: Float = 2e-4
        var blockEnd = count
        var lastActive = -1
        while blockEnd > 0, lastActive < 0 {
            let blockStart = max(0, blockEnd - 256)
            var peak: Float = 0
            for channel in channels {
                channel.withUnsafeBufferPointer { pointer in
                    var localPeak: Float = 0
                    vDSP_maxmgv(pointer.baseAddress! + blockStart, 1, &localPeak,
                                vDSP_Length(blockEnd - blockStart))
                    peak = max(peak, localPeak)
                }
            }
            if peak > threshold {
                var frame = blockEnd - 1
                while frame >= blockStart {
                    var magnitude: Float = 0
                    for channel in channels {
                        magnitude = max(magnitude, abs(channel[frame]))
                    }
                    if magnitude > threshold {
                        lastActive = frame
                        break
                    }
                    frame -= 1
                }
            }
            blockEnd = blockStart
        }
        guard lastActive >= 0 else { return min(count, 64) }
        return min(count, max(lastActive + 1 + 16, 64))
    }
}

extension DrumDSP {
    static func metalBank(_ count: Int, sampleRate: Double,
                          frequencies: [Double], seed: UInt64, fmIndex: Double = 2.4) -> [Float] {
        var result = zeros(count)
        let ratios = [1.414, 1.732, 2.236, 2.646, 3.162, 3.606, 4.123, 4.669]
        let harmonics: [Double] = [1, 3, 5]
        for (index, frequency) in frequencies.enumerated() where frequency < sampleRate * 0.45 {
            let offset = Double((index * 37) % 100) / 100
            let jitter = (Double((seed ^ (UInt64(index) &* 0x9E37)) & 0xFF) / 255.0 - 0.5) * 0.014
            let fundamental = frequency * (1 + jitter)
            let clipped = square(count, sampleRate: sampleRate, frequency: fundamental, drive: 4)
            addScaled(clipped, to: &result, gain: 0.16)
            for harmonic in harmonics {
                let partialFrequency = fundamental * harmonic
                guard partialFrequency < sampleRate * 0.46 else { continue }
                let partial = sine(count, sampleRate: sampleRate, frequency: partialFrequency,
                                   phaseOffset: offset * harmonic + Double(index) * 0.37)
                addScaled(partial, to: &result, gain: Float(0.46 / harmonic))
            }
            let ratio = ratios[index % ratios.count]
            let modulated = fm(count, sampleRate: sampleRate,
                               carrierStart: frequency * 1.008, carrierEnd: frequency,
                               sweepRate: 12, ratio: ratio, index: fmIndex, indexDecay: 9)
            addScaled(modulated, to: &result, gain: 0.34)
        }
        return result
    }
}
