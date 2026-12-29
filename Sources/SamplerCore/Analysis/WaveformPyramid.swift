import Accelerate
import Foundation

/// One drawable column. Band values are 0...1 energies used to colour the waveform:
/// kicks read low, vocals mid, hats high.
public struct WaveBin: Sendable, Hashable {
    public var min: Float
    public var max: Float
    public var rms: Float
    public var low: Float
    public var mid: Float
    public var high: Float

    public init(min: Float = 0, max: Float = 0, rms: Float = 0, low: Float = 0, mid: Float = 0, high: Float = 0) {
        self.min = min
        self.max = max
        self.rms = rms
        self.low = low
        self.mid = mid
        self.high = high
    }
}

/// Multi-resolution overview of a buffer. Building is off-main; reading is immutable and
/// safe from any thread.
public final class WaveformPyramid: @unchecked Sendable {
    public let buffer: SampleBuffer
    static let baseFrames = 64
    static let reduction = 4

    /// `levels[n]` has one bin per `baseFrames * reduction^n` frames. Bands are stored as mean squares
    /// so coarser levels can be averaged.
    let levels: [[WaveBin]]

    private init(buffer: SampleBuffer, levels: [[WaveBin]]) {
        self.buffer = buffer
        self.levels = levels
    }

    static let empty = WaveformPyramid(buffer: SampleBuffer(frameCount: 0, sampleRate: 48_000, channelCount: 1) { _, _ in },
                                       levels: [[]])

    public static func build(_ buffer: SampleBuffer) async -> WaveformPyramid {
        let count = (buffer.frameCount + baseFrames - 1) / baseFrames
        var base = [WaveBin](repeating: WaveBin(), count: count)
        guard buffer.frameCount > 0, buffer.sampleRate.isFinite, buffer.sampleRate > 0 else {
            return WaveformPyramid(buffer: buffer, levels: [base])
        }
        // One-pole crossovers are plenty for colour: about 200 Hz and 2.5 kHz.
        let lowCoefficient = Float(1 - exp(-2 * Double.pi * 200 / buffer.sampleRate))
        let highCoefficient = Float(1 - exp(-2 * Double.pi * 2500 / buffer.sampleRate))
        let frames = buffer.frameCount
        let padded = frames + 2
        let lowFilter: [Float] = [lowCoefficient, 0, 0, -(1 - lowCoefficient), 0]
        let highFilter: [Float] = [highCoefficient, 0, 0, -(1 - highCoefficient), 0]

        var mono = [Float](repeating: 0, count: padded)
        var low = [Float](repeating: 0, count: padded)
        var highState = [Float](repeating: 0, count: padded)
        var mid = [Float](repeating: 0, count: padded)
        var high = [Float](repeating: 0, count: padded)

        var half: Float = 0.5
        mono.withUnsafeMutableBufferPointer { output in
            let start = output.baseAddress!.advanced(by: 2)
            vDSP_vadd(buffer.left, 1, buffer.right, 1, start, 1, vDSP_Length(frames))
            vDSP_vsmul(start, 1, &half, start, 1, vDSP_Length(frames))
        }
        if Task.isCancelled { return WaveformPyramid(buffer: buffer, levels: [base]) }

        mono.withUnsafeBufferPointer { input in
            low.withUnsafeMutableBufferPointer { output in
                vDSP_deq22(input.baseAddress!, 1, lowFilter, output.baseAddress!, 1, vDSP_Length(frames))
            }
        }
        mono.withUnsafeBufferPointer { input in
            highState.withUnsafeMutableBufferPointer { output in
                vDSP_deq22(input.baseAddress!, 1, highFilter, output.baseAddress!, 1, vDSP_Length(frames))
            }
        }
        if Task.isCancelled { return WaveformPyramid(buffer: buffer, levels: [base]) }

        mono.withUnsafeBufferPointer { monoBuffer in
            low.withUnsafeBufferPointer { lowBuffer in
                highState.withUnsafeBufferPointer { highStateBuffer in
                    mid.withUnsafeMutableBufferPointer { midBuffer in
                        high.withUnsafeMutableBufferPointer { highBuffer in
                            let monoStart = monoBuffer.baseAddress! + 2
                            let lowStart = lowBuffer.baseAddress! + 2
                            let highStateStart = highStateBuffer.baseAddress! + 2
                            let midStart = midBuffer.baseAddress! + 2
                            let highStart = highBuffer.baseAddress! + 2
                            let length = vDSP_Length(frames)
                            vDSP_vsub(highStateStart, 1, lowStart, 1, midStart, 1, length)
                            vDSP_vsub(highStateStart, 1, monoStart, 1, highStart, 1, length)

                            let left = buffer.left
                            let right = buffer.right
                            base.withUnsafeMutableBufferPointer { bins in
                                for index in 0..<count {
                                    if index & 0x3FF == 0, Task.isCancelled { return }
                                    let start = index * baseFrames
                                    let length = Swift.min(baseFrames, frames - start)
                                    let vectorLength = vDSP_Length(length)
                                    let offset = start

                                    var leftMin: Float = 0
                                    var rightMin: Float = 0
                                    var leftMax: Float = 0
                                    var rightMax: Float = 0
                                    vDSP_minv(left + offset, 1, &leftMin, vectorLength)
                                    vDSP_minv(right + offset, 1, &rightMin, vectorLength)
                                    vDSP_maxv(left + offset, 1, &leftMax, vectorLength)
                                    vDSP_maxv(right + offset, 1, &rightMax, vectorLength)

                                    var rmsSum: Float = 0
                                    var lowSum: Float = 0
                                    var midSum: Float = 0
                                    var highSum: Float = 0
                                    vDSP_dotpr(monoStart + offset, 1, monoStart + offset, 1, &rmsSum, vectorLength)
                                    vDSP_dotpr(lowStart + offset, 1, lowStart + offset, 1, &lowSum, vectorLength)
                                    vDSP_dotpr(midStart + offset, 1, midStart + offset, 1, &midSum, vectorLength)
                                    vDSP_dotpr(highStart + offset, 1, highStart + offset, 1, &highSum, vectorLength)

                                    let scale = 1 / Float(length)
                                    bins[index] = WaveBin(
                                        min: Swift.min(leftMin, rightMin),
                                        max: Swift.max(leftMax, rightMax),
                                        rms: rmsSum * scale,
                                        low: lowSum * scale,
                                        mid: midSum * scale,
                                        high: highSum * scale
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }
        var levels = [base]
        while let last = levels.last, last.count > 256 {
            levels.append(stride(from: 0, to: last.count, by: reduction).map { start in
                merge(last[start..<Swift.min(start + reduction, last.count)])
            })
        }
        return WaveformPyramid(buffer: buffer, levels: levels)
    }

    private static func merge(_ bins: ArraySlice<WaveBin>) -> WaveBin {
        guard var result = bins.first else { return WaveBin() }
        for bin in bins.dropFirst() {
            result.min = Swift.min(result.min, bin.min)
            result.max = Swift.max(result.max, bin.max)
            result.rms += bin.rms
            result.low += bin.low
            result.mid += bin.mid
            result.high += bin.high
        }
        let scale = 1 / Float(bins.count)
        result.rms *= scale
        result.low *= scale
        result.mid *= scale
        result.high *= scale
        return result
    }

    /// Exactly `count` bins across `range` (in frames, may extend past the audio; outside is
    /// silent). Picks the coarsest level that still resolves a column; below the base level it
    /// reads samples directly for shape and the base level for colour.
    public func bins(in range: Range<Double>, count: Int) -> [WaveBin] {
        guard count > 0 else { return [] }
        guard range.lowerBound.isFinite, range.upperBound.isFinite else {
            return Array(repeating: WaveBin(), count: count)
        }
        let framesPerColumn = (range.upperBound - range.lowerBound) / Double(count)
        guard framesPerColumn.isFinite, framesPerColumn > 0, buffer.frameCount > 0 else {
            return Array(repeating: WaveBin(), count: count)
        }
        var level = 0
        var size = Self.baseFrames
        while level + 1 < levels.count, Double(size * Self.reduction) <= framesPerColumn {
            level += 1
            size *= Self.reduction
        }
        let source = levels[level]
        let readsSamples = framesPerColumn < Double(Self.baseFrames)
        let maxFrameDouble = Double(buffer.frameCount)
        return (0..<count).map { column in
            let start = range.lowerBound + Double(column) * framesPerColumn
            let end = start + framesPerColumn
            guard end > 0, start < maxFrameDouble else { return WaveBin() }
            let clampedStart = Swift.max(0, Swift.min(start, maxFrameDouble))
            let clampedEnd = Swift.max(clampedStart, Swift.min(end, maxFrameDouble))
            let first = Swift.max(Int(clampedStart) / size, 0)
            let last = Swift.min(Swift.max(Int((clampedEnd / Double(size)).rounded(.up)), first + 1), source.count)
            guard first < last else { return WaveBin() }
            var bin = Self.merge(source[first..<last])
            bin.rms = bin.rms.squareRoot()
            bin.low = Swift.min(bin.low.squareRoot(), 1)
            bin.mid = Swift.min(bin.mid.squareRoot(), 1)
            bin.high = Swift.min(bin.high.squareRoot(), 1)
            if readsSamples {
                let from = Swift.min(Swift.max(Int(clampedStart), 0), buffer.frameCount - 1)
                // Include the next sample so neighbouring columns always join up.
                let to = Swift.min(Swift.max(Int(clampedEnd.rounded(.up)), from + 1), buffer.frameCount - 1)
                var low = Float.greatestFiniteMagnitude, high = -Float.greatestFiniteMagnitude
                for frame in from...Swift.max(from, to) {
                    let mono = (buffer.left[frame] + buffer.right[frame]) * 0.5
                    low = Swift.min(low, mono)
                    high = Swift.max(high, mono)
                }
                bin.min = low
                bin.max = high
            }
            return bin
        }
    }

    /// Peak per bucket, 0...1 absolute, for `SampleAsset.overview`.
    public func overview(in range: Range<Int>, count: Int) -> [Float] {
        bins(in: Double(range.lowerBound)..<Double(range.upperBound), count: count)
            .map { Swift.min(Swift.max(abs($0.min), abs($0.max)), 1) }
    }
}
