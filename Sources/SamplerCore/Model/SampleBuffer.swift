import Foundation

/// Immutable deinterleaved float audio shared between analysis, UI and the audio kernel.
/// Memory stays valid for the lifetime of the object; the engine retains it while a voice
/// may still read from it.
public final class SampleBuffer: @unchecked Sendable {
    public let frameCount: Int
    public let sampleRate: Double
    public let channelCount: Int
    public let left: UnsafePointer<Float>
    /// Equal to `left` for mono audio.
    public let right: UnsafePointer<Float>

    private let storage: UnsafeMutablePointer<Float>

    /// `fill` receives zeroed left and right storage. For mono both pointers are the same.
    public init(frameCount: Int, sampleRate: Double, channelCount: Int,
                fill: (UnsafeMutablePointer<Float>, UnsafeMutablePointer<Float>) throws -> Void) rethrows {
        let frames = max(frameCount, 0)
        let channels = channelCount >= 2 ? 2 : 1
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: max(frames * channels, 1))
        storage.initialize(repeating: 0, count: max(frames * channels, 1))
        let rightStart = channels == 2 ? storage + frames : storage
        do {
            try fill(storage, rightStart)
        } catch {
            storage.deallocate()
            throw error
        }
        self.storage = storage
        self.frameCount = frames
        self.sampleRate = sampleRate
        self.channelCount = channels
        left = UnsafePointer(storage)
        right = UnsafePointer(rightStart)
    }

    deinit { storage.deallocate() }

    public var duration: TimeInterval { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }

    /// Copies a clamped frame range.
    public func slice(_ range: Range<Int>) -> SampleBuffer {
        let clamped = range.clamped(to: 0..<frameCount)
        return SampleBuffer(frameCount: clamped.count, sampleRate: sampleRate, channelCount: channelCount) { l, r in
            l.update(from: left + clamped.lowerBound, count: clamped.count)
            if channelCount == 2 { r.update(from: right + clamped.lowerBound, count: clamped.count) }
        }
    }
}
