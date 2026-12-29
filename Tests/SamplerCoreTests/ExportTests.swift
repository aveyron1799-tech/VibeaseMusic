import Foundation
import SamplerDSP
import Testing
@testable import SamplerCore

private struct ParsedWAV {
    var channels: Int
    var sampleRate: Int
    var bitDepth: Int
    var frameCount: Int
    var data: Data
}

private enum WAVTestError: Error {
    case invalid
}

private func milliseconds(_ duration: Duration) -> Double {
    let components = duration.components
    return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
}

private func parseWAV(_ url: URL) throws -> ParsedWAV {
    let data = try Data(contentsOf: url)
    guard data.count >= 44, String(data: data[0..<4], encoding: .ascii) == "RIFF",
          String(data: data[8..<12], encoding: .ascii) == "WAVE" else { throw WAVTestError.invalid }
    var offset = 12
    var channels = 0
    var sampleRate = 0
    var bitDepth = 0
    var audio = Data()
    while offset + 8 <= data.count {
        let id = String(data: data[offset..<(offset + 4)], encoding: .ascii) ?? ""
        let size = Int(readUInt32LE(data, offset + 4))
        let payloadStart = offset + 8
        let payloadEnd = min(data.count, payloadStart + size)
        if id == "fmt " {
            guard payloadEnd - payloadStart >= 16 else { throw WAVTestError.invalid }
            channels = Int(readUInt16LE(data, payloadStart + 2))
            sampleRate = Int(readUInt32LE(data, payloadStart + 4))
            bitDepth = Int(readUInt16LE(data, payloadStart + 14))
        } else if id == "data" {
            audio = data.subdata(in: payloadStart..<payloadEnd)
            break
        }
        offset = payloadStart + size + (size & 1)
    }
    let bytesPerFrame = channels * max(1, bitDepth / 8)
    guard channels > 0, sampleRate > 0, bitDepth > 0, bytesPerFrame > 0 else { throw WAVTestError.invalid }
    return ParsedWAV(channels: channels, sampleRate: sampleRate, bitDepth: bitDepth,
                     frameCount: audio.count / bytesPerFrame, data: audio)
}

private func readUInt16LE(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
}

private func readUInt32LE(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
        | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
}

private func maximumSample(_ wav: ParsedWAV) -> Float {
    let bytes = wav.bitDepth / 8
    guard bytes > 0, wav.channels > 0 else { return 0 }
    var maximum: Float = 0
    var index = 0
    while index + bytes <= wav.data.count {
        let value: Int32
        if bytes == 2 {
            value = Int32(Int16(bitPattern: readUInt16LE(wav.data, index)))
        } else {
            let raw = Int32(wav.data[index]) | Int32(wav.data[index + 1]) << 8 | Int32(wav.data[index + 2]) << 16
            value = (raw & 0x80_0000) != 0 ? raw | ~0xFF_FFFF : raw
        }
        let scale: Float = bytes == 2 ? 32_767 : 8_388_607
        maximum = max(maximum, abs(Float(value) / scale))
        index += bytes
    }
    return maximum
}

private func runAfInfo(_ url: URL) throws -> (status: Int32, output: String) {
    let executable = "/usr/bin/afinfo"
    guard FileManager.default.isExecutableFile(atPath: executable) else { return (0, "") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = [url.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

private final class ExportTestProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []

    func append(_ value: Double) {
        lock.lock()
        storage.append(value)
        lock.unlock()
    }

    var values: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

private func testBuffer(frames: Int = 48_000, frequency: Double = 220) -> SampleBuffer {
    SampleBuffer(frameCount: frames, sampleRate: 48_000, channelCount: 2) { left, right in
        for frame in 0..<frames {
            let value = Float(sin(2 * .pi * frequency * Double(frame) / 48_000) * 0.25)
            left[frame] = value
            right[frame] = value
        }
    }
}

private func kernelRendersSound() -> Bool {
    guard let engine = sd_create(48_000, 64) else { return false }
    defer { sd_destroy(engine) }
    let buffer = testBuffer(frames: 4_096)
    sd_set_pad_buffer(engine, 0, buffer.left, buffer.right, 4_096, 48_000, 1)
    var params = KernelMapping.params(PadSettings())
    params.startFrame = 0
    params.endFrame = 4_096
    withUnsafePointer(to: &params) { sd_set_pad_params(engine, 0, $0) }
    var master = KernelMapping.master(MasterSettings())
    sd_set_master(engine, &master)
    sd_play(engine, 0)
    sd_trigger(engine, UInt32(SD_LANE_UI), 0, 1, 0)
    var left = [Float](repeating: 0, count: 2_048)
    var right = [Float](repeating: 0, count: 2_048)
    left.withUnsafeMutableBufferPointer { leftBuffer in
        right.withUnsafeMutableBufferPointer { rightBuffer in
            sd_render(engine, leftBuffer.baseAddress!, rightBuffer.baseAddress!, 2_048)
        }
    }
    return zip(left, right).contains { abs($0) > 1e-6 || abs($1) > 1e-6 }
}

private func addPads(_ project: inout SamplerProject, buffer: SampleBuffer,
                     pads: [Int]) -> [Int: PadRenderSource] {
    var sources: [Int: PadRenderSource] = [:]
    for pad in pads {
        project.pads[pad].startFrame = 0
        project.pads[pad].endFrame = buffer.frameCount
        project.pads[pad].label = "Pad \(pad + 1)"
        let params = KernelMapping.params(project.pads[pad])
        sources[pad] = PadRenderSource(buffer: buffer, params: SDPadParamsBox(params),
                                       name: "Sample \(pad + 1)")
    }
    return sources
}

private func makeTempDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("vibease-export-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func wavWriterWritesValid16And24BitPCM() throws {
    let sampleRate = 48_000.0
    var buffer = testBuffer(frames: 48_000)
    for bits in [16, 24] {
        let directory = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("probe-\(bits).wav")
        buffer = testBuffer(frames: 48_000)
        try AudioFiles.writeWAV(buffer, to: url, bitDepth: bits)
        let wav = try parseWAV(url)
        #expect(wav.channels == 2)
        #expect(wav.sampleRate == Int(sampleRate))
        #expect(wav.bitDepth == bits)
        #expect(wav.frameCount == buffer.frameCount)
        #expect(maximumSample(wav) > 0.2)
        let decoded = try AudioFiles.decode(url)
        #expect(decoded.frameCount == buffer.frameCount)
        #expect(decoded.sampleRate == sampleRate)
        #expect(decoded.channelCount == 2)
        let tolerance: Float = bits == 16 ? 1e-3 : 1e-6
        #expect(abs(decoded.left[100] - buffer.left[100]) < tolerance)
        #expect(abs(decoded.right[200] - buffer.right[200]) < tolerance)
        let info = try runAfInfo(url)
        if !info.output.isEmpty {
            #expect(info.status == 0, "afinfo failed: \(info.output)")
            #expect(info.output.contains("48000 Hz"))
            #expect(info.output.contains("Int\(bits)") || info.output.contains("I\(bits)"))
            #expect(info.output.contains("2 ch"))
        }
        try AudioFiles.writeWAV(buffer, to: url, bitDepth: bits)
        #expect(try parseWAV(url).frameCount == buffer.frameCount)
        let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #expect(contents == ["probe-\(bits).wav"])
    }
}

@Test func exportWritesCorrectLengthNamesAndFolders() async throws {
    let destination = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }

    var project = SamplerProject(name: "..Bad/Name:Project...", bpm: 120)
    project.patterns[0].bars = 1
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 0, duration: 240, velocity: 0.8),
        NoteEvent(pad: 1, tick: 480, duration: 240, velocity: 0.7),
    ]
    let buffer = testBuffer()
    var sources = addPads(&project, buffer: buffer, pads: [0, 1])
    sources[0]?.name = "../Snare:Hit"
    sources[1]?.name = "Kick"
    project.pads[2].startFrame = 0
    project.pads[2].endFrame = buffer.frameCount
    sources[2] = PadRenderSource(
        buffer: buffer, params: SDPadParamsBox(KernelMapping.params(project.pads[2])),
        name: "Unused"
    )

    let progress = ExportTestProgress()
    let request = ExportRequest(range: .pattern(project.patterns[0].id, loops: 2),
                                outputs: [.mix, .stems], sampleRate: 44_100, bitDepth: 16,
                                includesTail: false, normalizes: false)
    let clock = ContinuousClock()
    let exportStart = clock.now
    let files = try await ProjectExporter.export(
        project, pads: sources, request: request, to: destination
    ) { progress.append($0) }
    let exportElapsed = clock.now - exportStart

    let folder = try #require(files.first?.deletingLastPathComponent())
    #expect(folder.lastPathComponent == "Bad-Name-Project")
    #expect(!folder.lastPathComponent.contains("/"))
    #expect(!folder.lastPathComponent.contains(":"))
    #expect(!folder.lastPathComponent.hasPrefix("."))
    #expect(files.count == 3)

    let names = files.map(\.lastPathComponent).sorted()
    #expect(names.contains("混音.wav"))
    #expect(names.contains { $0.hasPrefix("01 ") && $0.hasSuffix(".wav") })
    #expect(names.contains { $0.hasPrefix("02 ") && $0.hasSuffix(".wav") })
    #expect(!names.contains { $0.hasPrefix("03 ") })
    #expect(names.allSatisfy { !$0.contains("/") && !$0.contains(":") })

    let expectedFrames = Int((4.0 * 44_100).rounded())
    for url in files {
        let wav = try parseWAV(url)
        #expect(wav.channels == 2)
        #expect(wav.sampleRate == 44_100)
        #expect(wav.bitDepth == 16)
        #expect(wav.frameCount == expectedFrames)
        let info = try runAfInfo(url)
        if !info.output.isEmpty {
            #expect(info.status == 0, "afinfo failed for \(url.lastPathComponent): \(info.output)")
            #expect(info.output.contains("44100 Hz"))
        }
    }

    let values = progress.values
    #expect(values.first == 0)
    #expect(values.last == 1)
    #expect(zip(values, values.dropFirst()).allSatisfy { $0.0 <= $0.1 })
    print(String(format: "export_ms=%.1f frames=%d files=%d",
                 milliseconds(exportElapsed), expectedFrames, files.count))

    let second = try await ProjectExporter.export(
        project, pads: sources, request: request, to: destination
    ) { _ in }
    #expect(second.first?.deletingLastPathComponent().lastPathComponent == "Bad-Name-Project 2")
    let entries = try FileManager.default.contentsOfDirectory(atPath: destination.path)
    #expect(entries.allSatisfy { !$0.hasPrefix(".") })

    var usedNames = Set<String>()
    let firstDuplicate = ExportFileNames.uniqueFileName(base: "01 Snare", extension: "wav",
                                                        used: &usedNames)
    let secondDuplicate = ExportFileNames.uniqueFileName(base: "01 Snare", extension: "wav",
                                                         used: &usedNames)
    #expect(firstDuplicate == "01 Snare.wav")
    #expect(secondDuplicate == "01 Snare 2.wav")

    var longProject = SamplerProject(name: String(repeating: "名", count: 300), bpm: 120)
    longProject.patterns[0].events = [NoteEvent(pad: 0, tick: 0)]
    var longSources = addPads(&longProject, buffer: buffer, pads: [0])
    longSources[0]?.name = String(repeating: "鼓", count: 300)
    let longFiles = try await ProjectExporter.export(
        longProject, pads: longSources,
        request: ExportRequest(range: .pattern(longProject.patterns[0].id, loops: 1),
                               outputs: [.stems], includesTail: false),
        to: destination
    ) { _ in }
    #expect(longFiles.count == 1)
    #expect(longFiles[0].lastPathComponent.utf8.count < 255)
    #expect(longFiles[0].deletingLastPathComponent().lastPathComponent.utf8.count < 255)
}

@Test func exportRespectsMuteSoloAndExactTailLength() async throws {
    let destination = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    var project = SamplerProject(name: "Mixdown", bpm: 120)
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 0, duration: 240),
        NoteEvent(pad: 1, tick: 480, duration: 240),
    ]
    let buffer = testBuffer()
    let sources = addPads(&project, buffer: buffer, pads: [0, 1])
    project.pads[0].solo = true

    let files = try await ProjectExporter.export(
        project, pads: sources,
        request: ExportRequest(range: .pattern(project.patterns[0].id, loops: 1),
                               outputs: [.mix, .stems], sampleRate: 48_000, bitDepth: 24,
                               includesTail: false, normalizes: false),
        to: destination
    ) { _ in }
    #expect(files.count == 2)
    let names = files.map(\.lastPathComponent).sorted()
    #expect(names.contains("混音.wav"))
    #expect(names.contains { $0.hasPrefix("01 ") })
    #expect(!names.contains { $0.hasPrefix("02 ") })
    let mix = try parseWAV(try #require(files.first { $0.lastPathComponent == "混音.wav" }))
    let stem = try parseWAV(try #require(files.first { $0.lastPathComponent.hasPrefix("01 ") }))
    #expect(mix.frameCount == Int((2.0 * 48_000).rounded()))
    #expect(stem.frameCount == mix.frameCount)
}

@Test
func exportNormalizesMixAndStemsWithOneCommonGainWhenKernelHasSound() async throws {
    let destination = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    var project = SamplerProject(name: "Normalized", bpm: 120)
    project.master.compressor = 0
    project.master.limiter = false
    project.pads[0].delaySend = 0.2
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 0, duration: 240, velocity: 1),
        NoteEvent(pad: 1, tick: 480, duration: 240, velocity: 0.8),
    ]
    let buffer = testBuffer()
    let sources = addPads(&project, buffer: buffer, pads: [0, 1])
    let files = try await ProjectExporter.export(
        project, pads: sources,
        request: ExportRequest(range: .pattern(project.patterns[0].id, loops: 1),
                               outputs: [.mix, .stems], sampleRate: 48_000, bitDepth: 24,
                               includesTail: false, normalizes: true),
        to: destination
    ) { _ in }
    let mixURL = try #require(files.first { $0.lastPathComponent == "混音.wav" })
    let stemURLs = files.filter { $0.lastPathComponent != "混音.wav" }
    let mix = try parseWAV(mixURL)
    let peak = maximumSample(mix)
    #expect(abs(peak - pow(10, -1.0 / 20.0)) < 0.002)
    for url in stemURLs {
        let stem = try parseWAV(url)
        #expect(stem.frameCount == mix.frameCount)
        #expect(maximumSample(stem) <= peak + 0.0001)
    }
}

@Test
func exportIncludesTailWhenKernelHasSound() async throws {
    let destination = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    var project = SamplerProject(name: "Tail", bpm: 120)
    project.pads[0].reverbSend = 0.8
    project.master.reverbSize = 0.8
    project.master.delayFeedback = 0.5
    project.patterns[0].events = [NoteEvent(pad: 0, tick: 0)]
    let buffer = testBuffer()
    let sources = addPads(&project, buffer: buffer, pads: [0])
    let files = try await ProjectExporter.export(
        project, pads: sources,
        request: ExportRequest(range: .pattern(project.patterns[0].id, loops: 1),
                               outputs: [.mix], sampleRate: 48_000, bitDepth: 16,
                               includesTail: true, normalizes: false),
        to: destination
    ) { _ in }
    let wav = try parseWAV(try #require(files.first))
    let musical = Int((2.0 * 48_000).rounded())
    #expect(wav.frameCount > musical)
    #expect(wav.frameCount <= musical + Int((8.0 * 48_000).rounded()))
}

@Test func exportFailureAndCancellationLeaveNothingBehind() async throws {
    let root = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    var project = SamplerProject(name: "Failure", bpm: 120)
    project.patterns[0].events = [NoteEvent(pad: 0, tick: 0, probability: 0)]
    let buffer = testBuffer()
    let sources = addPads(&project, buffer: buffer, pads: [0])

    let failedDestination = root.appendingPathComponent("failed", isDirectory: true)
    await #expect(throws: ExportError.self) {
        _ = try await ProjectExporter.export(
            project, pads: sources,
            request: ExportRequest(range: .pattern(project.patterns[0].id, loops: 1),
                                   outputs: [.mix, .midi], includesTail: false),
            to: failedDestination
        ) { _ in }
    }
    #expect(!FileManager.default.fileExists(atPath: failedDestination.path),
            "failed export left files behind")

    var cancelProject = project
    cancelProject.patterns[0].events = [NoteEvent(pad: 0, tick: 0)]
    let cancelDestination = root.appendingPathComponent("cancelled", isDirectory: true)
    let task = Task {
        try await ProjectExporter.export(
            cancelProject, pads: sources,
            request: ExportRequest(range: .pattern(cancelProject.patterns[0].id, loops: 2),
                                   outputs: [.mix], includesTail: false),
            to: cancelDestination
        ) { value in
            if value == 0 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
    }
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
    #expect(!FileManager.default.fileExists(atPath: cancelDestination.path),
            "cancelled export left files behind")
}

@Test func exportStemsSumToLinearMixWithSharedChokeGroup() async throws {
    let destination = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: destination) }
    var project = SamplerProject(name: "ChokeSum", bpm: 120)
    project.master.compressor = 0
    project.master.limiter = false
    project.master.gainDb = 0
    project.pads[0].chokeGroup = 1
    project.pads[1].chokeGroup = 1
    project.pads[0].delaySend = 0.25
    project.pads[1].reverbSend = 0.25
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 0, duration: 960, velocity: 1),
        NoteEvent(pad: 1, tick: 240, duration: 240, velocity: 0.9),
    ]
    let longBuf = SampleBuffer(frameCount: 48_000, sampleRate: 48_000, channelCount: 2) { l, r in
        for i in 0..<48_000 {
            let v = 0.35 * sin(2 * Float.pi * 220 * Float(i) / 48_000)
            l[i] = v
            r[i] = v * 0.8
        }
    }
    let sources = addPads(&project, buffer: longBuf, pads: [0, 1])
    let files = try await ProjectExporter.export(
        project, pads: sources,
        request: ExportRequest(range: .pattern(project.patterns[0].id, loops: 1),
                               outputs: [.mix, .stems], sampleRate: 48_000, bitDepth: 24,
                               includesTail: false, normalizes: false),
        to: destination
    ) { _ in }
    let mixURL = try #require(files.first { $0.lastPathComponent == "混音.wav" })
    let stem0URL = try #require(files.first { $0.lastPathComponent.hasPrefix("01 ") })
    let stem1URL = try #require(files.first { $0.lastPathComponent.hasPrefix("02 ") })
    let mix = try AudioFiles.decode(mixURL)
    let stem0 = try AudioFiles.decode(stem0URL)
    let stem1 = try AudioFiles.decode(stem1URL)
    #expect(mix.frameCount == stem0.frameCount && mix.frameCount == stem1.frameCount)
    var err = 0.0
    var ref = 0.0
    for i in 0..<mix.frameCount {
        let dl = Double(mix.left[i]) - (Double(stem0.left[i]) + Double(stem1.left[i]))
        let dr = Double(mix.right[i]) - (Double(stem0.right[i]) + Double(stem1.right[i]))
        err += dl * dl + dr * dr
        ref += Double(mix.left[i]) * Double(mix.left[i]) + Double(mix.right[i]) * Double(mix.right[i])
    }
    let errorDb = 10.0 * log10(max(err, 1e-30) / max(ref, 1e-30))
    #expect(errorDb < -90)
}

@Test func midiSwingMatchesKernelOnNudgedNotesAndSkipsZeroVelocity() throws {
    #expect(ExportPlanBuilder.swungTick(0, swing: 0.625) == 0)
    #expect(ExportPlanBuilder.swungTick(60, swing: 0.625) == 75)
    #expect(ExportPlanBuilder.swungTick(240, swing: 0.625) == 300)
    #expect(ExportPlanBuilder.swungTick(300, swing: 0.625) == 345)
    #expect(ExportPlanBuilder.swungTick(360, swing: 0.625) == 390)
    #expect(ExportPlanBuilder.swungTick(480, swing: 0.625) == 480)

    var project = SamplerProject(name: "NudgeRatchet", bpm: 120)
    project.swing = 0.625
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 300, duration: 250, velocity: 0.8, ratchet: 6),
        NoteEvent(pad: 1, tick: 0, duration: 240, velocity: 0.0),
    ]
    let midi = try ProjectExporter.midiFile(
        project, range: .pattern(project.patterns[0].id, loops: 1), padNames: [0: "Hat", 1: "Silent"]
    )
    let parsed = try parseMIDI(midi)
    // Pad 1 had velocity 0 and should be skipped -> only tempo track + pad 0 track.
    #expect(parsed.tracks.count == 2)
    let track = parsed.tracks[1]
    #expect(track.noteOns.count == 6)
    #expect(track.noteOns.first?.tick == 345)
    // Ensure consecutive ratchets never overlap (noteOff[i] <= noteOn[i+1]).
    for i in 0..<(track.noteOns.count - 1) {
        #expect(track.noteOffs[i].tick <= track.noteOns[i + 1].tick)
    }
}

private struct MIDIParsedTrack {
    var name: String?
    var tempo: Int?
    var endTick: Int
    var noteOns: [(tick: Int, note: Int, velocity: Int)]
    var noteOffs: [(tick: Int, note: Int)]
}

private struct MIDIParsedFile {
    var format: Int
    var division: Int
    var tracks: [MIDIParsedTrack]
}

private func parseMIDI(_ data: Data) throws -> MIDIParsedFile {
    guard data.count >= 14, String(data: data[0..<4], encoding: .ascii) == "MThd" else {
        throw WAVTestError.invalid
    }
    guard readUInt32BE(data, 4) == 6 else { throw WAVTestError.invalid }
    let format = Int(readUInt16BE(data, 8))
    let trackCount = Int(readUInt16BE(data, 10))
    let division = Int(readUInt16BE(data, 12))
    var offset = 14
    var tracks: [MIDIParsedTrack] = []
    for _ in 0..<trackCount {
        guard offset + 8 <= data.count,
              String(data: data[offset..<(offset + 4)], encoding: .ascii) == "MTrk" else {
            throw WAVTestError.invalid
        }
        let length = Int(readUInt32BE(data, offset + 4))
        let start = offset + 8
        let end = start + length
        guard end <= data.count else { throw WAVTestError.invalid }
        var position = start
        var tick = 0
        var name: String?
        var tempo: Int?
        var noteOns: [(Int, Int, Int)] = []
        var noteOffs: [(Int, Int)] = []
        var runningStatus: UInt8 = 0
        while position < end {
            let (delta, deltaBytes) = readVLQ(data, position)
            position += deltaBytes
            tick += Int(delta)
            guard position < end else { throw WAVTestError.invalid }
            var status = data[position]
            if status & 0x80 != 0 {
                position += 1
            } else {
                status = runningStatus
            }
            if status == 0xFF {
                guard position < end else { throw WAVTestError.invalid }
                let type = data[position]
                position += 1
                let (metaLength, lengthBytes) = readVLQ(data, position)
                position += lengthBytes
                let payloadEnd = position + Int(metaLength)
                guard payloadEnd <= end else { throw WAVTestError.invalid }
                if type == 0x03 {
                    name = String(data: data[position..<payloadEnd], encoding: .utf8)
                } else if type == 0x51, metaLength == 3 {
                    tempo = Int(data[position]) << 16 | Int(data[position + 1]) << 8 | Int(data[position + 2])
                }
                position = payloadEnd
                if type == 0x2F { break }
            } else {
                runningStatus = status
                guard position + 2 <= end else { throw WAVTestError.invalid }
                let note = Int(data[position])
                let velocity = Int(data[position + 1])
                position += 2
                if status & 0xF0 == 0x90, velocity > 0 {
                    noteOns.append((tick, note, velocity))
                } else if status & 0xF0 == 0x80 || status & 0xF0 == 0x90 {
                    noteOffs.append((tick, note))
                }
            }
        }
        tracks.append(MIDIParsedTrack(name: name, tempo: tempo, endTick: tick,
                                      noteOns: noteOns.map { ($0.0, $0.1, $0.2) },
                                      noteOffs: noteOffs.map { ($0.0, $0.1) }))
        offset = end
    }
    return MIDIParsedFile(format: format, division: division, tracks: tracks)
}

private func readUInt16BE(_ data: Data, _ offset: Int) -> UInt16 {
    UInt16(data[offset]) << 8 | UInt16(data[offset + 1])
}

private func readUInt32BE(_ data: Data, _ offset: Int) -> UInt32 {
    UInt32(data[offset]) << 24 | UInt32(data[offset + 1]) << 16
        | UInt32(data[offset + 2]) << 8 | UInt32(data[offset + 3])
}

private func readVLQ(_ data: Data, _ offset: Int) -> (value: UInt32, bytes: Int) {
    var value: UInt32 = 0
    var index = offset
    for _ in 0..<4 {
        guard index < data.count else { break }
        let byte = data[index]
        index += 1
        value = (value << 7) | UInt32(byte & 0x7F)
        if byte & 0x80 == 0 { break }
    }
    return (value, index - offset)
}

@Test func midiFileMatchesIndependentParser() throws {
    var project = SamplerProject(name: "MIDI", bpm: 120)
    project.swing = 0.75
    project.patterns[0].bars = 1
    project.patterns[0].events = [
        NoteEvent(pad: 0, tick: 0, duration: 240, velocity: 0.8),
        NoteEvent(pad: 0, tick: 240, duration: 240, velocity: 0.6),
        NoteEvent(pad: 1, tick: 480, duration: 480, velocity: 0.75),
        NoteEvent(pad: 1, tick: 960, duration: 240, probability: 0),
        NoteEvent(pad: 2, tick: 1440, duration: 240, velocity: 0.5, ratchet: 2),
    ]
    let patternB = Pattern(name: "B", bars: 1, events: [
        NoteEvent(pad: 1, tick: 0, duration: 240, velocity: 0.9),
    ])
    project.patterns.append(patternB)
    project.arrangement = [
        SongSection(patternID: project.patterns[0].id, repeats: 2),
        SongSection(patternID: patternB.id, repeats: 1, mutedPads: [1]),
    ]

    let data = try ProjectExporter.midiFile(
        project, range: .song, padNames: [0: "底鼓", 1: "军鼓", 2: "拍手"]
    )
    #expect(data == (try ProjectExporter.midiFile(
        project, range: .song, padNames: [0: "底鼓", 1: "军鼓", 2: "拍手"]
    )))
    let midi = try parseMIDI(data)
    #expect(midi.format == 1)
    #expect(midi.division == 960)
    #expect(midi.tracks.count == 4)
    #expect(midi.tracks[0].tempo == 500_000)
    #expect(midi.tracks[0].endTick == 11_520)

    let pad0 = try #require(midi.tracks.first { $0.name == "底鼓" })
    #expect(pad0.name == "底鼓")
    #expect(pad0.noteOns.map { $0.tick } == [0, 360, 3_840, 4_200])
    #expect(pad0.noteOns.allSatisfy { $0.note == 36 })
    #expect(pad0.noteOns.map { $0.velocity } == [102, 76, 102, 76])
    #expect(pad0.noteOffs.map { $0.tick } == [240, 600, 4_080, 4_440])
    #expect(pad0.endTick == 11_520)

    let pad1 = try #require(midi.tracks.first { $0.name == "军鼓" })
    #expect(pad1.noteOns.map { $0.tick } == [480, 4_320])
    #expect(pad1.noteOns.allSatisfy { $0.note == 37 })
    #expect(pad1.noteOffs.map { $0.tick } == [960, 4_800])

    let pad2 = try #require(midi.tracks.first { $0.name == "拍手" })
    #expect(pad2.noteOns.map { $0.tick } == [1_440, 1_560, 5_280, 5_400])
    #expect(pad2.noteOns.allSatisfy { $0.note == 38 })
    #expect(pad2.noteOffs.map { $0.tick } == [1_560, 1_680, 5_400, 5_520])

    let looped = try parseMIDI(try ProjectExporter.midiFile(
        project, range: .pattern(project.patterns[0].id, loops: 2), padNames: [:]
    ))
    #expect(looped.tracks[0].endTick == 7_680)
    let loopedPad0 = try #require(looped.tracks.first { ($0.noteOns.first?.note ?? 0) == 36 })
    #expect(loopedPad0.noteOns.map { $0.tick } == [0, 360, 3_840, 4_200])

    var probabilistic = project
    probabilistic.arrangement = []
    probabilistic.patterns[0].events = (0..<8).map {
        NoteEvent(pad: 3, tick: $0 * 240, probability: 0.5)
    }
    let first = try ProjectExporter.midiFile(
        probabilistic, range: .pattern(probabilistic.patterns[0].id, loops: 1), padNames: [:]
    )
    let second = try ProjectExporter.midiFile(
        probabilistic, range: .pattern(probabilistic.patterns[0].id, loops: 1), padNames: [:]
    )
    #expect(first == second)

    var empty = project
    empty.arrangement = []
    #expect(throws: ExportError.self) {
        _ = try ProjectExporter.midiFile(empty, range: .song, padNames: [:])
    }

    var muted = project
    muted.arrangement = []
    muted.pads[0].mute = true
    let mutedMidi = try parseMIDI(try ProjectExporter.midiFile(
        muted, range: .pattern(muted.patterns[0].id, loops: 1), padNames: [:]
    ))
    #expect(mutedMidi.tracks.allSatisfy { track in
        track.noteOns.allSatisfy { $0.note != 36 }
    })

    var soloed = project
    soloed.arrangement = []
    soloed.pads[1].solo = true
    let soloedMidi = try parseMIDI(try ProjectExporter.midiFile(
        soloed, range: .pattern(soloed.patterns[0].id, loops: 1), padNames: [1: "军鼓"]
    ))
    let soloTrack = try #require(soloedMidi.tracks.first { $0.name == "军鼓" })
    #expect(soloTrack.noteOns.allSatisfy { $0.note == 37 })
    #expect(soloedMidi.tracks.dropFirst().allSatisfy { $0.name == "军鼓" })
}
