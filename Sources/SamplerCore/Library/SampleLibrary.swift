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
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || tags.contains { !TagMath.key($0).isEmpty }
            || favoritesOnly
            || !kinds.isEmpty
            || bpm != nil
            || compatibleKey != nil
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
    /// Explicit offset (seconds) of `region.lowerBound` in the original source, used after cropping.
    public var sourceOffset: TimeInterval?

    public static let handleSeconds: TimeInterval = 3

    public init(name: String, source: SourceInfo, buffer: SampleBuffer, region: Range<Int>,
                slices: [SliceMarker] = [], bpm: Double? = nil, key: MusicalKey? = nil,
                tags: [String] = [], artworkData: Data? = nil, sourceOffset: TimeInterval? = nil) {
        self.name = name
        self.source = source
        self.buffer = buffer
        self.region = region
        self.slices = slices
        self.bpm = bpm
        self.key = key
        self.tags = tags
        self.artworkData = artworkData
        self.sourceOffset = sourceOffset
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
    public private(set) var canRestoreDeletion = false
    public var query = LibraryQuery() {
        didSet {
            if isLoaded { rebuildCrate() }
        }
    }
    /// Called on the main actor when assets are deleted, restored, or updated.
    @ObservationIgnored public var onAssetsChanged: ((Set<UUID>) -> Void)?

    public init(root: URL) {
        self.root = root
        self.isPreview = false
        self.disk = LibraryDisk(root: root)
        self.bufferCache = SampleBufferCache(byteLimit: SampleBufferCache.defaultByteLimit)
    }

    internal init(root: URL, bufferCacheByteLimit: Int) {
        self.root = root
        self.isPreview = false
        self.disk = LibraryDisk(root: root)
        self.bufferCache = SampleBufferCache(byteLimit: bufferCacheByteLimit)
    }

    /// In-memory collection for the playground and tests: nothing is read from or written to
    /// disk, edits stay in memory.
    public init(preview items: [(asset: SampleAsset, buffer: SampleBuffer)], covers: [String: URL]) {
        let previewRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("sampler-preview", isDirectory: true)
        root = previewRoot
        isPreview = true
        disk = LibraryDisk(root: previewRoot)
        bufferCache = SampleBufferCache(byteLimit: SampleBufferCache.defaultByteLimit)
        previewBuffers = Dictionary(items.map { ($0.asset.id, $0.buffer) }, uniquingKeysWith: { _, latest in latest })
        previewCovers = covers
        var normalized = items.map { item -> SampleAsset in
            var asset = item.asset
            asset.tags = TagMath.normalized(asset.tags)
            return asset
        }
        normalized.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        assets = normalized
        rebuildAssetIndex()
        tags = TagMath.counts(in: assets)
        rebuildCrate()
        isLoaded = true
    }

    @ObservationIgnored private let disk: LibraryDisk
    @ObservationIgnored private let bufferCache: SampleBufferCache
    @ObservationIgnored private let isPreview: Bool
    @ObservationIgnored private nonisolated let coverAvailability = CoverAvailability()
    @ObservationIgnored private var crateCache = CrateCache()
    @ObservationIgnored private var assetByID: [UUID: SampleAsset] = [:]
    @ObservationIgnored private var deletionStack: [DeletionBatch] = []
    @ObservationIgnored private var factoryInstallTask: Task<Void, Never>?
    private var previewBuffers: [UUID: SampleBuffer] = [:]
    @ObservationIgnored private nonisolated(unsafe) var previewCovers: [String: URL] = [:]

    private struct DeletionBatch {
        var id: UUID
        var records: [DeletedSample]
    }

    private struct DeletedSample {
        var asset: SampleAsset
        var originalURL: URL
        var trashURL: URL?
    }

    private struct PreparedSample: Sendable {
        var asset: SampleAsset
        var buffer: SampleBuffer
    }

    private struct ImportFailure: Error, Sendable {
        var name: String
        var reason: String
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VibeaseMusic Samples", isDirectory: true)
    }

    /// Reads the collection. Unreadable entries are skipped and left on disk.
    public func load() async {
        if isPreview {
            isLoaded = true
            return
        }
        let loaded = await disk.loadAll()
        if loaded.coversReadable {
            coverAvailability.replace(loaded.coverHashes)
        }
        if loaded.samplesReadable {
            bufferCache.removeAll()
            assets = loaded.assets
            rebuildAssetIndex()
            crateCache.invalidateAll()
            isLoaded = true
            rebuildAll()
        } else if !isLoaded {
            isLoaded = true
            rebuildAll()
        }
        Task.detached(priority: .utility) {
            Pinyin.warmUp()
        }
    }

    public func asset(_ id: UUID) -> SampleAsset? { assetByID[id] }
    public nonisolated func audioURL(for id: UUID) -> URL {
        root.appendingPathComponent("Samples/\(id.uuidString)/audio.wav")
    }

    private nonisolated func sampleDirectory(for id: UUID) -> URL {
        root.appendingPathComponent("Samples/\(id.uuidString)", isDirectory: true)
    }

    public nonisolated func coverURL(for source: SourceInfo) -> URL? {
        if isPreview { return previewCovers[source.sleeveKey] }
        let hash = LibraryHash.hex(source.sleeveKey)
        guard coverAvailability.contains(hash) else { return nil }
        return root.appendingPathComponent("Covers", isDirectory: true)
            .appendingPathComponent("\(hash).jpg")
    }

    @discardableResult
    public func add(_ draft: SampleDraft) async throws -> SampleAsset {
        try await add(draft, sourceOffsetOverride: nil)
    }

    private func add(_ draft: SampleDraft, sourceOffsetOverride: Double?) async throws -> SampleAsset {
        let id = UUID()
        let now = Date()
        let prepared = try await Task.detached(priority: .userInitiated) {
            try await Self.prepareSample(id: id, draft: draft, now: now,
                                         sourceOffsetOverride: sourceOffsetOverride)
        }.value
        if isPreview {
            previewBuffers[id] = prepared.buffer
            assets.append(prepared.asset)
            sortAssets()
            crateCache.invalidate(id)
            rebuildAll()
            return prepared.asset
        }
        do {
            let hasCover = try await disk.writeNewSample(
                asset: prepared.asset,
                buffer: prepared.buffer,
                artworkData: draft.artworkData
            )
            if hasCover {
                coverAvailability.insert(LibraryHash.hex(prepared.asset.source.sleeveKey))
            }
        } catch {
            if let libraryError = error as? LibraryError { throw libraryError }
            throw LibraryError.storageFailed(StorageReason.readable(error))
        }
        assets.append(prepared.asset)
        sortAssets()
        crateCache.invalidate(id)
        rebuildAll()
        return prepared.asset
    }

    private nonisolated static func prepareSample(id: UUID, draft: SampleDraft, now: Date,
                                                  sourceOffsetOverride: Double?) async throws -> PreparedSample {
        let buffer = draft.buffer
        guard buffer.frameCount > 0 else {
            throw LibraryError.storageFailed(String(localized: "音频是空的"))
        }
        let audibleLower = clamp(draft.region.lowerBound, 0, buffer.frameCount)
        let audibleUpper = clamp(draft.region.upperBound, audibleLower, buffer.frameCount)
        guard audibleUpper > audibleLower else {
            throw LibraryError.storageFailed(String(localized: "采样区域超出音频范围"))
        }
        let handle = max(Int((SampleDraft.handleSeconds * buffer.sampleRate).rounded()), 0)
        let storeStart = max(0, audibleLower - min(handle, audibleLower))
        let roomAfter = max(buffer.frameCount - audibleUpper, 0)
        let storeEnd = audibleUpper + min(handle, roomAfter)
        let storeRange = storeStart..<storeEnd
        let storedBuffer = buffer.slice(storeRange)
        let startFrame = audibleLower - storeStart
        let endFrame = audibleUpper - storeStart
        let rebasedSlices = draft.slices
            .filter { $0.frame >= storeStart && $0.frame < storeEnd }
            .map { marker -> SliceMarker in
                var copy = marker
                copy.frame -= storeStart
                return copy
            }
            .sorted { lhs, rhs in
                if lhs.frame != rhs.frame { return lhs.frame < rhs.frame }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        let pyramid = await WaveformPyramid.build(storedBuffer)
        let overview = pyramid.overview(in: startFrame..<endFrame, count: 96)
        let sourceOffset = sourceOffsetOverride ?? draft.sourceOffset ?? Double(audibleLower) / buffer.sampleRate
        var asset = SampleAsset(
            id: id,
            name: draft.name,
            source: draft.source,
            createdAt: now,
            sampleRate: buffer.sampleRate,
            channelCount: storedBuffer.channelCount,
            frameCount: storedBuffer.frameCount,
            startFrame: startFrame,
            endFrame: endFrame,
            sourceOffset: sourceOffset,
            slices: rebasedSlices,
            bpm: draft.bpm,
            key: draft.key,
            tags: TagMath.normalized(draft.tags),
            overview: overview
        )
        asset.updatedAt = now
        return PreparedSample(asset: asset, buffer: storedBuffer)
    }

    /// Decodes, analyses tempo and key, reads embedded artwork and titles, then stores each file.
    public func importFiles(_ urls: [URL]) async -> ImportReport {
        var report = ImportReport()
        let expanded = await Task.detached(priority: .utility) {
            Self.expandImportURLs(urls)
        }.value
        report.failures.append(contentsOf: expanded.failures)
        guard !expanded.files.isEmpty else { return report }

        let files = expanded.files
        var outcomes: [Int: Result<SampleAsset, ImportFailure>] = [:]
        let maxConcurrent = 3
        await withTaskGroup(of: (Int, Result<SampleDraft, ImportFailure>).self) { group in
            var next = 0
            var running = 0
            while next < files.count || running > 0 {
                while running < maxConcurrent, next < files.count {
                    let index = next
                    let url = files[index]
                    next += 1
                    running += 1
                    group.addTask {
                        do {
                            let draft = try await Self.prepareImport(url: url)
                            return (index, .success(draft))
                        } catch {
                            return (index, .failure(ImportFailure(
                                name: url.lastPathComponent,
                                reason: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                            )))
                        }
                    }
                }
                guard let (index, outcome) = await group.next() else { break }
                running -= 1
                switch outcome {
                case .success(let draft):
                    do {
                        outcomes[index] = .success(try await add(draft))
                    } catch {
                        outcomes[index] = .failure(ImportFailure(
                            name: files[index].lastPathComponent,
                            reason: error.localizedDescription
                        ))
                    }
                case .failure(let failure):
                    outcomes[index] = .failure(failure)
                }
            }
        }
        for index in files.indices {
            switch outcomes[index] {
            case .success(let asset):
                report.added.append(asset)
            case .failure(let failure):
                report.failures.append((failure.name, failure.reason))
            case nil:
                report.failures.append((files[index].lastPathComponent, String(localized: "导入失败")))
            }
        }
        return report
    }

    private nonisolated static func expandImportURLs(_ urls: [URL]) -> (files: [URL], failures: [(name: String, reason: String)]) {
        let fm = FileManager.default
        var files: [URL] = []
        var failures: [(name: String, reason: String)] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
                failures.append((url.lastPathComponent, String(localized: "文件不存在或无法读取")))
                continue
            }
            if isDirectory.boolValue {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else {
                    failures.append((url.lastPathComponent, String(localized: "无法读取文件夹")))
                    continue
                }
                var found: [URL] = []
                for case let child as URL in enumerator {
                    guard (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                          AudioFiles.canImport(child) else { continue }
                    found.append(child)
                }
                found.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                files.append(contentsOf: found)
            } else if AudioFiles.canImport(url) {
                files.append(url)
            } else {
                failures.append((url.lastPathComponent, String(localized: "不支持的音频格式")))
            }
        }
        return (files, failures)
    }

    private nonisolated static func prepareImport(url: URL) async throws -> SampleDraft {
        let buffer = try AudioFiles.decode(url)
        try Task.checkCancellation()
        let fallback = SourceInfo(
            kind: .imported,
            title: url.deletingPathExtension().lastPathComponent,
            originalFileName: url.lastPathComponent,
            duration: buffer.duration
        )
        async let metadataTask = AudioMetadata.describe(url, fallback: fallback)
        async let onsetsTask = MusicAnalysis.onsets(buffer)
        let fetched = await metadataTask
        let onsets = await onsetsTask
        try Task.checkCancellation()

        var source = fetched.source
        source.kind = .imported
        if source.originalFileName == nil { source.originalFileName = url.lastPathComponent }

        var bpm: Double?
        var key: MusicalKey?
        if buffer.duration >= 1.5 {
            async let tempoTask = MusicAnalysis.tempo(buffer, onsets: onsets)
            async let keyTask = MusicAnalysis.key(buffer)
            let (tempo, keyEstimate) = await (tempoTask, keyTask)
            if let value = tempo?.bpm, value.isFinite, value > 0 { bpm = value }
            key = keyEstimate?.key
        } else if looksLikeLoop(url: url, buffer: buffer, onsets: onsets) {
            if let tempo = await MusicAnalysis.tempo(buffer, onsets: onsets),
               tempo.bpm.isFinite, tempo.bpm > 0 {
                bpm = tempo.bpm
            }
        }

        let slices = onsets
            .filter { $0.frame > 0 && $0.frame < buffer.frameCount }
            .map { SliceMarker(frame: $0.frame) }
        let fallbackName = url.deletingPathExtension().lastPathComponent
        let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return SampleDraft(
            name: title.isEmpty ? fallbackName : source.title,
            source: source,
            buffer: buffer,
            region: 0..<buffer.frameCount,
            slices: slices,
            bpm: bpm,
            key: key,
            tags: [],
            artworkData: fetched.artworkData
        )
    }

    private nonisolated static func looksLikeLoop(url: URL, buffer: SampleBuffer,
                                                  onsets: [Onset]) -> Bool {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        if name.contains("loop") || name.contains("循环") { return true }
        guard buffer.frameCount > Int(buffer.sampleRate * 0.2), onsets.count >= 4 else { return false }
        let frames = onsets.map(\.frame)
        let intervals = zip(frames, frames.dropFirst()).map { Double($1 - $0) }.filter { $0 > 0 }
        guard intervals.count >= 3 else { return false }
        let mean = intervals.reduce(0, +) / Double(intervals.count)
        guard mean > 0 else { return false }
        let variance = intervals.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(intervals.count)
        return sqrt(variance) / mean < 0.12
    }

    /// Applies an edit and persists it. Memory updates at once; the write is coalesced.
    public func update(_ id: UUID, _ change: (inout SampleAsset) -> Void) {
        guard let index = assets.firstIndex(where: { $0.id == id }) else { return }
        var asset = assets[index]
        change(&asset)
        asset.id = id
        asset = SampleMeta.sanitize(asset)
        asset.updatedAt = Date()
        assets[index] = asset
        assetByID[id] = asset
        crateCache.invalidate(id)
        if !isPreview { disk.enqueueMetadataWrite(asset) }
        if isLoaded { rebuildAll() } else { tags = TagMath.counts(in: assets) }
        onAssetsChanged?([id])
    }

    /// Bumps the use count and `lastUsedAt`.
    public func markUsed(_ id: UUID) {
        guard let index = assets.firstIndex(where: { $0.id == id }) else { return }
        assets[index].useCount += 1
        assets[index].lastUsedAt = Date()
        assetByID[id] = assets[index]
        if !isPreview { disk.enqueueMetadataWrite(assets[index]) }
    }

    public func renameTag(_ tag: String, to newName: String) {
        let oldRaw = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldKey = TagMath.key(oldRaw)
        guard !oldKey.isEmpty, !replacement.isEmpty else { return }
        if oldRaw == replacement { return }
        let hasOld = assets.contains { asset in
            asset.tags.contains { TagMath.key($0) == oldKey }
        }
        guard hasOld else { return }

        let newKey = TagMath.key(replacement)
        var anyChanged = false
        for index in assets.indices {
            let current = assets[index].tags
            var next: [String] = []
            var seen: Set<String> = []
            for value in current {
                let key = TagMath.key(value)
                let candidate: String
                if key == oldKey || key == newKey {
                    candidate = replacement
                } else {
                    candidate = value
                }
                let candidateKey = TagMath.key(candidate)
                if seen.insert(candidateKey).inserted {
                    next.append(candidate)
                }
            }
            guard next != current else { continue }
            anyChanged = true
            assets[index].tags = next
            assets[index].updatedAt = Date()
            crateCache.invalidate(assets[index].id)
            if !isPreview { disk.enqueueMetadataWrite(assets[index]) }
        }
        if anyChanged { rebuildAll() }
    }

    public func removeTag(_ tag: String) {
        let tagKey = TagMath.key(tag)
        guard !tagKey.isEmpty else { return }
        var anyChanged = false
        for index in assets.indices {
            let current = assets[index].tags
            let next = TagMath.normalized(current.filter { TagMath.key($0) != tagKey })
            guard next != current else { continue }
            anyChanged = true
            assets[index].tags = next
            assets[index].updatedAt = Date()
            crateCache.invalidate(assets[index].id)
            if !isPreview { disk.enqueueMetadataWrite(assets[index]) }
        }
        if anyChanged { rebuildAll() }
    }

    /// Moves samples to the Trash. `restore` puts back the most recent deletion.
    public func delete(_ ids: Set<UUID>) async throws {
        guard !ids.isEmpty else { return }
        let targets = assets.filter { ids.contains($0.id) }
            .sorted { $0.id.uuidString < $1.id.uuidString }
        guard !targets.isEmpty else { return }
        let targetIDs = Set(targets.map(\.id))

        if isPreview {
            let records = targets.map { asset in
                DeletedSample(asset: asset, originalURL: sampleDirectory(for: asset.id), trashURL: nil)
            }
            deletionStack.append(DeletionBatch(id: UUID(), records: records))
            canRestoreDeletion = !deletionStack.isEmpty
            assets.removeAll { targetIDs.contains($0.id) }
            rebuildAssetIndex()
            rebuildAll()
            onAssetsChanged?(targetIDs)
            return
        }

        let trashMap = try await disk.trashSamples(targets.map(\.id))
        let records = targets.map { asset -> DeletedSample in
            let trashURL: URL? = trashMap[asset.id] ?? nil
            return DeletedSample(asset: asset, originalURL: sampleDirectory(for: asset.id), trashURL: trashURL)
        }
        deletionStack.append(DeletionBatch(id: UUID(), records: records))
        canRestoreDeletion = !deletionStack.isEmpty
        assets.removeAll { targetIDs.contains($0.id) }
        rebuildAssetIndex()
        for asset in targets {
            bufferCache.remove(asset.id)
            crateCache.invalidate(asset.id)
        }
        rebuildAll()
        onAssetsChanged?(targetIDs)
    }

    public func restoreLastDeletion() async throws {
        guard let batch = deletionStack.last else { return }
        let restoredIDs = Set(batch.records.map(\.asset.id))
        if isPreview {
            let existing = Set(assets.map(\.id))
            assets.append(contentsOf: batch.records.map(\.asset).filter { !existing.contains($0.id) })
            sortAssets()
            deletionStack.removeAll { $0.id == batch.id }
            canRestoreDeletion = !deletionStack.isEmpty
            for entry in batch.records { crateCache.invalidate(entry.asset.id) }
            rebuildAll()
            onAssetsChanged?(restoredIDs)
            return
        }

        let existing = Set(assets.map(\.id))
        var movables: [(original: URL, trash: URL)] = []
        for entry in batch.records where !existing.contains(entry.asset.id) {
            guard let trash = entry.trashURL else { throw LibraryError.notFound }
            movables.append((entry.originalURL, trash))
        }
        if !movables.isEmpty {
            try await disk.restoreSamples(movables)
        }
        let currentExisting = Set(assets.map(\.id))
        assets.append(contentsOf: batch.records.map(\.asset).filter { !currentExisting.contains($0.id) })
        sortAssets()
        deletionStack.removeAll { $0.id == batch.id }
        canRestoreDeletion = !deletionStack.isEmpty
        for entry in batch.records {
            bufferCache.remove(entry.asset.id)
            crateCache.invalidate(entry.asset.id)
            disk.enqueueMetadataWrite(entry.asset)
        }
        rebuildAll()
        onAssetsChanged?(restoredIDs)
    }

    /// Shared, cached decode of the stored file.
    public func buffer(for id: UUID) async throws -> SampleBuffer {
        guard asset(id) != nil else { throw LibraryError.notFound }
        if isPreview {
            guard let buffer = previewBuffers[id] else { throw LibraryError.notFound }
            return buffer
        }
        let url = audioURL(for: id)
        let cache = bufferCache
        return try await cache.buffer(for: id) {
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LibraryError.notFound
            }
            do {
                return try AudioFiles.decode(url)
            } catch {
                if !FileManager.default.fileExists(atPath: url.path) {
                    throw LibraryError.notFound
                }
                throw error
            }
        }
    }

    public func waveform(for id: UUID) async throws -> WaveformPyramid {
        await WaveformPyramid.build(try await buffer(for: id))
    }

    /// WAV of just the audible region, named after the song, for dragging into a DAW.
    /// Blocking but short; reused while the sample is unchanged.
    public func exportedFile(for id: UUID, range: Range<Int>? = nil) throws -> URL {
        guard let asset = self.asset(id) else { throw LibraryError.notFound }
        let previewBuffer = isPreview ? previewBuffers[id] : nil
        if isPreview, previewBuffer == nil { throw LibraryError.notFound }
        let audioURL = audioURL(for: id)
        let cache = bufferCache
        let preview = isPreview
        let disk = self.disk
        let targetRange = range ?? asset.startFrame..<asset.endFrame

        return try disk.performSync {
            let buffer: SampleBuffer
            if let previewBuffer {
                buffer = previewBuffer
            } else {
                buffer = try cache.syncBuffer(for: id) {
                    guard FileManager.default.fileExists(atPath: audioURL.path) else {
                        throw LibraryError.notFound
                    }
                    do {
                        return try AudioFiles.decode(audioURL)
                    } catch {
                        if !FileManager.default.fileExists(atPath: audioURL.path) {
                            throw LibraryError.notFound
                        }
                        throw error
                    }
                }
            }

            let clamped = targetRange.clampedRange(to: 0..<buffer.frameCount)
            guard !clamped.isEmpty else { throw AudioFileError.empty }
            let baseName = ExportNaming.filename(for: asset)
            let stamp: String
            if preview {
                stamp = "preview-\(buffer.frameCount)-\(buffer.sampleRate)"
            } else if let attributes = try? FileManager.default.attributesOfItem(atPath: audioURL.path),
                      let size = attributes[.size] as? NSNumber,
                      let date = attributes[.modificationDate] as? Date {
                stamp = "\(size)-\(date.timeIntervalSinceReferenceDate)"
            } else {
                stamp = "\(buffer.frameCount)-\(buffer.sampleRate)"
            }
            let source = [
                baseName,
                stamp,
                asset.source.artist,
                "\(asset.bpm ?? 0)",
                "\(asset.key?.tonic ?? -1)-\(asset.key?.isMinor ?? false)",
                "\(asset.startFrame)-\(asset.endFrame)",
                "\(clamped.lowerBound)-\(clamped.upperBound)",
            ].joined(separator: "\u{1F}")
            let fingerprint = String(LibraryHash.hex(source).prefix(16))
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("VibeaseMusic Exports", isDirectory: true)
                .appendingPathComponent("\(id.uuidString)-\(fingerprint)", isDirectory: true)
            let destination = directory.appendingPathComponent("\(baseName).wav")
            if FileManager.default.fileExists(atPath: destination.path) {
                return destination
            }
            do {
                try AudioFiles.writeWAV(buffer, range: clamped, to: destination, bitDepth: 24)
            } catch {
                if let libraryError = error as? LibraryError { throw libraryError }
                throw LibraryError.storageFailed(StorageReason.readable(error))
            }
            return destination
        }
    }

    /// Installs the factory kits once. Deleted factory samples stay deleted.
    public func installFactoryKitsIfNeeded() async {
        guard !isPreview else { return }
        if let existing = factoryInstallTask {
            await existing.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let kits = await Task.detached(priority: .utility) {
                DrumSynth.kits()
            }.value
            await self.installFactoryKitsInternal(kits)
            self.factoryInstallTask = nil
        }
        factoryInstallTask = task
        await task.value
    }

    internal func installFactoryKits(_ kits: [DrumSynth.Kit]) async {
        guard !isPreview, !kits.isEmpty else { return }
        if let existing = factoryInstallTask {
            await existing.value
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.installFactoryKitsInternal(kits)
            self.factoryInstallTask = nil
        }
        factoryInstallTask = task
        await task.value
    }

    private func installFactoryKitsInternal(_ kits: [DrumSynth.Kit]) async {
        guard !isPreview, !kits.isEmpty else { return }
        guard let initialState = await disk.loadFactoryState() else { return }
        var installed = initialState.installed

        for kit in kits where !installed.contains(kit.name) {
            let existingOffsets = Set(assets
                .filter { $0.source.kind == .factory && $0.source.album == kit.name }
                .map { Int($0.sourceOffset.rounded()) })
            var addedIDs: [UUID] = []
            var failed = false
            for (index, voice) in kit.voices.enumerated() where !existingOffsets.contains(index) {
                let source = SourceInfo(
                    kind: .factory,
                    title: kit.name,
                    album: kit.name,
                    duration: voice.buffer.duration
                )
                let draft = SampleDraft(
                    name: voice.name,
                    source: source,
                    buffer: voice.buffer,
                    region: 0..<voice.buffer.frameCount,
                    slices: [],
                    bpm: nil,
                    key: nil,
                    tags: voice.tags,
                    artworkData: nil
                )
                do {
                    let asset = try await add(draft, sourceOffsetOverride: Double(index))
                    addedIDs.append(asset.id)
                } catch {
                    failed = true
                    break
                }
            }
            if failed {
                for id in addedIDs {
                    await disk.discardSample(id: id)
                    assets.removeAll { $0.id == id }
                    crateCache.invalidate(id)
                    bufferCache.remove(id)
                }
                rebuildAll()
                continue
            }
            var nextState = await disk.loadFactoryState() ?? initialState
            if !nextState.installed.contains(kit.name) {
                nextState.installed.append(kit.name)
            }
            do {
                try await disk.saveFactoryState(nextState)
                installed = nextState.installed
            } catch {
                for id in addedIDs {
                    await disk.discardSample(id: id)
                    assets.removeAll { $0.id == id }
                    crateCache.invalidate(id)
                    bufferCache.remove(id)
                }
                rebuildAll()
            }
        }
    }

    /// Waits for pending writes. Call before the app quits.
    public func flush() {
        guard !isPreview else { return }
        disk.flush()
    }

    private func sortAssets() {
        assets.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        rebuildAssetIndex()
    }

    private func rebuildAssetIndex() {
        assetByID = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
    }

    private func rebuildAll() {
        rebuildAssetIndex()
        tags = TagMath.counts(in: assets)
        rebuildCrate()
    }

    private func rebuildCrate() {
        let libraryRoot = root
        let preview = isPreview
        let covers = previewCovers
        let availability = coverAvailability
        let coverLookup: (SourceInfo) -> URL? = { source in
            if preview { return covers[source.sleeveKey] }
            let hash = LibraryHash.hex(source.sleeveKey)
            guard availability.contains(hash) else { return nil }
            return libraryRoot.appendingPathComponent("Covers", isDirectory: true)
                .appendingPathComponent("\(hash).jpg")
        }
        crate = CrateBuilder.build(
            assets: assets,
            query: query,
            cache: &crateCache,
            coverURL: coverLookup
        )
    }
}
