import AppKit
import SamplerCore

/// Synthetic songs, samples and covers. Nothing here ships in the app.
@MainActor
enum DemoData {
    static func session() -> SamplerSession {
        let (items, covers) = makeLibrary()
        let library = SampleLibrary(preview: items, covers: covers)
        let session = SamplerSession(library: library, project: makeProject(items.map(\.asset)))
        session.songProvider = provider
        return session
    }

    static let provider = DemoSongProvider()

    private struct Song { var title: String; var artist: String; var album: String; var bpm: Double; var key: MusicalKey }

    private static let songs: [Song] = [
        Song(title: "雨夜便利店", artist: "林间信号", album: "凌晨三点", bpm: 86, key: .init(tonic: 9, isMinor: true)),
        Song(title: "Paper Lanterns", artist: "Mono Harbour", album: "Low Tide", bpm: 92, key: .init(tonic: 0, isMinor: false)),
        Song(title: "南方来信", artist: "许知夏", album: "旧磁带", bpm: 78, key: .init(tonic: 2, isMinor: true)),
        Song(title: "Concrete Garden", artist: "The Vantages", album: "Concrete Garden", bpm: 104, key: .init(tonic: 7, isMinor: true)),
        Song(title: "慢车", artist: "北站乐队", album: "末班", bpm: 96, key: .init(tonic: 5, isMinor: false)),
        Song(title: "Velvet Static", artist: "Ines Moreau", album: "Night School", bpm: 118, key: .init(tonic: 4, isMinor: true)),
        Song(title: "群青", artist: "海边放映室", album: "群青", bpm: 124, key: .init(tonic: 11, isMinor: true)),
        Song(title: "Sunday Arithmetic", artist: "Halden Trio", album: "Quiet Numbers", bpm: 72, key: .init(tonic: 10, isMinor: false)),
        Song(title: "废弃游乐园", artist: "周末计划", album: "废弃游乐园", bpm: 140, key: .init(tonic: 1, isMinor: true)),
        Song(title: "Amber Room", artist: "Ola Brandt", album: "Amber Room", bpm: 88, key: .init(tonic: 3, isMinor: false)),
        Song(title: "回声实验", artist: "白噪音", album: "回声实验", bpm: 110, key: .init(tonic: 6, isMinor: true)),
        Song(title: "Second Floor", artist: "Kite & Anchor", album: "Stairwell", bpm: 99, key: .init(tonic: 8, isMinor: false)),
        Song(title: "橘子汽水", artist: "陈小满", album: "夏令时", bpm: 128, key: .init(tonic: 2, isMinor: false)),
        Song(title: "Glasshouse", artist: "Noor Vale", album: "Glasshouse", bpm: 82, key: .init(tonic: 9, isMinor: false)),
        Song(title: "旧城区", artist: "南巷", album: "旧城区", bpm: 90, key: .init(tonic: 0, isMinor: true)),
        Song(title: "Tape Weather", artist: "June Okafor", album: "Tape Weather", bpm: 94, key: .init(tonic: 5, isMinor: true)),
    ]

    private static let tagPool = ["鼓点", "人声", "贝斯", "铺底", "Lo-Fi", "吉他", "氛围", "切片", "钢琴"]

    private static func makeLibrary() -> ([(asset: SampleAsset, buffer: SampleBuffer)], [String: URL]) {
        var items: [(asset: SampleAsset, buffer: SampleBuffer)] = []
        var covers: [String: URL] = [:]
        for (index, song) in songs.enumerated() {
            let source = SourceInfo(kind: .song, trackID: 1000 + index, title: song.title, artist: song.artist,
                                    album: song.album, albumID: 2000 + index, duration: 214, quality: "lossless")
            covers[source.sleeveKey] = cover(index)
            for take in 0..<(1 + (index * 7) % 5) {
                items.append(sample(source: source, name: "\(song.title) \(take + 1)", song: song, seed: index * 10 + take))
            }
        }
        for (index, name) in ["vinyl_crackle_01.wav", "field-recording-metro.aiff", "breakbeat 165.wav"].enumerated() {
            let source = SourceInfo(kind: .imported, title: (name as NSString).deletingPathExtension,
                                    originalFileName: name, duration: 8)
            items.append(sample(source: source, name: source.title, song: songs[index], seed: 300 + index))
        }
        let take = SourceInfo(kind: .recorded, title: "麦克风录音 12-28 16:40", duration: 5)
        items.append(sample(source: take, name: take.title, song: songs[3], seed: 400))
        for index in 0..<16 {
            let names = ["底鼓", "军鼓", "拍手", "边击", "闭合踩镲", "开放踩镲", "沙锤", "铃鼓",
                         "低音通鼓", "中音通鼓", "高音通鼓", "牛铃", "吊镲", "节奏镲", "康加鼓", "808"]
            let source = SourceInfo(kind: .factory, title: "VS-16 基础鼓组", album: "VS-16 基础鼓组")
            var item = sample(source: source, name: names[index], song: songs[0], seed: 500 + index, length: 0.4)
            item.asset.slices = []
            item.asset.bpm = nil
            item.asset.key = nil
            items.append(item)
        }
        return (items, covers)
    }

    private static func sample(source: SourceInfo, name: String, song: Song, seed: Int,
                               length: Double? = nil) -> (asset: SampleAsset, buffer: SampleBuffer) {
        let seconds = length ?? 60 / song.bpm * 4 * Double(1 + seed % 2)
        let buffer = DemoSongProvider.render(seconds: seconds, bpm: song.bpm, tonic: song.key.tonic, seed: seed)
        let slices = length == nil && seed % 3 == 0
            ? (1..<8).map { SliceMarker(frame: buffer.frameCount * $0 / 8) } : []
        var asset = SampleAsset(name: name, source: source,
                                createdAt: Date(timeIntervalSinceNow: -Double(seed) * 5400),
                                sampleRate: buffer.sampleRate, channelCount: 2, frameCount: buffer.frameCount,
                                startFrame: 0, endFrame: buffer.frameCount, sourceOffset: Double(seed % 90),
                                slices: slices, bpm: song.bpm, key: song.key,
                                tags: [tagPool[seed % tagPool.count], tagPool[(seed * 3 + 1) % tagPool.count]],
                                isFavorite: seed % 4 == 1)
        asset.overview = (0..<96).map { bucket in
            let range = buffer.frameCount * bucket / 96..<buffer.frameCount * (bucket + 1) / 96
            return range.reduce(Float(0)) { max($0, abs(buffer.left[$1])) }
        }
        return (asset, buffer)
    }

    private static func makeProject(_ assets: [SampleAsset]) -> SamplerProject {
        var project = SamplerProject(name: "雨夜便利店 Flip", bpm: 86)
        let kit = assets.filter { $0.source.kind == .factory }
        let loop = assets.first { !$0.slices.isEmpty }
        for index in 0..<8 {
            project.pads[index].assetID = kit[index].id
            project.pads[index].endFrame = kit[index].endFrame
            if index == 4 || index == 5 {
                project.pads[index].chokeGroup = 1
            }
        }
        if let loop {
            for (offset, range) in loop.sliceRanges.prefix(6).enumerated() {
                project.pads[8 + offset].assetID = loop.id
                project.pads[8 + offset].label = "\(loop.name) \(offset + 1)"
                project.pads[8 + offset].startFrame = range.lowerBound
                project.pads[8 + offset].endFrame = range.upperBound
                project.pads[8 + offset].chokeGroup = 2
            }
        }
        func hits(_ pad: Int, _ steps: [Int], _ velocity: Double = 0.8, bars: Int = 1) -> [NoteEvent] {
            steps.map { NoteEvent(pad: pad, tick: $0 * 240, velocity: $0 % 4 == 0 ? velocity : velocity * 0.7) }
        }
        var main = Pattern(name: "A1", colorIndex: 0, bars: 2)
        main.events = hits(0, [0, 7, 10, 16, 23, 26, 27], 0.95) + hits(1, [4, 12, 20, 28], 0.9)
            + hits(4, Array(stride(from: 0, to: 32, by: 2)), 0.6) + hits(5, [14, 30], 0.6)
            + hits(8, [0, 16]) + hits(9, [6, 22]) + hits(11, [11, 27])
        var fill = Pattern(name: "A2", colorIndex: 3, bars: 1)
        fill.events = hits(0, [0, 3, 6]) + hits(1, [4, 12, 13, 14, 15]) + hits(10, [8])
        var drop = Pattern(name: "B1", colorIndex: 5, bars: 4)
        drop.events = (0..<4).flatMap { bar in hits(0, [0, 8].map { $0 + bar * 16 }) + hits(12, [bar * 16]) }
        project.patterns = [main, fill, drop]
        project.arrangement = [
            SongSection(patternID: main.id, repeats: 2, mutedPads: [0]), SongSection(patternID: main.id, repeats: 3),
            SongSection(patternID: fill.id), SongSection(patternID: drop.id, repeats: 2),
            SongSection(patternID: main.id, repeats: 4), SongSection(patternID: fill.id),
        ]
        return project
    }

    // MARK: Covers

    private static func cover(_ index: Int) -> URL {
        let side = 600.0
        var random = SeededGenerator(seed: UInt64(index + 11))
        let palettes: [[UInt32]] = [
            [0x1D2B3A, 0xE9C46A, 0xE76F51], [0xF1E9DA, 0x2E294E, 0xD7263D], [0x264027, 0xF2E8CF, 0xA7C957],
            [0x101010, 0xF5F5F0, 0xFF4D3D], [0xE8DDCB, 0xC44536, 0x283D3B], [0x3D2645, 0xDA627D, 0xFFF0EB],
            [0x0B3C5D, 0xD9E4EC, 0xF2B134], [0xF7F3E3, 0x6F1D1B, 0xBB9457],
        ]
        let palette = palettes[index % palettes.count].map { value in
            NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                    blue: CGFloat(value & 255) / 255, alpha: 1)
        }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side),
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        palette[0].setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        switch index % 5 {
        case 0:
            palette[1].setFill()
            NSBezierPath(ovalIn: NSRect(x: 150, y: 170, width: 300, height: 300)).fill()
            palette[2].setFill()
            NSRect(x: 0, y: 0, width: side, height: 210).fill()
        case 1:
            for stripe in 0..<12 {
                palette[1 + stripe % 2].setFill()
                NSRect(x: Double(stripe) * 50, y: 0, width: 26, height: Double.random(in: 120...560, using: &random)).fill()
            }
        case 2:
            for ring in (1...7).reversed() {
                palette[ring % 3].setFill()
                let r = Double(ring) * 46
                NSBezierPath(ovalIn: NSRect(x: 380 - r, y: 240 - r, width: r * 2, height: r * 2)).fill()
            }
        case 3:
            for _ in 0..<26 {
                palette[Int.random(in: 1...2, using: &random)].setFill()
                let s = Double.random(in: 20...150, using: &random)
                NSRect(x: Double.random(in: 0...500, using: &random), y: Double.random(in: 0...500, using: &random), width: s, height: s).fill()
            }
        default:
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: 0))
            path.line(to: NSPoint(x: side, y: 0))
            path.line(to: NSPoint(x: side, y: Double.random(in: 200...520, using: &random)))
            path.line(to: NSPoint(x: 0, y: Double.random(in: 60...300, using: &random)))
            palette[2].setFill()
            path.fill()
        }
        let text = NSAttributedString(string: songs[index].title, attributes: [
            .font: NSFont.systemFont(ofSize: 46, weight: .bold), .foregroundColor: palette[1],
        ])
        text.draw(at: NSPoint(x: 36, y: 520))
        NSGraphicsContext.restoreGraphicsState()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-demo-cover-\(index).png")
        try? bitmap.representation(using: .png, properties: [:])?.write(to: url)
        return url
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

final class DemoSongProvider: SongSourceProviding {
    var currentSong: SourceInfo? {
        SourceInfo(kind: .song, trackID: 1000, title: "雨夜便利店", artist: "林间信号", album: "凌晨三点",
                   albumID: 2000, duration: 48, quality: "lossless")
    }
    var playbackPosition: TimeInterval { 11.2 }
    func pausePlayback() {}

    func fetchCurrentSong(progress: @escaping @Sendable (Double?) -> Void) async throws -> FetchedSong {
        for step in 1...6 {
            try await Task.sleep(for: .milliseconds(60))
            progress(Double(step) / 6)
        }
        let buffer = Self.render(seconds: 48, bpm: 86, tonic: 9, seed: 3)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        try AudioFiles.writeWAV(buffer, to: url)
        let cover = FileManager.default.temporaryDirectory.appendingPathComponent("sampler-demo-cover-0.png")
        return FetchedSong(source: currentSong!, fileURL: url, isTemporary: true, artworkData: try? Data(contentsOf: cover))
    }

    /// Kick, snare, hats, bass and a chord pad: enough spectrum to exercise band colours,
    /// onsets, tempo and key.
    static func render(seconds: Double, bpm: Double, tonic: Int, seed: Int) -> SampleBuffer {
        let rate = 44_100.0
        let step = 60 / bpm / 4
        var random = SeededGenerator(seed: UInt64(seed + 1))
        let root = 55 * pow(2, Double((tonic + 3) % 12) / 12)
        let kicks: Set<Int> = [0, 7, 10], snares: Set<Int> = [4, 12]
        return SampleBuffer(frameCount: Int(seconds * rate), sampleRate: rate, channelCount: 2) { l, r in
            for frame in 0..<Int(seconds * rate) {
                let time = Double(frame) / rate
                let index = Int(time / step)
                let position = index % 16
                let age = time - Double(index) * step
                let section = min(time / 12, 1)
                var value = 0.0
                let lastKick = (0..<16).first { kicks.contains((position - $0 + 16) % 16) } ?? 0
                let kickAge = Double(lastKick) * step + age
                value += sin(2 * .pi * (48 * kickAge + 12 * (1 - exp(-kickAge * 30)))) * exp(-kickAge * 9) * 0.75
                let noise = Double.random(in: -1...1, using: &random)
                let lastSnare = (0..<16).first { snares.contains((position - $0 + 16) % 16) } ?? 0
                let snareAge = Double(lastSnare) * step + age
                value += (noise * 0.35 + sin(2 * .pi * 190 * snareAge) * 0.3) * exp(-snareAge * 18)
                value += position % 2 == 0 ? noise * exp(-age * 70) * 0.22 * section : 0
                value += sin(2 * .pi * root * time) * 0.12
                let chord = [2.0, 2 * pow(2, 3.0 / 12), 2 * pow(2, 7.0 / 12)]
                let pad = chord.reduce(0) { $0 + sin(2 * .pi * root * $1 * time) } * 0.05 * (0.6 + 0.4 * sin(time * 0.8))
                l[frame] = Float(tanh(value + pad))
                r[frame] = Float(tanh(value + pad * 0.7))
            }
        }
    }
}
