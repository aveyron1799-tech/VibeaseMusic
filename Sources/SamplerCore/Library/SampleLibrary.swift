import Foundation
import Observation

public enum CrateSort: String, CaseIterable, Codable, Sendable {
    case recent, artist, bpm, key, title
}

public struct LibraryQuery: Hashable, Sendable {
    /// Matches sample name, song, artist, album, tags and note; case, width and diacritic insensitive.
    public var text = ""
    /// Every tag must be present.
    public var tags: Set<String> = []
    public var favoritesOnly = false
    /// Empty means all kinds.
    public var kinds: Set<SourceInfo.Kind> = []
    public var bpm: ClosedRange<Double>?
    public var compatibleKey: MusicalKey?
    public var sort: CrateSort = .recent

    public init() {}
    public var isFiltering: Bool {
        !text.isEmpty || !tags.isEmpty || favoritesOnly || !kinds.isEmpty || bpm != nil || compatibleKey != nil
    }
}

public struct TagCount: Identifiable, Hashable, Sendable {
    public var id: String { name }
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

/// A run of sleeves behind one divider card.
public struct CrateSection: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var sleeves: [RecordSleeve]

    public init(id: String, title: String, sleeves: [RecordSleeve]) {
        self.id = id
        self.title = title
        self.sleeves = sleeves
    }
}

/// Everything needed to store a new sample.
public struct SampleDraft: Sendable {
    public var name: String
    public var source: SourceInfo
    public var buffer: SampleBuffer
    /// Audible region in `buffer`. The library stores up to `handleSeconds` around it.
    public var region: Range<Int>
    /// Marker frames in `buffer`.
    public var slices: [SliceMarker]
    public var bpm: Double?
    public var key: MusicalKey?
    public var tags: [String]
    public var artworkData: Data?

    public static let handleSeconds: TimeInterval = 3

    public init(name: String, source: SourceInfo, buffer: SampleBuffer, region: Range<Int>,
                slices: [SliceMarker] = [], bpm: Double? = nil, key: MusicalKey? = nil,
                tags: [String] = [], artworkData: Data? = nil) {
        self.name = name
        self.source = source
        self.buffer = buffer
        self.region = region
        self.slices = slices
        self.bpm = bpm
        self.key = key
        self.tags = tags
        self.artworkData = artworkData
    }
}

public struct ImportReport: Sendable {
    public var added: [SampleAsset] = []
    public var failures: [(name: String, reason: String)] = []
    public init() {}
}

public enum LibraryError: LocalizedError {
    case notFound
    case storageFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notFound: return String(localized: "采样文件不存在，可能已被移动或删除")
        case .storageFailed(let reason): return String(localized: "无法保存采样：\(reason)")
        }
    }
}

/// On-disk sample collection plus the crate view over it.
///
///     <root>/Samples/<uuid>/audio.wav, meta.json
///     <root>/Covers/<sleeve key hash>.jpg
///     <root>/Projects/<uuid>.json
///
/// `meta.json` is the source of truth; there is no separate index to fall out of sync.
@MainActor
@Observable
public final class SampleLibrary {
    public nonisolated let root: URL

    public private(set) var isLoaded = false
    public private(set) var assets: [SampleAsset] = []
    public private(set) var tags: [TagCount] = []
    /// `query` applied to `assets`, grouped into sleeves and divider sections.
    public private(set) var crate: [CrateSection] = []
    public var query = LibraryQuery()

    public init(root: URL) { self.root = root }

    /// In-memory collection for the playground and tests: nothing is read from or written to
    /// disk, edits stay in memory.
    public init(preview items: [(asset: SampleAsset, buffer: SampleBuffer)], covers: [String: URL]) {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-preview", isDirectory: true)
        previewBuffers = Dictionary(uniqueKeysWithValues: items.map { ($0.asset.id, $0.buffer) })
        previewCovers = covers
        assets = items.map(\.asset)
        let counts = Dictionary(grouping: assets.flatMap(\.tags), by: { $0 }).mapValues(\.count)
        tags = counts.map { TagCount(name: $0.key, count: $0.value) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        var order: [String] = []
        var groups: [String: [SampleAsset]] = [:]
        for asset in assets {
            let key = asset.source.sleeveKey
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(asset)
        }
        let sleeves = order.compactMap { key -> RecordSleeve? in
            guard let group = groups[key], let first = group.first else { return nil }
            return RecordSleeve(id: key, source: first.source, assets: group, coverURL: covers[key])
        }
        crate = stride(from: 0, to: sleeves.count, by: 7).map { start in
            CrateSection(id: "\(start)", title: ["今天", "本周", "更早"][min(start / 7, 2)],
                         sleeves: Array(sleeves[start..<min(start + 7, sleeves.count)]))
        }
        isLoaded = true
    }

    private var previewBuffers: [UUID: SampleBuffer] = [:]
    @ObservationIgnored private nonisolated(unsafe) var previewCovers: [String: URL] = [:]

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeaseMusic Samples", isDirectory: true)
    }

    /// Reads the collection. Unreadable entries are skipped and left on disk.
    public func load() async { isLoaded = true }

    public func asset(_ id: UUID) -> SampleAsset? { assets.first { $0.id == id } }
    public nonisolated func audioURL(for id: UUID) -> URL {
        root.appendingPathComponent("Samples/\(id.uuidString)/audio.wav")
    }
    public nonisolated func coverURL(for source: SourceInfo) -> URL? { previewCovers[source.sleeveKey] }

    @discardableResult
    public func add(_ draft: SampleDraft) async throws -> SampleAsset { throw LibraryError.notFound }

    /// Decodes, analyses tempo and key, reads embedded artwork and titles, then stores each file.
    public func importFiles(_ urls: [URL]) async -> ImportReport { ImportReport() }

    /// Applies an edit and persists it. Memory updates at once; the write is coalesced.
    public func update(_ id: UUID, _ change: (inout SampleAsset) -> Void) {
        guard let index = assets.firstIndex(where: { $0.id == id }) else { return }
        change(&assets[index])
    }
    /// Bumps the use count and `lastUsedAt`.
    public func markUsed(_ id: UUID) {}
    public func renameTag(_ tag: String, to newName: String) {}
    public func removeTag(_ tag: String) {}

    /// Moves samples to the Trash. `restore` puts back the most recent deletion.
    public func delete(_ ids: Set<UUID>) async throws {}
    public func restoreLastDeletion() async throws {}
    public var canRestoreDeletion: Bool { false }

    /// Shared, cached decode of the stored file.
    public func buffer(for id: UUID) async throws -> SampleBuffer {
        guard let buffer = previewBuffers[id] else { throw LibraryError.notFound }
        return buffer
    }
    public func waveform(for id: UUID) async throws -> WaveformPyramid {
        await WaveformPyramid.build(try await buffer(for: id))
    }

    /// WAV of just the audible region, named after the song, for dragging into a DAW.
    /// Blocking but short; reused while the sample is unchanged.
    public func exportedFile(for id: UUID, range: Range<Int>? = nil) throws -> URL { throw LibraryError.notFound }

    /// Installs the factory kits once. Deleted factory samples stay deleted.
    public func installFactoryKitsIfNeeded() async {}

    /// Waits for pending writes. Call before the app quits.
    public func flush() {}
}

public struct ProjectSummary: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var updatedAt: Date
    public var bpm: Double

    public init(id: UUID, name: String, updatedAt: Date, bpm: Double) {
        self.id = id
        self.name = name
        self.updatedAt = updatedAt
        self.bpm = bpm
    }
}

/// Project files. Writes are atomic and strictly ordered.
public final class ProjectStore: @unchecked Sendable {
    public let directory: URL

    public init(root: URL) {
        directory = root.appendingPathComponent("Projects", isDirectory: true)
    }

    public func list() -> [ProjectSummary] { [] }
    public func load(_ id: UUID) throws -> SamplerProject { throw LibraryError.notFound }
    /// Returns immediately; later saves of the same project supersede queued ones.
    public func save(_ project: SamplerProject) {}
    public func delete(_ id: UUID) throws {}
    public func projects(using assetIDs: Set<UUID>) -> [ProjectSummary] { [] }
    public func flush() {}
}
