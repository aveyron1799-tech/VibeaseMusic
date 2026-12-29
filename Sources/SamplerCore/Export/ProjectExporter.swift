import Foundation
import Accelerate
import SamplerDSP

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
        try Task.checkCancellation()
        guard !request.outputs.isEmpty,
              request.sampleRate.isFinite, request.sampleRate > 0,
              request.bitDepth == 16 || request.bitDepth == 24 else {
            throw ExportError.nothingToRender
        }

        let plan = try ExportPlanBuilder.build(project, range: request.range)
        let master = KernelMapping.master(project.master)
        var stemMaster = master
        stemMaster.compressor = 0
        stemMaster.limiter = false

        let activePads = activePads(project: project, pads: pads, plan: plan)
        let stemPads = activePads.keys.sorted().filter { padPlays($0, plan: plan) }
        let wantsMix = request.outputs.contains(.mix)
        let wantsStems = request.outputs.contains(.stems)
        let wantsMIDI = request.outputs.contains(.midi)

        if wantsMix || wantsStems {
            guard !activePads.isEmpty else { throw ExportError.nothingToRender }
            if wantsStems && !wantsMix && stemPads.isEmpty {
                throw ExportError.nothingToRender
            }
        }

        let musicalFrames = Int((Double(plan.totalTicks) / Double(SamplerConstants.ppq)
            * 60.0 / project.bpm * request.sampleRate).rounded())
        guard musicalFrames > 0 || !(wantsMix || wantsStems) else {
            throw ExportError.nothingToRender
        }

        let reporter = ExportProgressReporter(callback: progress)
        reporter.report(0)
        let fileManager = FileManager.default
        let directoryExisted = fileManager.fileExists(atPath: directory.path)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw ExportError.destinationUnwritable(directory.path)
        }
        let temporary = directory.appendingPathComponent(".vibease-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: temporary, withIntermediateDirectories: true)
        } catch {
            if !directoryExisted { try? fileManager.removeItem(at: directory) }
            throw ExportError.destinationUnwritable(directory.path)
        }
        var moved = false
        defer {
            if !moved {
                try? fileManager.removeItem(at: temporary)
                if !directoryExisted,
                   let contents = try? fileManager.contentsOfDirectory(atPath: directory.path),
                   contents.isEmpty {
                    try? fileManager.removeItem(at: directory)
                }
            }
        }

        let fileCount = (wantsMix ? 1 : 0) + (wantsStems ? stemPads.count : 0) + (wantsMIDI ? 1 : 0)
        guard fileCount > 0 else { throw ExportError.nothingToRender }
        var completedFiles = 0
        var relativeFiles: [String] = []
        var usedNames = Set<String>()

        var commonGain = 1.0
        var sections: [SDSection] = []
        switch request.range {
        case .pattern(let id, let loops):
            guard let slot = project.patternIndex(id) else { throw ExportError.nothingToRender }
            var section = SDSection()
            section.patternSlot = UInt32(slot)
            section.repeats = UInt32(loops)
            section.mutedPads = 0
            sections = [section]
        case .song:
            sections = KernelMapping.sections(project)
        }

        if wantsMix || wantsStems {
            let audioEstimate = musicalFrames + (request.includesTail ? Int((request.sampleRate * 8).rounded()) : 0)
            let renderUnits = 1 + (wantsStems ? stemPads.count : 0)
            let mixSources = normalizedSources(activePads)
            let rendered = try await renderAudio(
                project: project, sources: mixSources, patterns: plan.patterns,
                sections: sections, master: master, sampleRate: request.sampleRate,
                musicalFrames: musicalFrames, fixedTotalFrames: nil,
                includesTail: request.includesTail
            ) { frames in
                let completed = Double(frames) / Double(max(1, audioEstimate))
                reporter.report(0.85 * min(1, completed / Double(renderUnits)))
            }
            if request.normalizes {
                commonGain = normalizationGain(for: rendered.buffer)
            }
            let normalizedMix = applyGain(rendered.buffer, gain: commonGain)

            if wantsMix {
                let name = String(localized: "混音.wav")
                usedNames.insert(name.lowercased())
                let url = temporary.appendingPathComponent(name)
                do {
                    try PCMWAV.write(normalizedMix, range: 0..<normalizedMix.frameCount,
                                     to: url, bitDepth: request.bitDepth)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    throw ExportError.destinationUnwritable(url.path)
                }
                relativeFiles.append(name)
                completedFiles += 1
                reporter.report(0.85 + 0.13 * Double(completedFiles) / Double(fileCount))
            }

            if wantsStems {
                for (index, pad) in stemPads.enumerated() {
                    try Task.checkCancellation()
                    guard let source = activePads[pad] else { continue }
                    // Load all active pads into the stem kernel with non-target gains zeroed so
                    // shared choke groups, voice stealing and probability remain identical to mix.
                    var stemSources: [Int: PadRenderSource] = [:]
                    stemSources.reserveCapacity(mixSources.count)
                    for (otherPad, otherSource) in mixSources {
                        var params = otherSource.params.value
                        params.mute = false
                        params.solo = false
                        if otherPad != pad {
                            params.gain = 0
                        }
                        if params.endFrame <= params.startFrame {
                            params.startFrame = 0
                            params.endFrame = Double(otherSource.buffer.frameCount)
                        }
                        stemSources[otherPad] = PadRenderSource(
                            buffer: otherSource.buffer, params: SDPadParamsBox(params),
                            name: otherSource.name, isStretched: otherSource.isStretched
                        )
                    }
                    let stemRendered = try await renderAudio(
                        project: project, sources: stemSources, patterns: plan.patterns,
                        sections: sections, master: stemMaster, sampleRate: request.sampleRate,
                        musicalFrames: musicalFrames, fixedTotalFrames: rendered.buffer.frameCount,
                        includesTail: false
                    ) { frames in
                        let unitBase = 1 + index
                        let completed = Double(unitBase) + Double(frames) / Double(max(1, audioEstimate))
                        reporter.report(0.85 * min(1, completed / Double(renderUnits)))
                    }
                    let stem = applyGain(stemRendered.buffer, gain: commonGain)
                    let padNumber = pad + 1
                    let prefix = padNumber < 10 ? "0\(padNumber)" : "\(padNumber)"
                    let base = ExportFileNames.component(
                        source.name, fallback: String(localized: "打击垫 \(padNumber)")
                    )
                    let name = ExportFileNames.uniqueFileName(
                        base: "\(prefix) \(base)", extension: "wav", used: &usedNames
                    )
                    let url = temporary.appendingPathComponent(name)
                    do {
                        try PCMWAV.write(stem, range: 0..<stem.frameCount,
                                         to: url, bitDepth: request.bitDepth)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        throw ExportError.destinationUnwritable(url.path)
                    }
                    relativeFiles.append(name)
                    completedFiles += 1
                    reporter.report(0.85 + 0.13 * Double(completedFiles) / Double(fileCount))
                }
            }
        }

        if wantsMIDI {
            try Task.checkCancellation()
            var names: [Int: String] = [:]
            for (pad, source) in pads { names[pad] = source.name }
            let data: Data
            do {
                data = try midiFile(project, range: request.range, padNames: names)
            } catch let error as ExportError {
                throw error
            }
            let name = ExportFileNames.uniqueFileName(base: String(localized: "MIDI"), extension: "mid",
                                                      used: &usedNames)
            let url = temporary.appendingPathComponent(name)
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                throw ExportError.destinationUnwritable(url.path)
            }
            relativeFiles.append(name)
            completedFiles += 1
            reporter.report(0.85 + 0.13 * Double(completedFiles) / Double(fileCount))
        }

        try Task.checkCancellation()
        reporter.report(0.99)
        let folderBase = ExportFileNames.component(
            project.name, fallback: String(localized: "未命名工程")
        )
        let finalFolder = ExportFileNames.uniqueFolder(base: folderBase, in: directory)
        do {
            try fileManager.moveItem(at: temporary, to: finalFolder)
        } catch {
            throw ExportError.destinationUnwritable(finalFolder.path)
        }
        moved = true
        reporter.report(1)
        return relativeFiles.map { finalFolder.appendingPathComponent($0) }
    }

    /// Standard MIDI file, type 1, 960 PPQ: tempo track plus one named track per used pad.
    /// Pads map to notes 36 + pad; swing is baked in; probability below 1 exports as played
    /// once with the fixed export seed.
    public static func midiFile(_ project: SamplerProject, range: ExportRequest.Range,
                                padNames: [Int: String]) throws -> Data {
        try MIDIExport.data(project: project, range: range, padNames: padNames)
    }
}

private final class ExportProgressReporter: @unchecked Sendable {
    private let callback: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var last = -1.0

    init(callback: @escaping @Sendable (Double) -> Void) {
        self.callback = callback
    }

    func report(_ value: Double) {
        let clamped = min(1, max(0, value.isFinite ? value : 0))
        lock.lock()
        let next = max(last, clamped)
        let shouldCall = next > last
        last = next
        lock.unlock()
        if shouldCall { callback(next) }
    }
}

private struct RenderedAudio {
    var buffer: SampleBuffer
    var renderedFrames: Int
}

private extension ProjectExporter {
    static func activePads(project: SamplerProject, pads: [Int: PadRenderSource],
                           plan: ExportPlan) -> [Int: PadRenderSource] {
        let valid = pads.filter { (0..<SamplerConstants.padCount).contains($0.key) && $0.value.buffer.frameCount > 0 }
        let anySolo = valid.contains { pad, source in
            let settings = project.pads.indices.contains(pad) ? project.pads[pad] : PadSettings()
            return settings.solo || source.params.value.solo
        }
        var result: [Int: PadRenderSource] = [:]
        for (pad, source) in valid {
            let settings = project.pads.indices.contains(pad) ? project.pads[pad] : PadSettings()
            let muted = settings.mute || source.params.value.mute
            let solo = settings.solo || source.params.value.solo
            if muted || (anySolo && !solo) { continue }
            var params = source.params.value
            params.mute = false
            params.solo = false
            if params.endFrame <= params.startFrame {
                params.startFrame = 0
                params.endFrame = Double(source.buffer.frameCount)
            }
            result[pad] = PadRenderSource(
                buffer: source.buffer, params: SDPadParamsBox(params),
                name: source.name, isStretched: source.isStretched
            )
        }
        return result
    }

    static func normalizedSources(_ sources: [Int: PadRenderSource]) -> [Int: PadRenderSource] {
        var result: [Int: PadRenderSource] = [:]
        for (pad, source) in sources {
            var params = source.params.value
            params.mute = false
            params.solo = false
            result[pad] = PadRenderSource(
                buffer: source.buffer, params: SDPadParamsBox(params),
                name: source.name, isStretched: source.isStretched
            )
        }
        return result
    }

    static func padPlays(_ pad: Int, plan: ExportPlan) -> Bool {
        for occurrence in plan.occurrences where !occurrence.mutedPads.contains(pad) {
            let pattern = plan.patterns[occurrence.patternSlot]
            if pattern.events.contains(where: {
                $0.pad == pad && $0.probability > 0 && $0.tick >= 0 && $0.tick < pattern.lengthTicks
            }) {
                return true
            }
        }
        return false
    }

    static func normalizationGain(for buffer: SampleBuffer) -> Double {
        var leftPeak: Float = 0
        var rightPeak: Float = 0
        vDSP_maxmgv(buffer.left, 1, &leftPeak, vDSP_Length(buffer.frameCount))
        vDSP_maxmgv(buffer.right, 1, &rightPeak, vDSP_Length(buffer.frameCount))
        let peak = max(leftPeak, rightPeak)
        guard peak > 1e-9 else { return 1 }
        return pow(10, -1.0 / 20.0) / Double(peak)
    }

    static func applyGain(_ buffer: SampleBuffer, gain: Double) -> SampleBuffer {
        guard abs(gain - 1) > 1e-12 else { return buffer }
        var scale = Float(gain)
        return SampleBuffer(frameCount: buffer.frameCount, sampleRate: buffer.sampleRate,
                            channelCount: buffer.channelCount) { left, right in
            vDSP_vsmul(buffer.left, 1, &scale, left, 1, vDSP_Length(buffer.frameCount))
            if buffer.channelCount == 2 {
                vDSP_vsmul(buffer.right, 1, &scale, right, 1, vDSP_Length(buffer.frameCount))
            }
        }
    }

    static func renderAudio(
        project: SamplerProject, sources: [Int: PadRenderSource], patterns: [Pattern],
        sections: [SDSection], master: SDMasterParams, sampleRate: Double,
        musicalFrames: Int, fixedTotalFrames: Int?, includesTail: Bool,
        onFrames: (Int) -> Void
    ) async throws -> RenderedAudio {
        guard let engine = sd_create(sampleRate, 512) else { throw ExportError.nothingToRender }
        defer { sd_destroy(engine) }

        for (pad, source) in sources.sorted(by: { $0.key < $1.key }) {
            var params = source.params.value
            params.mute = false
            params.solo = false
            if params.endFrame <= params.startFrame {
                params.startFrame = 0
                params.endFrame = Double(source.buffer.frameCount)
            }
            let buffer = source.buffer
            sd_set_pad_buffer(
                engine, UInt32(pad), buffer.left, buffer.right,
                UInt32(min(buffer.frameCount, Int(UInt32.max))), buffer.sampleRate,
                UInt64(pad + 1)
            )
            withUnsafePointer(to: &params) { sd_set_pad_params(engine, UInt32(pad), $0) }
        }

        for slot in 0..<min(patterns.count, SamplerConstants.maxPatterns) {
            let events = KernelMapping.events(patterns[slot])
            if events.isEmpty {
                var emptyEvent = SDEvent()
                sd_set_pattern(engine, UInt32(slot), &emptyEvent, 0, UInt32(patterns[slot].lengthTicks))
            } else {
                events.withUnsafeBufferPointer { pointer in
                    sd_set_pattern(engine, UInt32(slot), pointer.baseAddress,
                                   UInt32(pointer.count), UInt32(patterns[slot].lengthTicks))
                }
            }
        }
        sections.withUnsafeBufferPointer { pointer in
            sd_set_sections(engine, pointer.baseAddress, UInt32(pointer.count))
        }
        sd_set_mode(engine, Int32(SD_MODE_SONG))
        sd_locate_section(engine, 0)
        sd_set_tempo(engine, project.bpm)
        sd_set_swing(engine, Float(project.swing))
        sd_set_seed(engine, ExportPlanBuilder.seed)
        var masterParams = master
        sd_set_master(engine, &masterParams)
        sd_play(engine, 0)

        let blockSize = 512
        let tailFrames = includesTail && fixedTotalFrames == nil
            ? Int((sampleRate * 8).rounded())
            : 0
        let totalRenderFrames = fixedTotalFrames ?? (musicalFrames + tailFrames)
        guard totalRenderFrames > 0 else { throw ExportError.nothingToRender }
        try Task.checkCancellation()

        var left = [Float](repeating: 0, count: totalRenderFrames)
        var right = [Float](repeating: 0, count: totalRenderFrames)
        try left.withUnsafeMutableBufferPointer { leftBuffer in
            try right.withUnsafeMutableBufferPointer { rightBuffer in
                var offset = 0
                while offset < totalRenderFrames {
                    if offset & 0x3FF == 0 { try Task.checkCancellation() }
                    let count = min(blockSize, totalRenderFrames - offset)
                    sd_render(engine, leftBuffer.baseAddress! + offset,
                              rightBuffer.baseAddress! + offset, UInt32(count))
                    offset += count
                    onFrames(count)
                }
            }
        }

        let keepFrames: Int
        if fixedTotalFrames != nil || !includesTail {
            keepFrames = totalRenderFrames
        } else {
            var lastAudible = musicalFrames - 1
            if totalRenderFrames > musicalFrames {
                for index in stride(from: totalRenderFrames - 1, through: musicalFrames, by: -1) {
                    if abs(left[index]) > 1e-6 || abs(right[index]) > 1e-6 {
                        lastAudible = index
                        break
                    }
                }
            }
            keepFrames = max(musicalFrames, lastAudible + 1)
        }
        let buffer = SampleBuffer(frameCount: keepFrames, sampleRate: sampleRate, channelCount: 2) { dstL, dstR in
            left.withUnsafeBufferPointer { dstL.update(from: $0.baseAddress!, count: keepFrames) }
            right.withUnsafeBufferPointer { dstR.update(from: $0.baseAddress!, count: keepFrames) }
        }
        return RenderedAudio(buffer: buffer, renderedFrames: totalRenderFrames)
    }
}
