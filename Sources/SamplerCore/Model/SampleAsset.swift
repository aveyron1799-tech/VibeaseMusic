import Foundation

public struct MusicalKey: Codable, Hashable, Sendable {
    /// 0 is C, 11 is B.
    public var tonic: Int
    public var isMinor: Bool

    public init(tonic: Int, isMinor: Bool) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.isMinor = isMinor
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawTonic = try container.decode(Int.self, forKey: .tonic)
        self.tonic = ((rawTonic % 12) + 12) % 12
        self.isMinor = try container.decode(Bool.self, forKey: .isMinor)
    }

    public var name: String {
        let names = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
        let safeTonic = ((tonic % 12) + 12) % 12
        return names[safeTonic] + (isMinor ? "m" : "")
    }

    /// Camelot wheel position, 1...12.
    public var camelotNumber: Int {
        let safeTonic = ((tonic % 12) + 12) % 12
        let relativeMajor = isMinor ? (safeTonic + 3) % 12 : safeTonic
        return ((relativeMajor * 7) % 12 + 7) % 12 + 1
    }

    public var camelot: String { "\(camelotNumber)\(isMinor ? "A" : "B")" }

    /// Returns this key transposed by `semitones` (wrapping cleanly across 12 pitch classes).
    public func transposed(by semitones: Int) -> MusicalKey {
        MusicalKey(tonic: tonic + semitones, isMinor: isMinor)
    }

    /// Same key, relative key, or one step around the Camelot wheel.
    public func isCompatible(with other: MusicalKey) -> Bool {
        let distance = abs(camelotNumber - other.camelotNumber)
        let wrapped = min(distance, 12 - distance)
        return isMinor == other.isMinor ? wrapped <= 1 : wrapped == 0
    }
}

/// Everything known about where a sample came from. Kept with the audio so it survives
/// the song being delisted.
public struct SourceInfo: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case song, imported, recorded, factory
    }

    public var kind: Kind
    public var trackID: Int?
    public var title: String
    public var artist: String
    public var album: String
    public var albumID: Int?
    public var artworkURL: String?
    public var originalFileName: String?
    /// Full length of the source, in seconds.
    public var duration: TimeInterval
    public var quality: String?
    public var isTrial: Bool

    public init(kind: Kind, trackID: Int? = nil, title: String, artist: String = "",
                album: String = "", albumID: Int? = nil, artworkURL: String? = nil,
                originalFileName: String? = nil, duration: TimeInterval = 0,
                quality: String? = nil, isTrial: Bool = false) {
        self.kind = kind
        self.trackID = trackID
        self.title = title
        self.artist = artist
        self.album = album
        self.albumID = albumID
        self.artworkURL = artworkURL
        self.originalFileName = originalFileName
        self.duration = duration
        self.quality = quality
        self.isTrial = isTrial
    }

    /// Samples with the same key share one record sleeve in the crate.
    public var sleeveKey: String {
        switch kind {
        case .song: return "song-\(trackID.map(String.init) ?? "\(title)-\(artist)")"
        case .imported: return "file-\(originalFileName ?? title)"
        case .recorded: return "take-\(title)"
        case .factory: return "factory-\(album)"
        }
    }
}

public struct SliceMarker: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Frame in the owning audio (source deck buffer or asset file).
    public var frame: Int

    public init(id: UUID = UUID(), frame: Int) {
        self.id = id
        self.frame = frame
    }
}

/// A saved sample. `audio.wav` holds the region plus handles on both sides, so the
/// boundaries stay adjustable without the original song.
public struct SampleAsset: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var source: SourceInfo
    public var createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int
    public var isFavorite: Bool
    public var tags: [String]
    public var note: String

    public var sampleRate: Double
    public var channelCount: Int
    /// Length of the stored file, handles included.
    public var frameCount: Int
    /// Audible region inside the stored file.
    public var startFrame: Int
    public var endFrame: Int
    /// Position of `startFrame` in the original source, in seconds.
    public var sourceOffset: TimeInterval
    /// Slice starts inside `startFrame..<endFrame`, ascending. Empty for a single hit.
    public var slices: [SliceMarker]

    public var bpm: Double?
    public var key: MusicalKey?
    /// Peak per bucket across the audible region, 0...1. Drawn in lists without opening the file.
    public var overview: [Float]

    public init(id: UUID = UUID(), name: String, source: SourceInfo, createdAt: Date = Date(),
                sampleRate: Double, channelCount: Int, frameCount: Int, startFrame: Int,
                endFrame: Int, sourceOffset: TimeInterval = 0, slices: [SliceMarker] = [],
                bpm: Double? = nil, key: MusicalKey? = nil, tags: [String] = [],
                isFavorite: Bool = false, note: String = "", overview: [Float] = []) {
        self.id = id
        self.name = name
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = createdAt
        self.lastUsedAt = nil
        self.useCount = 0
        self.isFavorite = isFavorite
        self.tags = tags
        self.note = note
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.frameCount = frameCount
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.sourceOffset = sourceOffset
        self.slices = slices
        self.bpm = bpm
        self.key = key
        self.overview = overview
    }

    public var duration: TimeInterval {
        sampleRate > 0 ? Double(endFrame - startFrame) / sampleRate : 0
    }

    /// The audible region cut at every slice marker.
    public var sliceRanges: [Range<Int>] {
        SliceMath.ranges(in: startFrame..<endFrame, cutAt: slices.map(\.frame))
    }
}

public enum SliceMath {
    /// Splits `region` at each frame strictly inside it. Always returns at least one range
    /// for a non-empty region.
    public static func ranges(in region: Range<Int>, cutAt frames: [Int]) -> [Range<Int>] {
        guard !region.isEmpty else { return [] }
        let cuts = Set(frames.filter { $0 > region.lowerBound && $0 < region.upperBound }).sorted()
        var result: [Range<Int>] = []
        var start = region.lowerBound
        for cut in cuts {
            result.append(start..<cut)
            start = cut
        }
        result.append(start..<region.upperBound)
        return result
    }
}

/// One sleeve in the crate: every sample taken from the same song, file or take.
public struct RecordSleeve: Identifiable, Hashable, Sendable {
    public var id: String
    public var source: SourceInfo
    public var assets: [SampleAsset]
    public var coverURL: URL?

    public init(id: String, source: SourceInfo, assets: [SampleAsset], coverURL: URL?) {
        self.id = id
        self.source = source
        self.assets = assets
        self.coverURL = coverURL
    }

    public var isFavorite: Bool { assets.contains(where: \.isFavorite) }
    public var latestDate: Date { assets.map(\.createdAt).max() ?? .distantPast }
}
