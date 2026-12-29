import AppKit
import SamplerCore
import SwiftUI

/// Hardware-styled export dialog for stereo mixdown, per-pad stems, and MIDI.
struct ExportSheetView: View {
    let session: SamplerSession

    @Environment(\.dismiss) private var dismiss

    private enum RangeChoice: String, CaseIterable { case pattern, song }

    private static let destinationKey = "sampler.exportDestinationPath"

    @State private var rangeChoice: RangeChoice
    @State private var patternLoops = 2
    @State private var exportMix = true
    @State private var exportStems = false
    @State private var exportMIDI = false
    @State private var sampleRate: Double = 48_000
    @State private var bitDepth = 24
    @State private var includesTail = true
    @State private var normalizes = false
    @State private var destinationURL: URL

    @State private var isExporting = false
    @State private var progress = 0.0
    @State private var exportTask: Task<Void, Never>?
    @State private var exportedFiles: [URL] = []
    @State private var errorMessage: String?

    init(session: SamplerSession) {
        self.session = session
        let initialRange: RangeChoice = (session.page == .arrange && !session.project.arrangement.isEmpty) ? .song : .pattern
        _rangeChoice = State(initialValue: initialRange)
        _destinationURL = State(initialValue: Self.loadSavedDestination())
    }

    private var selectedOutputs: ExportRequest.Output {
        var out = ExportRequest.Output()
        if exportMix { out.insert(.mix) }
        if exportStems { out.insert(.stems) }
        if exportMIDI { out.insert(.midi) }
        return out
    }

    private var includesAudio: Bool { exportMix || exportStems }

    private var exportBars: Int {
        switch rangeChoice {
        case .pattern: return session.selectedPattern.bars * patternLoops
        case .song: return session.project.arrangementBars
        }
    }

    /// Returns a user-facing reason when export cannot proceed, or `nil` when ready.
    private var disabledReason: String? {
        if selectedOutputs.isEmpty {
            return String(localized: "请至少选择一种输出内容（混音、分轨或 MIDI）")
        }
        switch rangeChoice {
        case .pattern:
            let events = session.selectedPattern.events
            if events.isEmpty {
                return String(localized: "当前节奏型没有音符，无法导出")
            }
            if includesAudio {
                let hasLoaded = events.contains { !session.project.pads[$0.pad].isEmpty }
                if !hasLoaded {
                    return String(localized: "当前节奏型涉及的打击垫均未加载采样")
                }
            }
        case .song:
            if session.project.arrangement.isEmpty {
                return String(localized: "编排为空，请先添加片段或切换为导出当前节奏型")
            }
            var audibleEvents: [NoteEvent] = []
            for section in session.project.arrangement {
                guard let pattern = session.project.patterns.first(where: { $0.id == section.patternID }) else { continue }
                audibleEvents.append(contentsOf: pattern.events.filter { !section.mutedPads.contains($0.pad) })
            }
            if audibleEvents.isEmpty {
                return String(localized: "编排中没有可发声的音符")
            }
            if includesAudio {
                let hasLoaded = audibleEvents.contains { !session.project.pads[$0.pad].isEmpty }
                if !hasLoaded {
                    return String(localized: "编排涉及的打击垫均未加载采样")
                }
            }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            VStack(alignment: .leading, spacing: 12) {
                rangeSection
                outputsSection
                audioFormatSection
                destinationSection
            }
            .disabled(isExporting)
            .opacity(isExporting ? 0.65 : 1)

            if isExporting {
                progressSection
            } else if let errorMessage {
                statusBanner(tone: .failure, message: errorMessage)
            } else if !exportedFiles.isEmpty {
                successSection
            } else if let reason = disabledReason {
                statusBanner(tone: .warning, message: reason)
            }

            footer
        }
        .padding(18)
        .frame(width: 520)
        .background { SKChassis() }
        .environment(\.colorScheme, .dark)
        .tint(SK.amber)
        .focusEffectDisabled()
        .onDisappear {
            exportTask?.cancel()
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("导出工程")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SK.ink)
                Text(session.project.name)
                    .font(SK.caption)
                    .foregroundStyle(SK.inkSecondary)
            }
            Spacer(minLength: 8)
            Text("\(exportBars) 小节 · \(SequencerFormat.durationString(bars: exportBars, bpm: session.project.bpm))")
                .font(SK.readout)
                .foregroundStyle(SK.ivory)
                .padding(.horizontal, 10)
                .frame(height: 26)
                .skScreen(radius: 6)
        }
    }

    private var rangeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("导出范围")
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)
            HStack(spacing: 10) {
                SKSegmented(options: RangeChoice.allCases, selection: $rangeChoice, light: SK.amber) { choice in
                    switch choice {
                    case .pattern: return String(localized: "当前节奏型")
                    case .song: return String(localized: "整首编排")
                    }
                }
                .accessibilityLabel("导出范围")

                Spacer(minLength: 8)

                if rangeChoice == .pattern {
                    HStack(spacing: 6) {
                        Text(session.selectedPattern.name)
                            .font(SK.label)
                            .foregroundStyle(SK.padColor(session.selectedPattern.colorIndex))
                        Text("循环")
                            .font(SK.label)
                            .foregroundStyle(SK.inkSecondary)
                        HStack(spacing: 2) {
                            SKIconKey(systemName: "minus", help: "减少循环次数", size: 10) {
                                patternLoops = max(1, patternLoops - 1)
                            }
                            .disabled(patternLoops <= 1)
                            Text("\(patternLoops) 次")
                                .font(SK.readout)
                                .foregroundStyle(SK.ivory)
                                .frame(width: 44)
                            SKIconKey(systemName: "plus", help: "增加循环次数", size: 10) {
                                patternLoops = min(32, patternLoops + 1)
                            }
                            .disabled(patternLoops >= 32)
                        }
                    }
                } else {
                    Text(session.project.arrangement.isEmpty
                         ? String(localized: "尚未编排")
                         : String(localized: "共 \(session.project.arrangement.count) 个片段"))
                        .font(SK.label)
                        .foregroundStyle(SK.inkSecondary)
                }
            }
        }
        .padding(12)
        .skModule(radius: 10)
    }

    private var outputsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("输出内容")
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)
            HStack(spacing: 8) {
                outputToggle(title: "混音", subtitle: "立体声 WAV", isOn: $exportMix)
                outputToggle(title: "分轨", subtitle: "各打击垫独立 WAV", isOn: $exportStems)
                outputToggle(title: "MIDI", subtitle: "标准类型 1 (.mid)", isOn: $exportMIDI)
            }
        }
        .padding(12)
        .skModule(radius: 10)
    }

    private func outputToggle(title: LocalizedStringKey, subtitle: LocalizedStringKey, isOn: Binding<Bool>) -> some View {
        Button { isOn.wrappedValue.toggle() } label: {
            HStack(spacing: 8) {
                SKLamp(isOn: isOn.wrappedValue, color: SK.amber)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(SK.bodyStrong)
                        .foregroundStyle(isOn.wrappedValue ? SK.ivory : SK.inkSecondary)
                    Text(subtitle)
                        .font(SK.caption)
                        .foregroundStyle(SK.inkTertiary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius: SK.keyRadius, style: .continuous)
                shape
                    .fill(LinearGradient(
                        colors: isOn.wrappedValue ? [SK.panelBottom, SK.panelBottom] : [SK.keyTop, SK.keyBottom],
                        startPoint: .top, endPoint: .bottom
                    ))
                    .overlay {
                        shape.strokeBorder(isOn.wrappedValue ? SK.amber.opacity(0.65) : SK.highlight, lineWidth: 1)
                    }
                    .overlay { shape.stroke(SK.seam, lineWidth: 1) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn.wrappedValue ? .isSelected : [])
    }

    private var audioFormatSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("音频格式与渲染")
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)
            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Text("采样率")
                        .font(SK.label)
                        .foregroundStyle(SK.inkSecondary)
                    SKSegmented(options: [44_100.0, 48_000.0], selection: $sampleRate, light: SK.ivory) { rate in
                        rate == 44_100 ? "44.1 kHz" : "48 kHz"
                    }
                    .accessibilityLabel("导出采样率")
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    Text("位深")
                        .font(SK.label)
                        .foregroundStyle(SK.inkSecondary)
                    SKSegmented(options: [16, 24], selection: $bitDepth, light: SK.ivory) { depth in
                        "\(depth) bit"
                    }
                    .accessibilityLabel("导出位深")
                }
            }
            HStack(spacing: 10) {
                Button { includesTail.toggle() } label: {
                    HStack(spacing: 6) {
                        SKLamp(isOn: includesTail, color: SK.ivory)
                        Text("保留尾音")
                    }
                }
                .buttonStyle(.skKey(isOn: includesTail, light: SK.ivory))
                .help("等待延迟和混响自然衰减至静音（最长 8 秒）")

                Button { normalizes.toggle() } label: {
                    HStack(spacing: 6) {
                        SKLamp(isOn: normalizes, color: SK.ivory)
                        Text("标准化 (-1 dBFS)")
                    }
                }
                .buttonStyle(.skKey(isOn: normalizes, light: SK.ivory))
                .help("将混音峰值标准化至 -1 dBFS，分轨同步施加相同增益")

                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .skModule(radius: 10)
        .disabled(!includesAudio)
        .opacity(includesAudio ? 1 : 0.45)
    }

    private var destinationSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("输出位置")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Text(abbreviatedPath(destinationURL))
                    .font(SK.readout)
                    .foregroundStyle(SK.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("选择文件夹…") { chooseDestination() }
                .buttonStyle(.skKey())
        }
        .padding(12)
        .skModule(radius: 10)
    }

    private var progressSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("正在离线渲染…")
                    .font(SK.label)
                    .foregroundStyle(SK.ivory)
                Spacer(minLength: 0)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(SK.readout)
                    .foregroundStyle(SK.amber)
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(SK.well)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(SK.amber)
                        .frame(width: max(4, proxy.size.width * min(max(progress, 0), 1)))
                }
            }
            .frame(height: 8)
        }
        .padding(10)
        .skScreen(radius: 8)
    }

    private var successSection: some View {
        HStack(spacing: 10) {
            SKLamp(isOn: true, color: SK.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("导出完成，共生成 \(exportedFiles.count) 个文件")
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                if let folder = exportedFiles.first?.deletingLastPathComponent() {
                    Text(abbreviatedPath(folder))
                        .font(SK.caption)
                        .foregroundStyle(SK.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting(exportedFiles)
            }
            .buttonStyle(.skKey(isOn: true, light: SK.green))
        }
        .padding(10)
        .skWell(radius: 8)
    }

    private enum BannerTone { case warning, failure }

    private func statusBanner(tone: BannerTone, message: String) -> some View {
        HStack(spacing: 8) {
            SKLamp(isOn: true, color: tone == .failure ? SK.accent : SK.amber)
            Text(message)
                .font(SK.label)
                .foregroundStyle(SK.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .skWell(radius: 8)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if isExporting {
                Button("取消导出") {
                    exportTask?.cancel()
                }
                .buttonStyle(.skKey(isOn: true, light: SK.accent, height: 28, padding: 14))
            } else {
                Button("关闭") { dismiss() }
                    .buttonStyle(.skKey(height: 28, padding: 14))
                    .keyboardShortcut(.cancelAction)
            }

            Spacer(minLength: 0)

            Button("开始导出") { startExport() }
                .buttonStyle(.skKey(isOn: disabledReason == nil && !isExporting, light: SK.amber, height: 28, padding: 16))
                .disabled(disabledReason != nil || isExporting)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destinationURL
        panel.prompt = String(localized: "选择")
        panel.message = String(localized: "选择导出文件的存放位置")
        if panel.runModal() == .OK, let url = panel.url {
            destinationURL = url
            UserDefaults.standard.set(url.path, forKey: Self.destinationKey)
        }
    }

    private func startExport() {
        guard disabledReason == nil else { return }
        errorMessage = nil
        exportedFiles = []
        progress = 0
        isExporting = true

        let range: ExportRequest.Range = switch rangeChoice {
        case .pattern: .pattern(session.selectedPatternID, loops: patternLoops)
        case .song: .song
        }
        let request = ExportRequest(
            range: range,
            outputs: selectedOutputs,
            sampleRate: sampleRate,
            bitDepth: bitDepth,
            includesTail: includesTail,
            normalizes: normalizes
        )
        let targetDir = destinationURL
        UserDefaults.standard.set(targetDir.path, forKey: Self.destinationKey)

        exportTask = Task {
            do {
                let urls = try await session.export(request, to: targetDir) { value in
                    Task { @MainActor in
                        progress = min(max(value, 0), 1)
                    }
                }
                guard !Task.isCancelled else { return }
                progress = 1
                exportedFiles = urls
                isExporting = false
                session.post(.success, String(localized: "已导出 \(urls.count) 个文件"))
            } catch is CancellationError {
                isExporting = false
                progress = 0
                session.post(.info, String(localized: "已取消导出"))
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private static func loadSavedDestination() -> URL {
        if let path = UserDefaults.standard.string(forKey: destinationKey),
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    private func abbreviatedPath(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
