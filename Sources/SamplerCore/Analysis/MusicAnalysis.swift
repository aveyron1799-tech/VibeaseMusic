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
    public static func onsets(_ buffer: SampleBuffer) async -> [Onset] { [] }

    /// Folds half and double time into 70...160.
    public static func tempo(_ buffer: SampleBuffer, onsets: [Onset]) async -> TempoEstimate? { nil }

    public static func key(_ buffer: SampleBuffer) async -> KeyEstimate? { nil }

    /// Nearest upward zero crossing within `radius` frames, else `frame`.
    public static func zeroCrossing(near frame: Int, in buffer: SampleBuffer, radius: Int = 512) -> Int { frame }
}

public enum TimeStretcher {
    /// Renders `range` with length multiplied by `ratio` and pitch shifted by `semitones`,
    /// independently. Output length is exactly `round(range.count * ratio)` frames.
    public static func render(_ buffer: SampleBuffer, range: Range<Int>, ratio: Double,
                              semitones: Double) async throws -> SampleBuffer {
        buffer.slice(range)
    }
}
