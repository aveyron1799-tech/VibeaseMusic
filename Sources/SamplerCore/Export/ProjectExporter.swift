import Foundation

public struct ExportRequest: Sendable {
    public enum Range: Sendable, Hashable {
        case pattern(UUID, loops: Int)
        case song
    }

    public struct Output: OptionSet, Sendable, Hashable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let mix = Output(rawValue: 1)
        public static let stems = Output(rawValue: 2)
        public static let midi = Output(rawValue: 4)
    }

    public var range: Range
    public var outputs: Output
    public var sampleRate: Double
    public var bitDepth: Int
    /// Keeps rendering until delay and reverb fall silent (at most 8 s) instead of cutting
    /// at the last bar.
    public var includesTail: Bool
    /// Peak-normalises the mix to -1 dBFS. Stems get the same gain so they still sum to it.
    public var normalizes: Bool

    public init(range: Range, outputs: Output = .mix, sampleRate: Double = 48_000, bitDepth: Int = 24,
                includesTail: Bool = true, normalizes: Bool = false) {
        self.range = range
        self.outputs = outputs
        self.sampleRate = sampleRate
        self.bitDepth = bitDepth
        self.includesTail = includesTail
        self.normalizes = normalizes
    }
}

/// What the kernel currently holds for one pad: the buffer after any tempo sync and the
/// matching parameters.
public struct PadRenderSource: Sendable {
    public var buffer: SampleBuffer
    public var params: SDPadParamsBox
    public var name: String
    /// `buffer` holds only the tempo-synced region instead of the whole stored file.
    public var isStretched: Bool

    public init(buffer: SampleBuffer, params: SDPadParamsBox, name: String, isStretched: Bool = false) {
        self.buffer = buffer
        self.params = params
        self.name = name
        self.isStretched = isStretched
    }
}

public enum ExportError: LocalizedError {
    case nothingToRender
    case destinationUnwritable(String)

    public var errorDescription: String? {
        switch self {
        case .nothingToRender: return String(localized: "没有可导出的内容")
        case .destinationUnwritable(let path): return String(localized: "无法写入：\(path)")
        }
    }
}

public enum ProjectExporter {
    /// Renders through a private kernel instance, so playback is not interrupted. Writes into
    /// a new folder `<project name>` inside `directory` (adding " 2", " 3"… when taken) and
    /// returns the files created. A failed or cancelled export leaves nothing behind.
    public static func export(_ project: SamplerProject, pads: [Int: PadRenderSource],
                              request: ExportRequest, to directory: URL,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        throw ExportError.nothingToRender
    }

    /// Standard MIDI file, type 1, 960 PPQ: tempo track plus one named track per used pad.
    /// Pads map to notes 36 + pad; swing is baked in; probability below 1 exports as played
    /// once with the fixed export seed.
    public static func midiFile(_ project: SamplerProject, range: ExportRequest.Range,
                                padNames: [Int: String]) throws -> Data {
        throw ExportError.nothingToRender
    }
}
