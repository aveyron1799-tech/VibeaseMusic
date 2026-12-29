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
    private let levels: [[WaveBin]]

    private init(buffer: SampleBuffer, levels: [[WaveBin]]) {
        self.buffer = buffer
        self.levels = levels
    }

    static let empty = WaveformPyramid(buffer: SampleBuffer(frameCount: 0, sampleRate: 48_000, channelCount: 1) { _, _ in },
                                       levels: [[]])

    public static func build(_ buffer: SampleBuffer) async -> WaveformPyramid {
        let count = (buffer.frameCount + baseFrames - 1) / baseFrames
        var base = [WaveBin](repeating: WaveBin(), count: count)
        // One-pole crossovers are plenty for colour: about 200 Hz and 2.5 kHz.
        let lowCoefficient = Float(1 - exp(-2 * Double.pi * 200 / buffer.sampleRate))
        let highCoefficient = Float(1 - exp(-2 * Double.pi * 2500 / buffer.sampleRate))
        var lowState: Float = 0
        var midState: Float = 0
        let left = buffer.left, right = buffer.right
        base.withUnsafeMutableBufferPointer { bins in
            for index in 0..<count {
                let start = index * baseFrames
                let end = Swift.min(start + baseFrames, buffer.frameCount)
                var bin = WaveBin(min: .greatestFiniteMagnitude, max: -.greatestFiniteMagnitude)
                for frame in start..<end {
                    let l = left[frame], r = right[frame]
                    bin.min = Swift.min(bin.min, Swift.min(l, r))
                    bin.max = Swift.max(bin.max, Swift.max(l, r))
                    let mono = (l + r) * 0.5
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
                bins[index] = bin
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
        let framesPerColumn = (range.upperBound - range.lowerBound) / Double(count)
        guard framesPerColumn > 0, buffer.frameCount > 0 else { return Array(repeating: WaveBin(), count: count) }
        var level = 0
        var size = Self.baseFrames
        while level + 1 < levels.count, Double(size * Self.reduction) <= framesPerColumn {
            level += 1
            size *= Self.reduction
        }
        let source = levels[level]
        let readsSamples = framesPerColumn < Double(Self.baseFrames)
        return (0..<count).map { column in
            let start = range.lowerBound + Double(column) * framesPerColumn
            let end = start + framesPerColumn
            guard end > 0, start < Double(buffer.frameCount) else { return WaveBin() }
            let first = Swift.max(Int(start) / size, 0)
            let last = Swift.min(Swift.max(Int((end / Double(size)).rounded(.up)), first + 1), source.count)
            guard first < last else { return WaveBin() }
            var bin = Self.merge(source[first..<last])
            bin.rms = bin.rms.squareRoot()
            bin.low = Swift.min(bin.low.squareRoot(), 1)
            bin.mid = Swift.min(bin.mid.squareRoot(), 1)
            bin.high = Swift.min(bin.high.squareRoot(), 1)
            if readsSamples {
                let from = Swift.min(Swift.max(Int(start), 0), buffer.frameCount - 1)
                // Include the next sample so neighbouring columns always join up.
                let to = Swift.min(Swift.max(Int(end.rounded(.up)), from + 1), buffer.frameCount - 1)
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
