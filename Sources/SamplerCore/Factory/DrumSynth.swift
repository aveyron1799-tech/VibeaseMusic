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
    public static func kits(sampleRate: Double = 48_000) -> [Kit] {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        return [(DrumFlavor.modern, String(localized: "VS-16 基础鼓组")),
                (DrumFlavor.dusty, String(localized: "VS-16 灰尘鼓组"))].map { flavor, name in
            let voices = (0..<16).map { pad in
                Voice(
                    name: String(localized: String.LocalizationValue(DrumDSP.voiceName(pad: pad, flavor: flavor))),
                    tags: DrumDSP.voiceTags(pad: pad, flavor: flavor).map {
                        String(localized: String.LocalizationValue($0))
                    },
                    chokeGroup: DrumDSP.chokeGroup(pad: pad),
                    buffer: DrumDSP.makeVoice(pad: pad, flavor: flavor, sampleRate: rate)
                )
            }
            return Kit(name: name, voices: voices)
        }
    }
}
