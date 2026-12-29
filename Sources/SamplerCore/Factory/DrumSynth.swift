import Foundation

/// Original drum sounds synthesised in code, so the sampler ships playable without
/// licensed recordings.
public enum DrumSynth {
    public struct Voice: Sendable {
        public var name: String
        public var tags: [String]
        public var chokeGroup: Int
        public var buffer: SampleBuffer

        public init(name: String, tags: [String], chokeGroup: Int = 0, buffer: SampleBuffer) {
            self.name = name
            self.tags = tags
            self.chokeGroup = chokeGroup
            self.buffer = buffer
        }
    }

    public struct Kit: Sendable {
        /// Becomes the album title on the factory sleeve.
        public var name: String
        /// 16 voices in pad order, pad 1 first.
        public var voices: [Voice]

        public init(name: String, voices: [Voice]) {
            self.name = name
            self.voices = voices
        }
    }

    /// Deterministic: the same call always yields identical samples. Blocking, off-main.
    public static func kits(sampleRate: Double = 48_000) -> [Kit] { [] }
}
