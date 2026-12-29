import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SamplerCore

private func makeTempDirectory(prefix: String = "sampler-library-tests") throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func makeBuffer(frames: Int, sampleRate: Double = 48_000,
                        channels: Int = 1, amplitude: Float = 0.8) -> SampleBuffer {
    SampleBuffer(frameCount: frames, sampleRate: sampleRate, channelCount: channels) { left, right in
        for frame in 0..<frames {
            let value = amplitude * sin(Float(frame) * 0.013)
            left[frame] = value
            if channels == 2 { right[frame] = -value * 0.5 }
        }
    }
}

private func makePNG(width: Int, height: Int,
                     red: CGFloat = 0.2, green: CGFloat = 0.5, blue: CGFloat = 0.8) throws -> Data {
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
        output, UTType.png.identifier as CFString, 1, nil
    ))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return output as Data
}

private func imageSize(_ data: Data) throws -> (width: Int, height: Int) {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let width = try #require((properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue)
    let height = try #require((properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue)
    return (width, height)
}

private func wavFormat(_ url: URL) throws -> (format: Int, channels: Int, sampleRate: Int, bits: Int) {
    let data = try Data(contentsOf: url)
    #expect(String(data: data.prefix(4), encoding: .ascii) == "RIFF")
    #expect(String(data: data[8..<12], encoding: .ascii) == "WAVE")
    var offset = 12
    while offset + 8 <= data.count {
        let chunk = String(data: data[offset..<offset + 4], encoding: .ascii) ?? ""
        let size = Int(data[offset + 4])
            | (Int(data[offset + 5]) << 8)
            | (Int(data[offset + 6]) << 16)
            | (Int(data[offset + 7]) << 24)
        if chunk == "fmt " {
            let format = Int(data[offset + 8]) | (Int(data[offset + 9]) << 8)
            let channels = Int(data[offset + 10]) | (Int(data[offset + 11]) << 8)
            let sampleRate = Int(data[offset + 12])
                | (Int(data[offset + 13]) << 8)
                | (Int(data[offset + 14]) << 16)
                | (Int(data[offset + 15]) << 24)
            let bits = Int(data[offset + 22]) | (Int(data[offset + 23]) << 8)
            return (format, channels, sampleRate, bits)
        }
        offset += 8 + size + (size % 2)
    }
    throw NSError(domain: "LibraryTests", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "fmt chunk not found",
    ])
}

private func makeAsset(name: String, trackID: Int = 1, title: String, artist: String,
                       album: String = "", kind: SourceInfo.Kind = .song,
                       createdAt: Date = Date(), bpm: Double? = nil, key: MusicalKey? = nil,
                       tags: [String] = [], favorite: Bool = false, note: String = "") -> SampleAsset {
    var source = SourceInfo(kind: kind, trackID: trackID, title: title, artist: artist, album: album)
    if kind == .imported {
        source.trackID = nil
        source.originalFileName = "\(name).wav"
    }
    var asset = SampleAsset(
        name: name,
        source: source,
        createdAt: createdAt,
        sampleRate: 48_000,
        channelCount: 1,
        frameCount: 4_800,
        startFrame: 0,
        endFrame: 4_800,
        bpm: bpm,
        key: key,
        tags: tags,
        isFavorite: favorite,
        note: note
    )
    asset.isFavorite = favorite
    return asset
}

private func sourceForLibrary(trackID: Int = 42, title: String = "雨夜便利店",
                              artist: String = "林间信号") -> SourceInfo {
    SourceInfo(kind: .song, trackID: trackID, title: title, artist: artist, album: "夜行")
}

private func expectLibraryFailure(_ error: Error, _ message: String) {
    guard let libraryError = error as? LibraryError,
          case .storageFailed(let reason) = libraryError else {
        Issue.record("\(message): unexpected error \(error)")
        return
    }
    #expect(!reason.isEmpty)
}

private final class LoadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        return count
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

@Suite(.serialized)
struct LibraryTests {
    @Test @MainActor
    func addStoresHandlesSlicesOverviewAndCover() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()

        let sampleRate = 48_000.0
        let buffer = makeBuffer(frames: 480_000, sampleRate: sampleRate, channels: 1)
        let region = 192_000..<288_000
        let slices = [
            SliceMarker(frame: 216_000),
            SliceMarker(frame: 264_000),
            SliceMarker(frame: 24_000),
            SliceMarker(frame: 456_000),
        ]
        let artwork = try makePNG(width: 2_000, height: 1_000)
        let source = sourceForLibrary()
        let draft = SampleDraft(
            name: "雨夜便利店 1",
            source: source,
            buffer: buffer,
            region: region,
            slices: slices,
            bpm: 86,
            key: MusicalKey(tonic: 9, isMinor: true),
            tags: [" 人声 ", "人声", "Loop", ""],
            artworkData: artwork
        )

        let asset = try await library.add(draft)
        #expect(asset.frameCount == 384_000)
        #expect(asset.startFrame == 144_000)
        #expect(asset.endFrame == 240_000)
        #expect(asset.duration == 2)
        #expect(asset.sourceOffset == 4)
        #expect(asset.slices.map(\.frame) == [168_000, 216_000])
        #expect(asset.overview.count == 96)
        #expect(asset.overview.allSatisfy { $0 >= 0 && $0 <= 1 })
        #expect(asset.overview.contains { $0 > 0.5 })
        #expect(asset.tags == ["人声", "Loop"])
        #expect(library.assets.count == 1)

        let storedURL = library.audioURL(for: asset.id)
        #expect(FileManager.default.fileExists(atPath: storedURL.path))
        let format = try wavFormat(storedURL)
        #expect(format.format == 1)
        #expect(format.channels == 1)
        #expect(format.bits == 24)
        #expect(format.sampleRate == 48_000)
        let storedBuffer = try AudioFiles.decode(storedURL)
        #expect(storedBuffer.frameCount == 384_000)

        let metaURL = storedURL.deletingLastPathComponent().appendingPathComponent("meta.json")
        let metaData = try Data(contentsOf: metaURL)
        let meta = try #require(JSONSerialization.jsonObject(with: metaData) as? [String: Any])
        #expect((meta["version"] as? NSNumber)?.intValue == 1)

        let coverURL = try #require(library.coverURL(for: source))
        #expect(coverURL == root.appendingPathComponent("Covers", isDirectory: true)
            .appendingPathComponent("\(LibraryHash.hex(source.sleeveKey)).jpg"))
        let coverData = try Data(contentsOf: coverURL)
        let coverSource = try #require(CGImageSourceCreateWithData(coverData as CFData, nil))
        #expect(CGImageSourceGetType(coverSource) as String? == UTType.jpeg.identifier)
        let coverSize = try imageSize(coverData)
        #expect(max(coverSize.width, coverSize.height) <= 1_000)
        #expect(max(coverSize.width, coverSize.height) == 1_000)

        let secondArtwork = try makePNG(width: 1_200, height: 600, red: 0.9, green: 0.1, blue: 0.1)
        let second = SampleDraft(
            name: "雨夜便利店 2",
            source: source,
            buffer: buffer,
            region: 288_000..<336_000,
            artworkData: secondArtwork
        )
        _ = try await library.add(second)
        let coverAfterSecond = try Data(contentsOf: coverURL)
        #expect(coverAfterSecond == coverData)

        let reloaded = SampleLibrary(root: root)
        await reloaded.load()
        #expect(reloaded.assets.count == 2)
        let reloadedAsset = try #require(reloaded.asset(asset.id))
        #expect(reloadedAsset.slices == asset.slices)
        #expect(reloadedAsset.overview == asset.overview)
        #expect(reloadedAsset.tags == asset.tags)
        #expect(reloaded.coverURL(for: source) == coverURL)
    }

    @Test @MainActor
    func addClampsHandlesAtBufferEdgesAndRejectsInvalidRegion() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()

        let buffer = makeBuffer(frames: 96_000, sampleRate: 48_000)
        let draft = SampleDraft(
            name: "边缘",
            source: sourceForLibrary(trackID: 7),
            buffer: buffer,
            region: 24_000..<72_000
        )
        let asset = try await library.add(draft)
        #expect(asset.frameCount == 96_000)
        #expect(asset.startFrame == 24_000)
        #expect(asset.endFrame == 72_000)
        #expect(asset.sourceOffset == 0.5)
        #expect(asset.overview.count == 96)

        let invalid = SampleDraft(
            name: "无效",
            source: sourceForLibrary(trackID: 8),
            buffer: buffer,
            region: 200_000..<250_000
        )
        do {
            _ = try await library.add(invalid)
            Issue.record("invalid region should fail")
        } catch {
            expectLibraryFailure(error, "invalid region")
        }
        #expect(library.assets.count == 1)
        let samples = root.appendingPathComponent("Samples", isDirectory: true)
        let entries = try FileManager.default.contentsOfDirectory(atPath: samples.path)
        #expect(entries.count == 1)
    }

    @Test @MainActor
    func storageFailureLeavesNothingBehind() async throws {
        let root = try makeTempDirectory()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)

        let library = SampleLibrary(root: root)
        await library.load()
        let draft = SampleDraft(
            name: "只读",
            source: sourceForLibrary(trackID: 9),
            buffer: makeBuffer(frames: 4_800),
            region: 0..<4_800
        )
        do {
            _ = try await library.add(draft)
            Issue.record("read-only root should fail")
        } catch {
            expectLibraryFailure(error, "read-only root")
        }
        #expect(library.assets.isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: root.path).filter {
            $0.hasPrefix(".tmp-")
        })?.isEmpty == true)

        #expect(StorageReason.readable(NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteOutOfSpaceError
        )) == String(localized: "磁盘空间不足"))
        #expect(StorageReason.readable(NSError(
            domain: NSCocoaErrorDomain,
            code: NSFileWriteNoPermissionError
        )) == String(localized: "没有写入权限"))
    }

    @Test @MainActor
    func unreadableEntriesAreSkippedAndUnknownMetaFieldsSurvive() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()
        let draft = SampleDraft(
            name: "保留字段",
            source: sourceForLibrary(trackID: 10),
            buffer: makeBuffer(frames: 24_000),
            region: 0..<24_000,
            tags: ["原始"]
        )
        let asset = try await library.add(draft)

        let samples = root.appendingPathComponent("Samples", isDirectory: true)
        let validDirectory = samples.appendingPathComponent(asset.id.uuidString, isDirectory: true)
        let metaURL = validDirectory.appendingPathComponent("meta.json")
        var meta = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any]
        )
        meta["version"] = 99
        meta["futureField"] = ["keep": true]
        meta["asset"] = ["futureNested": "kept"]
        let modified = try JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted])
        try modified.write(to: metaURL, options: .atomic)

        let badMeta = samples.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: badMeta, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: badMeta.appendingPathComponent("meta.json"))
        try Data([1, 2, 3]).write(to: badMeta.appendingPathComponent("audio.wav"))

        let missingAudioID = UUID()
        let missingAudio = samples.appendingPathComponent(missingAudioID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: missingAudio, withIntermediateDirectories: true)
        var orphan = asset
        orphan.id = missingAudioID
        let orphanMeta = try SampleMeta.encode(orphan, preserving: nil)
        try orphanMeta.write(to: missingAudio.appendingPathComponent("meta.json"))

        let mismatchedID = UUID()
        let mismatched = samples.appendingPathComponent(mismatchedID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: mismatched, withIntermediateDirectories: true)
        try orphanMeta.write(to: mismatched.appendingPathComponent("meta.json"))
        try Data([1, 2, 3]).write(to: mismatched.appendingPathComponent("audio.wav"))

        let reloaded = SampleLibrary(root: root)
        await reloaded.load()
        #expect(reloaded.assets.map(\.id) == [asset.id])
        #expect(FileManager.default.fileExists(atPath: badMeta.appendingPathComponent("meta.json").path))
        #expect(FileManager.default.fileExists(atPath: badMeta.appendingPathComponent("audio.wav").path))
        #expect(FileManager.default.fileExists(atPath: missingAudio.path))
        #expect(FileManager.default.fileExists(atPath: mismatched.path))

        reloaded.update(asset.id) { value in
            value.name = "已更新"
        }
        reloaded.flush()
        let rewritten = try #require(
            JSONSerialization.jsonObject(with: Data(contentsOf: metaURL)) as? [String: Any]
        )
        #expect((rewritten["version"] as? NSNumber)?.intValue == 99)
        #expect((rewritten["name"] as? String) == "已更新")
        #expect((rewritten["futureField"] as? [String: Any])?["keep"] as? Bool == true)
        #expect((rewritten["futureNested"] as? String) == "kept")
    }

    @Test
    func crateSectionsFilteringGroupingAndSorting() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = try #require(calendar.date(from: DateComponents(
            year: 2026, month: 12, day: 30, hour: 12
        )))
        func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        }

        var assets: [SampleAsset] = [
            makeAsset(name: "今天新", trackID: 100, title: "今天新", artist: "阿普",
                      createdAt: date(2026, 12, 30, 10)),
            makeAsset(name: "今天旧", trackID: 101, title: "今天旧", artist: "阿普",
                      createdAt: date(2026, 12, 30, 8)),
            makeAsset(name: "本周", trackID: 102, title: "本周", artist: "阿普",
                      createdAt: date(2026, 12, 29)),
            makeAsset(name: "本月", trackID: 103, title: "本月", artist: "阿普",
                      createdAt: date(2026, 12, 15)),
            makeAsset(name: "十月", trackID: 104, title: "十月", artist: "阿普",
                      createdAt: date(2026, 10, 3)),
            makeAsset(name: "九月", trackID: 105, title: "九月", artist: "阿普",
                      createdAt: date(2026, 9, 5)),
        ]

        var query = LibraryQuery()
        var cache = CrateCache()
        let recent = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                        now: now, calendar: calendar) { _ in nil }
        #expect(recent.map(\.title) == ["今天", "本周", "本月", "2026 年 10 月", "2026 年 9 月"])
        #expect(recent[0].sleeves.compactMap { $0.assets.first?.name } == ["今天新", "今天旧"])

        let artistAssets = [
            makeAsset(name: "一", trackID: 1, title: "一", artist: "林间信号"),
            makeAsset(name: "二", trackID: 2, title: "二", artist: "阿普"),
            makeAsset(name: "三", trackID: 3, title: "三", artist: "Beta"),
            makeAsset(name: "四", trackID: 4, title: "四", artist: "123Band"),
        ]
        query.sort = .artist
        let byArtist = CrateBuilder.build(assets: artistAssets, query: query, cache: &cache,
                                          now: now, calendar: calendar) { _ in nil }
        #expect(byArtist.map(\.title) == ["A", "B", "L", "#"])

        let titleAssets = [
            makeAsset(name: "一", trackID: 11, title: "北京", artist: "A"),
            makeAsset(name: "二", trackID: 12, title: "白昼", artist: "A"),
            makeAsset(name: "三", trackID: 13, title: "苹果", artist: "A"),
            makeAsset(name: "四", trackID: 14, title: "123", artist: "A"),
            makeAsset(name: "五", trackID: 15, title: "Alpha", artist: "A"),
        ]
        query.sort = .title
        let byTitle = CrateBuilder.build(assets: titleAssets, query: query, cache: &cache,
                                         now: now, calendar: calendar) { _ in nil }
        #expect(byTitle.map(\.title) == ["A", "B", "P", "#"])
        let bSection = try #require(byTitle.first { $0.title == "B" })
        #expect(bSection.sleeves.compactMap { $0.assets.first?.name } == ["二", "一"])

        let bpmAssets = [
            makeAsset(name: "86", trackID: 21, title: "86", artist: "A", bpm: 86),
            makeAsset(name: "120", trackID: 22, title: "120", artist: "A", bpm: 120),
            makeAsset(name: "80", trackID: 23, title: "80", artist: "A", bpm: 80),
            makeAsset(name: "无", trackID: 24, title: "无", artist: "A"),
        ]
        query.sort = .bpm
        let byBPM = CrateBuilder.build(assets: bpmAssets, query: query, cache: &cache,
                                       now: now, calendar: calendar) { _ in nil }
        #expect(byBPM.map(\.title) == ["80–89 BPM", "120–129 BPM", "未标注"])
        #expect(byBPM[0].sleeves.compactMap { $0.assets.first?.name } == ["80", "86"])

        let keyAssets = [
            makeAsset(name: "Cmaj", trackID: 31, title: "Cmaj", artist: "A",
                      key: MusicalKey(tonic: 0, isMinor: false)),
            makeAsset(name: "Amin", trackID: 32, title: "Amin", artist: "A",
                      key: MusicalKey(tonic: 9, isMinor: true)),
            makeAsset(name: "Dbmaj", trackID: 33, title: "Dbmaj", artist: "A",
                      key: MusicalKey(tonic: 1, isMinor: false)),
            makeAsset(name: "Gmin", trackID: 34, title: "Gmin", artist: "A",
                      key: MusicalKey(tonic: 7, isMinor: true)),
        ]
        query.sort = .key
        let byKey = CrateBuilder.build(assets: keyAssets, query: query, cache: &cache,
                                       now: now, calendar: calendar) { _ in nil }
        #expect(byKey.map(\.title) == ["3B", "6A", "8A", "8B"])

        let songA = makeAsset(
            name: "雨夜便利店 1", trackID: 1, title: "雨夜便利店", artist: "林间信号",
            album: "夜行", createdAt: date(2026, 12, 30, 10), bpm: 86,
            key: MusicalKey(tonic: 9, isMinor: true), tags: ["人声", "Loop"],
            favorite: true, note: "Café"
        )
        let songB = makeAsset(
            name: "雨夜便利店 2", trackID: 1, title: "雨夜便利店", artist: "林间信号",
            album: "夜行", createdAt: date(2026, 12, 30, 9), bpm: 120,
            key: MusicalKey(tonic: 0, isMinor: false), tags: ["鼓", "loop"]
        )
        let imported = makeAsset(
            name: "ＡＢＣ", trackID: 0, title: "晴天", artist: "阿普",
            kind: .imported, createdAt: date(2026, 12, 29), bpm: 95,
            key: MusicalKey(tonic: 9, isMinor: true), tags: ["人声"]
        )
        assets = [songA, songB, imported]
        query = LibraryQuery()
        query.text = "cafe"
        let searched = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                          now: now, calendar: calendar) { _ in nil }
        #expect(searched.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [songA.id])
        query.text = "abc"
        let widthSearched = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                               now: now, calendar: calendar) { _ in nil }
        #expect(widthSearched.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [imported.id])
        query.text = ""
        query.tags = ["loop"]
        let tagged = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                        now: now, calendar: calendar) { _ in nil }
        #expect(tagged.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [songA.id, songB.id])
        query.tags = ["人声"]
        let songSleeve = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                            now: now, calendar: calendar) { _ in nil }
            .first?.sleeves.first { $0.id == songA.source.sleeveKey }
        #expect(songSleeve?.assets.map(\.id) == [songA.id])
        query.tags = []
        query.favoritesOnly = true
        let favorites = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                           now: now, calendar: calendar) { _ in nil }
        #expect(favorites.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [songA.id])
        query.favoritesOnly = false
        query.kinds = [.imported]
        let importedOnly = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                              now: now, calendar: calendar) { _ in nil }
        #expect(importedOnly.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [imported.id])
        query.kinds = []
        query.bpm = 80...90
        let bpmFiltered = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                             now: now, calendar: calendar) { _ in nil }
        #expect(bpmFiltered.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [songA.id])
        query.bpm = nil
        query.compatibleKey = MusicalKey(tonic: 9, isMinor: true)
        let keyFiltered = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                             now: now, calendar: calendar) { _ in nil }
        #expect(keyFiltered.flatMap(\.sleeves).flatMap(\.assets).map(\.id)
            == [songA.id, songB.id, imported.id])
    }

    @Test @MainActor
    func previewLibraryUsesSameCrateFilteringAndBuffers() async throws {
        let buffer = makeBuffer(frames: 4_800)
        let first = makeAsset(name: "第一", trackID: 51, title: "第一", artist: "阿普",
                              tags: ["人声"], favorite: true)
        let second = makeAsset(name: "第二", trackID: 52, title: "第二", artist: "林间信号",
                               tags: ["鼓"])
        let cover = URL(fileURLWithPath: "/tmp/preview-cover.jpg")
        let library = SampleLibrary(
            preview: [(first, buffer), (second, buffer)],
            covers: [first.source.sleeveKey: cover]
        )
        #expect(library.isLoaded)
        #expect(library.assets.count == 2)
        #expect(library.coverURL(for: first.source) == cover)
        #expect(library.coverURL(for: second.source) == nil)
        #expect(try await library.buffer(for: first.id) === buffer)
        #expect(library.crate.flatMap(\.sleeves).count == 2)

        library.query.text = "第一"
        #expect(library.crate.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [first.id])
        library.query.text = ""
        library.query.sort = .artist
        #expect(library.crate.map(\.title) == ["A", "L"])

        let added = try await library.add(SampleDraft(
            name: "预览新增",
            source: sourceForLibrary(trackID: 99),
            buffer: buffer,
            region: 0..<4_800
        ))
        #expect(library.assets.contains { $0.id == added.id })
        try await library.delete([added.id])
        #expect(!library.assets.contains { $0.id == added.id })
        #expect(library.canRestoreDeletion)
        try await library.restoreLastDeletion()
        #expect(library.assets.contains { $0.id == added.id })
    }

    @Test @MainActor
    func tagsNormalizeRenameUpdateCoalesceAndFlush() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()
        let buffer = makeBuffer(frames: 4_800)
        let first = try await library.add(SampleDraft(
            name: "一",
            source: sourceForLibrary(trackID: 61),
            buffer: buffer,
            region: 0..<4_800,
            tags: [" Vocal ", "vocal", "  Loop ", "", "循环"]
        ))
        let second = try await library.add(SampleDraft(
            name: "二",
            source: sourceForLibrary(trackID: 62),
            buffer: buffer,
            region: 0..<4_800,
            tags: ["loop", "Drums"]
        ))
        #expect(library.asset(first.id)?.tags == ["Vocal", "Loop", "循环"])
        #expect(library.tags.map(\.name) == ["Loop", "Drums", "Vocal", "循环"])
        #expect(library.tags.map(\.count) == [2, 1, 1, 1])

        library.renameTag("loop", to: "循环")
        #expect(library.asset(first.id)?.tags == ["Vocal", "循环"])
        #expect(library.asset(second.id)?.tags == ["循环", "Drums"])
        #expect(library.tags.map(\.name) == ["循环", "Drums", "Vocal"])
        #expect(library.tags.first?.count == 2)

        for step in 0..<12 {
            library.update(second.id) { asset in
                asset.name = "二-\(step)"
                asset.tags = ["Loop", "loop", "  Final \(step) "]
                asset.isFavorite = step % 2 == 0
            }
            if step == 2 {
                #expect(library.asset(second.id)?.name == "二-2")
            }
        }
        #expect(library.asset(second.id)?.name == "二-11")
        #expect(library.asset(second.id)?.tags == ["Loop", "Final 11"])
        library.flush()
        let metaURL = library.audioURL(for: second.id)
            .deletingLastPathComponent().appendingPathComponent("meta.json")
        let diskMeta = try SampleMeta.decode(Data(contentsOf: metaURL))
        #expect(diskMeta.asset.name == "二-11")
        #expect(diskMeta.asset.tags == ["Loop", "Final 11"])
        #expect(diskMeta.asset.isFavorite == false)

        library.update(first.id) { asset in
            asset.name = "定时写入"
        }
        try await Task.sleep(for: .milliseconds(450))
        let timed = try SampleMeta.decode(Data(contentsOf: library.audioURL(for: first.id)
            .deletingLastPathComponent().appendingPathComponent("meta.json")))
        #expect(timed.asset.name == "定时写入")

        library.markUsed(first.id)
        #expect(library.asset(first.id)?.useCount == 1)
        #expect(library.asset(first.id)?.lastUsedAt != nil)
        library.flush()
        let used = try SampleMeta.decode(Data(contentsOf: library.audioURL(for: first.id)
            .deletingLastPathComponent().appendingPathComponent("meta.json")))
        #expect(used.asset.useCount == 1)
    }

    @Test @MainActor
    func deleteAndRestoreAfterCrateChange() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()
        let buffer = makeBuffer(frames: 4_800)
        let first = try await library.add(SampleDraft(
            name: "删除一",
            source: sourceForLibrary(trackID: 71, title: "删除一"),
            buffer: buffer,
            region: 0..<4_800
        ))
        let second = try await library.add(SampleDraft(
            name: "保留二",
            source: sourceForLibrary(trackID: 72, title: "保留二"),
            buffer: buffer,
            region: 0..<4_800
        ))
        let originalURL = library.audioURL(for: first.id)
        library.query.text = "删除"
        #expect(library.crate.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [first.id])

        try await library.delete([first.id])
        #expect(library.asset(first.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: originalURL.path))
        #expect(library.crate.isEmpty)
        #expect(library.canRestoreDeletion)

        library.query.text = "保留"
        let third = try await library.add(SampleDraft(
            name: "新增三",
            source: sourceForLibrary(trackID: 73, title: "保留三"),
            buffer: buffer,
            region: 0..<4_800
        ))
        #expect(library.asset(second.id) != nil)
        #expect(library.asset(third.id) != nil)

        try await library.restoreLastDeletion()
        #expect(library.asset(first.id) != nil)
        #expect(FileManager.default.fileExists(atPath: originalURL.path))
        #expect(!library.canRestoreDeletion)
        #expect(library.crate.flatMap(\.sleeves).flatMap(\.assets).map(\.id)
            == [third.id, second.id])

        library.query.text = "删除"
        #expect(library.crate.flatMap(\.sleeves).flatMap(\.assets).map(\.id) == [first.id])

        try await library.delete([second.id, third.id])
        #expect(library.canRestoreDeletion)
        try await library.restoreLastDeletion()
        #expect(library.asset(second.id) != nil)
        #expect(library.asset(third.id) != nil)
        #expect(library.assets.count == 3)
    }

    @Test
    func bufferCacheCoalescesDecodesAndEvictsLRU() async throws {
        let cache = SampleBufferCache(byteLimit: 1_600)
        let counter = LoadCounter()
        let id = UUID()
        let load: @Sendable () throws -> SampleBuffer = {
            _ = counter.increment()
            Thread.sleep(forTimeInterval: 0.05)
            return makeBuffer(frames: 100, channels: 2)
        }

        let buffers = try await withThrowingTaskGroup(of: SampleBuffer.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    try await cache.buffer(for: id, load: load)
                }
            }
            var result: [SampleBuffer] = []
            for try await buffer in group {
                result.append(buffer)
            }
            return result
        }
        #expect(counter.value == 1)
        #expect(buffers.count == 20)
        let firstBuffer = try #require(buffers.first)
        #expect(buffers.allSatisfy { $0 === firstBuffer })
        #expect(cache.cachedIDs == [id])
        #expect(cache.cachedByteCount == 800)

        _ = try await cache.buffer(for: id, load: {
            _ = counter.increment()
            return makeBuffer(frames: 100, channels: 2)
        })
        #expect(counter.value == 1)

        let idA = UUID()
        let idB = UUID()
        let idC = UUID()
        let bufferA = makeBuffer(frames: 100, channels: 2)
        let bufferB = makeBuffer(frames: 100, channels: 2)
        let bufferC = makeBuffer(frames: 100, channels: 2)
        _ = try await cache.buffer(for: idA, load: { bufferA })
        _ = try await cache.buffer(for: idB, load: { bufferB })
        _ = try await cache.buffer(for: idA, load: { throw LibraryError.notFound })
        _ = try await cache.buffer(for: idC, load: { bufferC })
        #expect(cache.cachedIDs == [idA, idC])
        #expect(cache.cachedByteCount == 1_600)

        let idLoading = UUID()
        let entered = DispatchSemaphore(value: 0)
        let gate = DispatchSemaphore(value: 0)
        let loading = Task.detached {
            try await cache.buffer(for: idLoading) {
                entered.signal()
                gate.wait()
                return makeBuffer(frames: 100, channels: 2)
            }
        }
        defer { gate.signal() }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                entered.wait()
                continuation.resume()
            }
        }
        _ = try await cache.buffer(for: UUID(), load: { makeBuffer(frames: 100, channels: 2) })
        gate.signal()
        _ = try await loading.value
        #expect(cache.cachedIDs.contains(idLoading))
        #expect(cache.cachedByteCount <= 1_600)

        let syncID = UUID()
        let syncBuffer = try cache.syncBuffer(for: syncID, load: { bufferA })
        #expect(try cache.syncBuffer(for: syncID, load: { throw LibraryError.notFound }) === syncBuffer)
        cache.remove(syncID)
        #expect(!cache.cachedIDs.contains(syncID))
        cache.removeAll()
        #expect(cache.cachedIDs.isEmpty)
        #expect(cache.cachedByteCount == 0)
    }

    @Test @MainActor
    func libraryBufferSharesObjectAndMissingFileIsNotFound() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()
        let asset = try await library.add(SampleDraft(
            name: "缓存",
            source: sourceForLibrary(trackID: 80),
            buffer: makeBuffer(frames: 24_000),
            region: 0..<24_000
        ))

        let first = try await library.buffer(for: asset.id)
        let second = try await library.buffer(for: asset.id)
        #expect(first === second)
        let waveform = try await library.waveform(for: asset.id)
        #expect(waveform.overview(in: 0..<first.frameCount, count: 96).count == 96)

        let missing = try await library.add(SampleDraft(
            name: "文件缺失",
            source: sourceForLibrary(trackID: 81),
            buffer: makeBuffer(frames: 4_800),
            region: 0..<4_800
        ))
        try FileManager.default.removeItem(at: library.audioURL(for: missing.id))
        do {
            _ = try await library.buffer(for: missing.id)
            Issue.record("missing file should fail")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }

        let fresh = SampleLibrary(root: root)
        await fresh.load()
        #expect(fresh.asset(asset.id) != nil)
        #expect(fresh.asset(missing.id) == nil)
        do {
            _ = try await fresh.buffer(for: missing.id)
            Issue.record("missing file should fail")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test @MainActor
    func importExpandsFoldersAndReportsFailures() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let importRoot = root.appendingPathComponent("import", isDirectory: true)
        let nested = importRoot.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let firstURL = importRoot.appendingPathComponent("a.wav")
        let secondURL = nested.appendingPathComponent("b.wav")
        try AudioFiles.writeWAV(makeBuffer(frames: 48_000), to: firstURL, bitDepth: 24)
        try AudioFiles.writeWAV(makeBuffer(frames: 96_000), to: secondURL, bitDepth: 24)
        let textURL = importRoot.appendingPathComponent("notes.txt")
        try Data("not audio".utf8).write(to: textURL)
        let missingURL = root.appendingPathComponent("missing.wav")

        let library = SampleLibrary(root: root.appendingPathComponent("library", isDirectory: true))
        await library.load()
        let report = await library.importFiles([importRoot, missingURL, textURL])
        #expect(report.added.count == 2)
        #expect(report.failures.count == 2)
        #expect(Set(report.added.map(\.name)) == ["a", "b"])
        #expect(report.added.allSatisfy { $0.source.kind == .imported })
        #expect(report.added.allSatisfy { $0.source.originalFileName != nil })
        #expect(report.added.first { $0.name == "a" }?.duration == 1)
        #expect(report.added.first { $0.name == "b" }?.duration == 2)
        #expect(report.failures.contains { $0.name == "missing.wav" })
        #expect(report.failures.contains { $0.name == "notes.txt" })
        #expect(library.assets.count == 2)
    }

    @Test @MainActor
    func exportedFileNamesSanitizesAndReuses() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        var exportDirectories: [URL] = []
        defer {
            for directory in exportDirectories {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let library = SampleLibrary(root: root)
        await library.load()
        let buffer = makeBuffer(frames: 480_000)
        let asset = try await library.add(SampleDraft(
            name: "雨夜便利店 1",
            source: sourceForLibrary(),
            buffer: buffer,
            region: 192_000..<288_000,
            bpm: 86,
            key: MusicalKey(tonic: 9, isMinor: true)
        ))

        let firstURL = try library.exportedFile(for: asset.id)
        exportDirectories.append(firstURL.deletingLastPathComponent())
        #expect(firstURL.lastPathComponent == "雨夜便利店 1 - 林间信号 - 86 BPM Am.wav")
        #expect(firstURL.path.contains("VibeaseMusic Exports"))
        let format = try wavFormat(firstURL)
        #expect(format.format == 1)
        #expect(format.bits == 24)
        let exported = try AudioFiles.decode(firstURL)
        #expect(exported.frameCount == 96_000)
        #expect(exported.sampleRate == 48_000)
        #expect(abs(exported.left[1_000] - buffer.left[193_000]) < 0.001)

        let originalData = try Data(contentsOf: firstURL)
        let reusedURL = try library.exportedFile(for: asset.id)
        #expect(reusedURL == firstURL)
        #expect(try Data(contentsOf: reusedURL) == originalData)

        library.update(asset.id) { value in
            value.name = "bad/name:*?"
            value.bpm = 90
        }
        library.flush()
        let changedURL = try library.exportedFile(for: asset.id)
        exportDirectories.append(changedURL.deletingLastPathComponent())
        #expect(changedURL != firstURL)
        #expect(!changedURL.lastPathComponent.contains("/"))
        #expect(!changedURL.lastPathComponent.contains(":"))
        #expect(!changedURL.lastPathComponent.contains("*"))
        #expect(!changedURL.lastPathComponent.contains("?"))
        #expect(changedURL.lastPathComponent.hasSuffix(".wav"))

        let rangedURL = try library.exportedFile(for: asset.id, range: 0..<48_000)
        exportDirectories.append(rangedURL.deletingLastPathComponent())
        #expect(rangedURL != changedURL)
        #expect(try AudioFiles.decode(rangedURL).frameCount == 48_000)

        do {
            _ = try library.exportedFile(for: UUID())
            Issue.record("missing asset should fail")
        } catch LibraryError.notFound {
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test @MainActor
    func factoryKitsInstallOnceAndDeletionIsPermanent() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()

        let kitA = DrumSynth.Kit(
            name: "测试鼓组",
            voices: (0..<16).map { index in
                DrumSynth.Voice(name: "鼓\(index + 1)", tags: [" 鼓 ", "Factory"],
                                buffer: makeBuffer(frames: 4_800))
            }
        )
        let kitB = DrumSynth.Kit(
            name: "第二组",
            voices: [
                DrumSynth.Voice(name: "低音", tags: ["Bass"], buffer: makeBuffer(frames: 4_800)),
                DrumSynth.Voice(name: "高音", tags: ["Lead"], buffer: makeBuffer(frames: 4_800)),
            ]
        )
        await library.installFactoryKits([kitA, kitB])
        #expect(library.assets.count == 18)
        for kit in [kitA, kitB] {
            let assets = library.assets
                .filter { $0.source.kind == .factory && $0.source.album == kit.name }
                .sorted { $0.sourceOffset < $1.sourceOffset }
            #expect(assets.map(\.name) == kit.voices.map(\.name))
            #expect(assets.map(\.sourceOffset) == (0..<kit.voices.count).map(Double.init))
            #expect(assets.allSatisfy { $0.source.sleeveKey == "factory-\(kit.name)" })
            #expect(assets.allSatisfy { $0.tags.first != nil })
        }

        let stateData = try Data(contentsOf: root.appendingPathComponent("factory-kits.json"))
        let state = try JSONDecoder().decode(FactoryState.self, from: stateData)
        #expect(Set(state.installed) == ["测试鼓组", "第二组"])

        await library.installFactoryKits([kitA, kitB])
        #expect(library.assets.count == 18)
        await library.installFactoryKitsIfNeeded()
        let totalAfterRealKits = library.assets.count
        #expect(totalAfterRealKits == 18 + 32)
        await library.installFactoryKitsIfNeeded()
        #expect(library.assets.count == totalAfterRealKits)

        let removed = try #require(library.assets.first {
            $0.source.album == kitA.name && Int($0.sourceOffset) == 3
        })
        try await library.delete([removed.id])
        #expect(library.assets.count == totalAfterRealKits - 1)
        await library.installFactoryKits([kitA, kitB])
        #expect(library.assets.count == totalAfterRealKits - 1)

        let reloaded = SampleLibrary(root: root)
        await reloaded.load()
        #expect(reloaded.assets.count == totalAfterRealKits - 1)
        await reloaded.installFactoryKits([kitA, kitB])
        #expect(reloaded.assets.count == totalAfterRealKits - 1)
        try await library.restoreLastDeletion()
        #expect(library.assets.count == totalAfterRealKits)
    }

    @Test
    func crateRebuildPerformanceWith5000Samples() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date()
        var assets: [SampleAsset] = []
        assets.reserveCapacity(5_000)
        for index in 0..<5_000 {
            let title = "雨夜便利店 \(index % 500) 号"
            let artist = "林间信号 \(index % 250)"
            assets.append(makeAsset(
                name: "采样 \(index)",
                trackID: index,
                title: title,
                artist: artist,
                createdAt: now.addingTimeInterval(-Double(index) * 60),
                bpm: Double(70 + index % 100),
                key: MusicalKey(tonic: index % 12, isMinor: index % 2 == 0),
                tags: ["标签\(index % 10)"]
            ))
        }

        var cache = CrateCache()
        var query = LibraryQuery()

        let firstStart = DispatchTime.now().uptimeNanoseconds
        let first = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                       now: now, calendar: calendar) { _ in nil }
        let firstMs = Double(DispatchTime.now().uptimeNanoseconds - firstStart) / 1_000_000
        #expect(first.flatMap(\.sleeves).count == 5_000)

        query.sort = .artist
        let secondStart = DispatchTime.now().uptimeNanoseconds
        let second = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                        now: now, calendar: calendar) { _ in nil }
        let secondMs = Double(DispatchTime.now().uptimeNanoseconds - secondStart) / 1_000_000
        #expect(second.flatMap(\.sleeves).count == 5_000)

        query.sort = .bpm
        query.bpm = 80...140
        let thirdStart = DispatchTime.now().uptimeNanoseconds
        let third = CrateBuilder.build(assets: assets, query: query, cache: &cache,
                                       now: now, calendar: calendar) { _ in nil }
        let thirdMs = Double(DispatchTime.now().uptimeNanoseconds - thirdStart) / 1_000_000
        #expect(!third.isEmpty)

        print(String(format: "crate5000 first=%.2fms artist=%.2fms filter=%.2fms",
                     firstMs, secondMs, thirdMs))
    }

    @Test @MainActor
    func deleteRestoreSurvivesDiskReloadAndPreservesPendingEdits() async throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SampleLibrary(root: root)
        await library.load()

        let buffer = makeBuffer(frames: 4_410, sampleRate: 44_100, channels: 2)
        let draft = SampleDraft(
            name: "初始名称",
            source: SourceInfo(kind: .imported, title: "Demo", originalFileName: "demo.wav"),
            buffer: buffer,
            region: 0..<4_410
        )
        let added = try await library.add(draft)
        library.update(added.id) {
            $0.name = "改名后"
            $0.tags = ["鼓组"]
        }
        // Delete immediately while the 300ms metadata write is still pending.
        try await library.delete([added.id])
        #expect(library.canRestoreDeletion)
        #expect(library.assets.isEmpty)

        try await library.restoreLastDeletion()
        #expect(!library.canRestoreDeletion)
        #expect(library.asset(added.id)?.name == "改名后")
        library.flush()

        // Reload from disk in a brand-new instance to ensure Samples/<uuid>/audio.wav + meta.json are intact.
        let reloaded = SampleLibrary(root: root)
        await reloaded.load()
        let restored = try #require(reloaded.asset(added.id))
        #expect(restored.name == "改名后")
        #expect(restored.tags == ["鼓组"])
        let restoredBuffer = try await reloaded.buffer(for: added.id)
        #expect(restoredBuffer.frameCount == buffer.frameCount)
    }

    @Test
    func oversizedBufferPolyphonePinyinAndCorruptMetaAreHandledSafely() async throws {
        let cache = SampleBufferCache(byteLimit: 400)
        let id = UUID()
        let big = makeBuffer(frames: 100, channels: 2) // 100 frames * 2 ch * 4 bytes = 800 bytes > 400
        let decoded = try await cache.buffer(for: id) { big }
        #expect(decoded.frameCount == 100)
        #expect(cache.cachedByteCount == 0)

        let cq = Pinyin.info(for: "重庆")
        #expect(cq.initial == "C")

        var blankQuery = LibraryQuery()
        blankQuery.text = "   "
        blankQuery.tags = ["  "]
        #expect(!blankQuery.isFiltering)

        let badAsset = makeAsset(name: "极端", trackID: 1, title: "极端", artist: "测试",
                                 bpm: 1e300, key: MusicalKey(tonic: 99, isMinor: true))
        let encoded = try SampleMeta.encode(badAsset, preserving: nil)
        let doc = try SampleMeta.decode(encoded)
        #expect(doc.asset.bpm == nil)
        #expect(doc.asset.key?.tonic == 3)
        #expect(doc.asset.key?.name == "E♭m")
        #expect(!ExportNaming.filename(for: badAsset).isEmpty)
    }
}
