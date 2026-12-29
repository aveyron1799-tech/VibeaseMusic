import Foundation

struct FactoryState: Codable, Sendable {
    var version: Int
    var installed: [String]

    init(version: Int = 1, installed: [String] = []) {
        self.version = version
        self.installed = installed
    }

    private enum CodingKeys: String, CodingKey {
        case version, installed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        installed = try container.decodeIfPresent([String].self, forKey: .installed) ?? []
    }
}

/// Serializes all library disk work and coalesces metadata edits.
final class LibraryDisk: @unchecked Sendable {
    let root: URL
    private let ioQueue = DispatchQueue(label: "com.vibease.sampler.library.io", qos: .utility)
    private let queueKey = DispatchSpecificKey<Bool>()

    private var pending: [UUID: SampleAsset] = [:]
    private var timer: DispatchSourceTimer?

    init(root: URL) {
        self.root = root
        ioQueue.setSpecific(key: queueKey, value: true)
    }

    var samplesDirectory: URL { root.appendingPathComponent("Samples", isDirectory: true) }
    var coversDirectory: URL { root.appendingPathComponent("Covers", isDirectory: true) }
    var factoryStateURL: URL { root.appendingPathComponent("factory-kits.json") }

    func sampleDirectory(for id: UUID) -> URL {
        samplesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    func audioURL(for id: UUID) -> URL {
        sampleDirectory(for: id).appendingPathComponent("audio.wav")
    }

    func coverURL(for sleeveKey: String) -> URL {
        coversDirectory.appendingPathComponent("\(LibraryHash.hex(sleeveKey)).jpg")
    }

    func enqueueMetadataWrite(_ asset: SampleAsset) {
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.pending[asset.id] = asset
            self.scheduleTimerOnQueue()
        }
    }

    func flush() {
        let work = {
            self.cancelTimerOnQueue()
            self.flushPendingMetadataOnQueue()
        }
        if DispatchQueue.getSpecific(key: queueKey) == true {
            work()
        } else {
            ioQueue.sync(execute: work)
        }
    }

    func performSync<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return try body()
        }
        return try ioQueue.sync(execute: body)
    }

    func loadAll() async -> (assets: [SampleAsset], coverHashes: Set<String>, samplesReadable: Bool, coversReadable: Bool) {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                self.cancelTimerOnQueue()
                self.flushPendingMetadataOnQueue()
                let samples = self.scanSamplesOnQueue()
                let covers = self.scanCoversOnQueue()
                continuation.resume(returning: (
                    assets: samples.assets,
                    coverHashes: covers.hashes,
                    samplesReadable: samples.readable,
                    coversReadable: covers.readable
                ))
            }
        }
    }

    func writeNewSample(asset: SampleAsset, buffer: SampleBuffer,
                        artworkData: Data?) async throws -> Bool {
        try await performThrowing {
            try self.writeNewSampleOnQueue(asset: asset, buffer: buffer, artworkData: artworkData)
        }
    }

    func discardSample(id: UUID) async {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                self.pending.removeValue(forKey: id)
                let directory = self.samplesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
                try? FileManager.default.removeItem(at: directory)
                continuation.resume()
            }
        }
    }

    func trashSamples(_ ids: [UUID]) async throws -> [UUID: URL?] {
        try await performThrowing {
            self.cancelTimerOnQueue()
            // Flush pending metadata for targeted samples before trashing so undo preserves latest edits.
            let targetSet = Set(ids)
            var savedPending: [UUID: SampleAsset] = [:]
            let fm = FileManager.default
            for id in ids {
                if let asset = self.pending.removeValue(forKey: id) {
                    savedPending[id] = asset
                    let directory = self.sampleDirectory(for: id)
                    if fm.fileExists(atPath: directory.path) {
                        try? self.writeMetadata(asset, to: directory.appendingPathComponent("meta.json"))
                    }
                }
            }
            var results: [UUID: URL?] = [:]
            var moved: [(original: URL, trash: URL)] = []
            do {
                for id in ids {
                    let original = self.sampleDirectory(for: id)
                    guard fm.fileExists(atPath: original.path) else {
                        results[id] = nil
                        continue
                    }
                    var resulting: NSURL?
                    try fm.trashItem(at: original, resultingItemURL: &resulting)
                    let trashURL = resulting as URL?
                    results[id] = trashURL
                    if let trashURL {
                        moved.append((original, trashURL))
                    }
                }
                return results
            } catch {
                for item in moved.reversed() {
                    try? fm.moveItem(at: item.trash, to: item.original)
                }
                for (id, asset) in savedPending where targetSet.contains(id) {
                    if self.pending[id] == nil { self.pending[id] = asset }
                }
                if !self.pending.isEmpty { self.scheduleTimerOnQueue() }
                throw LibraryError.storageFailed(StorageReason.readable(error))
            }
        }
    }

    func restoreSamples(_ entries: [(original: URL, trash: URL)]) async throws {
        try await performThrowing {
            let fm = FileManager.default
            var moved: [(original: URL, trash: URL)] = []
            do {
                for entry in entries {
                    if !fm.fileExists(atPath: entry.trash.path) {
                        if fm.fileExists(atPath: entry.original.path) {
                            continue
                        }
                        throw LibraryError.notFound
                    }
                    if fm.fileExists(atPath: entry.original.path) {
                        throw LibraryError.storageFailed(String(localized: "目标位置已有同名采样"))
                    }
                    try fm.createDirectory(at: entry.original.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    try fm.moveItem(at: entry.trash, to: entry.original)
                    moved.append(entry)
                }
            } catch {
                for item in moved.reversed() {
                    try? fm.moveItem(at: item.original, to: item.trash)
                }
                if let libraryError = error as? LibraryError { throw libraryError }
                throw LibraryError.storageFailed(StorageReason.readable(error))
            }
        }
    }

    func loadFactoryState() async -> FactoryState? {
        await withCheckedContinuation { continuation in
            ioQueue.async {
                let fm = FileManager.default
                let url = self.factoryStateURL
                guard fm.fileExists(atPath: url.path) else {
                    continuation.resume(returning: FactoryState())
                    return
                }
                guard let data = try? Data(contentsOf: url),
                      let state = try? JSONDecoder().decode(FactoryState.self, from: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: state)
            }
        }
    }

    func saveFactoryState(_ state: FactoryState) async throws {
        try await performThrowing {
            let fm = FileManager.default
            try fm.createDirectory(at: self.root, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: self.factoryStateURL, options: .atomic)
        }
    }

    // MARK: - Private (ioQueue only)

    private func performThrowing<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            ioQueue.async {
                do {
                    continuation.resume(returning: try body())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func scheduleTimerOnQueue() {
        timer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: ioQueue)
        timer.schedule(deadline: .now() + .milliseconds(300), repeating: .never, leeway: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.timer = nil
            self.flushPendingMetadataOnQueue()
        }
        self.timer = timer
        timer.resume()
    }

    private func cancelTimerOnQueue() {
        timer?.cancel()
        timer = nil
    }

    private func flushPendingMetadataOnQueue() {
        guard !pending.isEmpty else { return }
        let snapshot = pending
        pending.removeAll(keepingCapacity: true)
        let fm = FileManager.default
        for id in snapshot.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
            guard let asset = snapshot[id] else { continue }
            let directory = samplesDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
            guard fm.fileExists(atPath: directory.path) else { continue }
            let url = directory.appendingPathComponent("meta.json")
            do {
                try writeMetadata(asset, to: url)
            } catch {
                if fm.fileExists(atPath: directory.path), pending[id] == nil {
                    pending[id] = asset
                }
            }
        }
    }

    private func writeMetadata(_ asset: SampleAsset, to url: URL) throws {
        let existing = try? Data(contentsOf: url)
        let data = try SampleMeta.encode(asset, preserving: existing)
        try data.write(to: url, options: .atomic)
    }

    private func scanSamplesOnQueue() -> (assets: [SampleAsset], readable: Bool) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: samplesDirectory.path) {
            return ([], true)
        }
        let directories: [URL]
        do {
            directories = try fm.contentsOfDirectory(
                at: samplesDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            return ([], false)
        }

        var assets: [SampleAsset] = []
        for directory in directories {
            guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
                  let folderID = UUID(uuidString: directory.lastPathComponent) else { continue }
            let metaURL = directory.appendingPathComponent("meta.json")
            let audioURL = directory.appendingPathComponent("audio.wav")
            guard let metaData = try? Data(contentsOf: metaURL),
                  let document = try? SampleMeta.decode(metaData),
                  document.asset.id == folderID,
                  let audioValues = try? audioURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  audioValues.isRegularFile == true,
                  (audioValues.fileSize ?? 0) > 0 else { continue }
            var asset = document.asset
            asset.tags = TagMath.normalized(asset.tags)
            assets.append(asset)
        }
        assets.sort { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        return (assets, true)
    }

    private func scanCoversOnQueue() -> (hashes: Set<String>, readable: Bool) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: coversDirectory.path) {
            return ([], true)
        }
        let files: [URL]
        do {
            files = try fm.contentsOfDirectory(
                at: coversDirectory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            )
        } catch {
            return ([], false)
        }
        var hashes: Set<String> = []
        for file in files where file.pathExtension.lowercased() == "jpg" {
            guard CoverImage.isValidJPEG(at: file) else { continue }
            hashes.insert(file.deletingPathExtension().lastPathComponent)
        }
        return (hashes, true)
    }

    private func writeNewSampleOnQueue(asset: SampleAsset, buffer: SampleBuffer,
                                       artworkData: Data?) throws -> Bool {
        let fm = FileManager.default
        let finalSampleURL = samplesDirectory.appendingPathComponent(asset.id.uuidString, isDirectory: true)
        if fm.fileExists(atPath: finalSampleURL.path) {
            throw LibraryError.storageFailed(String(localized: "采样已存在"))
        }

        var tempDirectory: URL?
        var tempCover: URL?
        var committedSample = false
        var committed = false
        let coverURL = self.coverURL(for: asset.source.sleeveKey)
        defer {
            if !committed {
                if let tempDirectory { try? fm.removeItem(at: tempDirectory) }
                if let tempCover { try? fm.removeItem(at: tempCover) }
                if committedSample { try? fm.removeItem(at: finalSampleURL) }
            }
        }

        do {
            try fm.createDirectory(at: samplesDirectory, withIntermediateDirectories: true)
            let temp = samplesDirectory.appendingPathComponent(".tmp-\(UUID().uuidString)", isDirectory: true)
            tempDirectory = temp
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            try AudioFiles.writeWAV(buffer, to: temp.appendingPathComponent("audio.wav"), bitDepth: 24)
            let metaData = try SampleMeta.encode(asset, preserving: nil)
            try metaData.write(to: temp.appendingPathComponent("meta.json"), options: .atomic)

            let existingValidCover = CoverImage.isValidJPEG(at: coverURL)
            if let artworkData, !existingValidCover,
               let jpeg = CoverImage.encodeJPEG(artworkData) {
                try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
                let tempCoverURL = coversDirectory.appendingPathComponent(".tmp-\(UUID().uuidString).jpg")
                try jpeg.write(to: tempCoverURL, options: .atomic)
                tempCover = tempCoverURL
            }

            try fm.moveItem(at: temp, to: finalSampleURL)
            tempDirectory = nil
            committedSample = true

            if let pendingCover = tempCover {
                if CoverImage.isValidJPEG(at: coverURL) {
                    try? fm.removeItem(at: pendingCover)
                } else {
                    if fm.fileExists(atPath: coverURL.path) {
                        _ = try? fm.replaceItemAt(coverURL, withItemAt: pendingCover)
                    } else {
                        do {
                            try fm.moveItem(at: pendingCover, to: coverURL)
                        } catch {
                            if CoverImage.isValidJPEG(at: coverURL) {
                                try? fm.removeItem(at: pendingCover)
                            } else {
                                throw error
                            }
                        }
                    }
                }
                tempCover = nil
            }
            committed = true
            return CoverImage.isValidJPEG(at: coverURL)
        } catch {
            if let libraryError = error as? LibraryError { throw libraryError }
            throw LibraryError.storageFailed(StorageReason.readable(error))
        }
    }
}
