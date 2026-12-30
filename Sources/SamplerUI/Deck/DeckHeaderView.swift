import AppKit
import SamplerCore
import SwiftUI
import UniformTypeIdentifiers

/// Top row of the waveform deck: artwork, track metadata, editable BPM, key/Camelot,
/// duration, trial mark, and source action keys.
struct DeckHeaderView: View {
    let session: SamplerSession
    let isRecorderOpen: Bool
    let onLoadCurrentSong: () -> Void
    let onOpenFile: (URL) -> Void
    let onToggleRecorder: () -> Void

    @State private var cachedArtworkKey: Int?
    @State private var cachedArtworkImage: NSImage?

    private var deck: SourceDeck { session.deck }

    var body: some View {
        HStack(spacing: 8) {
            artworkSlot
            metadataColumn
                .frame(minWidth: 130, maxWidth: .infinity, alignment: .leading)
            sourceSwitcherKey
            readoutWell
            sourceKeys
        }
        .frame(height: 36)
        .onChange(of: deck.artworkData) { _, newData in
            updateArtworkCache(newData)
        }
        .onAppear {
            updateArtworkCache(deck.artworkData)
        }
    }

    // MARK: - Artwork

    private var artworkSlot: some View {
        ZStack {
            if let image = cachedArtworkImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: placeholderSymbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(deck.source == nil ? SK.inkDisabled : SK.inkTertiary)
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .skWell(radius: 5)
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(SK.hairline, lineWidth: 1)
        }
        .accessibilityHidden(true)
    }

    private var placeholderSymbol: String {
        switch deck.source?.kind {
        case .recorded: return "mic"
        case .imported: return "waveform"
        case .song, .factory: return "music.note"
        case nil: return "opticaldisc"
        }
    }

    private func updateArtworkCache(_ data: Data?) {
        let key = data?.hashValue
        guard key != cachedArtworkKey else { return }
        cachedArtworkKey = key
        cachedArtworkImage = data.flatMap(NSImage.init(data:))
    }

    // MARK: - Title / Artist / Album / Trial Mark

    private var metadataColumn: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let source = deck.source {
                HStack(spacing: 6) {
                    if session.playbackFocus == .deck {
                        SKLamp(isOn: true, color: SK.amber)
                    }
                    Text(source.title)
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if source.isTrial {
                        Text("试听片段")
                            .font(SK.caption)
                            .foregroundStyle(SK.amber)
                            .fixedSize()
                            .help("当前歌曲仅有试听片段，非完整版本")
                            .accessibilityLabel("试听片段")
                    }
                    if deck.editingAssetID != nil {
                        Text("编辑采样")
                            .font(SK.caption)
                            .foregroundStyle(SK.amber)
                            .fixedSize()
                            .help("正在调整唱片箱中已有采样的边界或切片")
                    }
                }
                Text(subtitle(for: source))
                    .font(SK.caption)
                    .foregroundStyle(SK.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                HStack(spacing: 5) {
                    if session.playbackFocus == .deck {
                        SKLamp(isOn: true, color: SK.amber)
                    }
                    Text("波形台")
                        .font(SK.moduleTitle)
                        .foregroundStyle(session.playbackFocus == .deck ? SK.ivory : SK.inkSecondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func subtitle(for source: SourceInfo) -> String {
        let parts = [source.artist, source.album].filter { !$0.isEmpty }
        if !parts.isEmpty { return parts.joined(separator: " · ") }
        if let fileName = source.originalFileName, !fileName.isEmpty { return fileName }
        switch source.kind {
        case .recorded: return String(localized: "麦克风录音")
        case .imported: return String(localized: "本地音频文件")
        case .factory: return String(localized: "内置音色")
        case .song: return String(localized: "当前歌曲")
        }
    }

    // MARK: - Project Historical Source Switcher

    private var sourceSwitcherKey: some View {
        let summaries = session.deckWorkspaceSummaries
        let unvisited = session.unvisitedProjectPadAssets
        let totalCount = summaries.count + unvisited.count
        let isEnabled = totalCount > 0

        return SKMenuKey(
            isOn: false,
            light: SK.amber,
            horizontalPadding: 8,
            isEnabled: isEnabled,
            helpText: "切换当前工程中编辑过的历史采样源或打击垫采样（完整保留各自的切片、选区与缩放状态）",
            makeMenu: buildSourceSwitcherMenu
        ) {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(isEnabled ? SK.amber : SK.inkDisabled)
                Text(totalCount > 1 ? String(localized: "切换音源 (\(totalCount))") : String(localized: "切换音源"))
                    .font(SK.label)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(SK.inkTertiary)
            }
        }
        .accessibilityLabel("切换工程历史音源")
    }

    private func buildSourceSwitcherMenu() -> NSMenu {
        let menu = NSMenu()
        let summaries = session.deckWorkspaceSummaries
        let unvisited = session.unvisitedProjectPadAssets

        if !summaries.isEmpty {
            let header = NSMenuItem(title: String(localized: "历史编辑音源（保留切片记录）"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for item in summaries {
                var parts: [String] = [item.title]
                if item.sliceCount > 1 {
                    parts.append(String(localized: "\(item.sliceCount) 切片"))
                }
                parts.append(DeckFormatting.duration(item.duration))
                if !item.padBadges.isEmpty {
                    let badgeText = formatPadBadges(item.padBadges)
                    parts.append("[\(badgeText)]")
                }
                let title = parts.joined(separator: "  ·  ")
                menu.addActionItem(title: title, checked: item.isCurrent) {
                    _ = session.switchDeckWorkspace(id: item.id)
                }
            }
        }

        if !unvisited.isEmpty {
            if !summaries.isEmpty { menu.addItem(.separator()) }
            let header = NSMenuItem(title: String(localized: "当前工程打击垫采样"), action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            for entry in unvisited {
                let dur = DeckFormatting.duration(Double(entry.asset.frameCount) / max(entry.asset.sampleRate, 1))
                let badgeText = formatPadBadges(entry.padBadges)
                let title = "\(entry.asset.name)  ·  \(dur)  ·  [\(badgeText)]"
                menu.addActionItem(title: title) {
                    session.openInDeck(entry.asset)
                }
            }
        }

        if menu.items.isEmpty {
            let empty = NSMenuItem(title: String(localized: "暂无历史音源"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        return menu
    }

    private func formatPadBadges(_ badges: [String]) -> String {
        guard badges.count > 3 else { return badges.joined(separator: ", ") }
        return "\(badges.first!)–\(badges.last!) 共\(badges.count)垫"
    }

    // MARK: - BPM / Pitch / Key / Duration Readouts

    private var readoutWell: some View {
        HStack(spacing: 10) {
            bpmReadout
            divider
            pitchReadout
            divider
            keyReadout
            divider
            durationReadout
        }
        .padding(.horizontal, 9)
        .frame(height: 32)
        .skWell(radius: SK.keyRadius)
    }

    private var pitchReadout: some View {
        let pitch = deck.pitchSemitones
        let isTransposed = abs(pitch) >= 0.01
        let isReady = deck.isReady

        return HStack(spacing: 3) {
            Button {
                session.setDeckPitch(0)
            } label: {
                Text("音高")
                    .font(SK.caption)
                    .foregroundStyle(isTransposed ? SK.amber : SK.inkTertiary)
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .disabled(!isReady || !isTransposed)
            .help(isTransposed ? "点击复位音高到 0 st" : "直接调整波形台音高（上下拖动、滚轮或双击输入，按住 Shift 0.1 st 精调；铺到打击垫时自动继承）")

            pitchNudgeButton(systemName: "minus", enabled: isReady && pitch > -24) {
                let delta = NSEvent.modifierFlags.contains(.shift) ? -0.1 : -1.0
                session.setDeckPitch(pitch + delta)
            }

            SKReadout(
                value: pitch,
                range: -24...24,
                speed: 0.15,
                scrollStep: 1.0,
                font: Font.system(size: 11.5, weight: isTransposed ? .semibold : .medium, design: .monospaced),
                foregroundColor: isTransposed ? SK.amber : SK.ivory,
                width: 42,
                accessibilityLabel: "采样器音高",
                format: formatPitch,
                onChange: { raw in
                    let fine = NSEvent.modifierFlags.contains(.shift)
                    let snapped = fine ? (raw * 10).rounded() / 10 : raw.rounded()
                    session.setDeckPitch(snapped)
                }
            )
            .opacity(isReady ? 1.0 : 0.35)
            .allowsHitTesting(isReady)
            .help(pitchHelpText)

            pitchNudgeButton(systemName: "plus", enabled: isReady && pitch < 24) {
                let delta = NSEvent.modifierFlags.contains(.shift) ? 0.1 : 1.0
                session.setDeckPitch(pitch + delta)
            }
        }
        .fixedSize()
    }

    private func pitchNudgeButton(systemName: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(enabled ? SK.inkSecondary : SK.inkDisabled)
                .frame(width: 15, height: 18)
                .background {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(SK.panelBottom.opacity(enabled ? 0.9 : 0.4))
                        .overlay {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(SK.hairline, lineWidth: 0.75)
                        }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private func formatPitch(_ value: Double) -> String {
        if abs(value) < 0.05 { return "0 st" }
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.05 {
            return String(format: "%+d st", Int(roundedInt))
        }
        return String(format: "%+.1f", value)
    }

    private var pitchHelpText: LocalizedStringKey {
        if let effective = deck.effectiveBPM, abs(deck.pitchSemitones) >= 0.01 {
            return "当前试听音高 \(formatPitch(deck.pitchSemitones))（等效速度约 \(String(format: "%.1f", effective)) BPM）；上下拖动、滚轮或双击输入，点击「音高」复位"
        }
        return "直接调整波形台音高（-24 ~ +24 半音；上下拖动、滚轮或双击输入，Shift 0.1 半音精调；铺到打击垫时自动继承）"
    }

    private var bpmReadout: some View {
        let tempo = deck.tempo
        let isUncertain = tempo == nil || (tempo?.confidence ?? 0) < 0.3
        let currentBPM = tempo?.bpm ?? session.project.bpm

        return HStack(spacing: 4) {
            SKReadout(
                value: currentBPM,
                range: SamplerConstants.bpmRange,
                speed: 0.25,
                font: Font.system(size: 12.5, weight: .medium, design: .monospaced),
                width: 46,
                accessibilityLabel: "源音频速度",
                format: { val in
                    tempo == nil ? "——" : String(format: "%.1f", val)
                },
                onChange: { newVal in
                    let rounded = (newVal * 10).rounded() / 10
                    session.setDeckBPM(rounded)
                }
            )
            .opacity(!deck.isReady ? 0.35 : isUncertain ? 0.45 : 1.0)
            .allowsHitTesting(deck.isReady)
            .help(bpmHelpText(tempo: tempo))

            Text("BPM")
                .font(SK.caption)
                .foregroundStyle(SK.inkTertiary)
                .fixedSize()
        }
    }

    private func bpmHelpText(tempo: TempoEstimate?) -> LocalizedStringKey {
        if let tempo, tempo.confidence < 0.3 {
            return "置信度较低，上下拖动或双击可手动修正 BPM"
        }
        return "上下拖动、滚轮或双击可编辑 BPM（Shift 精调）"
    }

    private var keyReadout: some View {
        let estimate = deck.transposedKey
        let isTransposed = abs(deck.pitchSemitones.rounded()) >= 1 && deck.key != nil
        let text: String = {
            guard let estimate else { return "-- · --" }
            return "\(estimate.key.name) · \(estimate.key.camelot)"
        }()
        let isUncertain = estimate == nil || (estimate?.confidence ?? 0) < 0.3

        return HStack(spacing: 4) {
            Text("调性")
                .font(SK.caption)
                .foregroundStyle(SK.inkTertiary)
                .fixedSize()
            Text(text)
                .font(SK.readout)
                .foregroundStyle(estimate == nil ? SK.inkTertiary : isTransposed ? SK.amber : SK.ivory)
                .opacity(estimate != nil && isUncertain ? 0.48 : 1)
                .frame(width: 60, alignment: .leading)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("调性")
        .accessibilityValue(estimate.map { "\($0.key.name)，Camelot \($0.key.camelot)" } ?? String(localized: "未知"))
        .help(keyHelpText)
    }

    private var keyHelpText: LocalizedStringKey {
        if let original = deck.key, let shifted = deck.transposedKey, abs(deck.pitchSemitones.rounded()) >= 1 {
            return "变调后调性：\(shifted.key.name) (\(shifted.key.camelot))，原曲调性：\(original.key.name) (\(original.key.camelot))"
        }
        return "检测到的音乐调性与 Camelot 编号"
    }

    private var durationReadout: some View {
        let totalSeconds = deck.buffer?.duration ?? deck.source?.duration ?? 0
        let hasAudio = deck.buffer != nil || (deck.source?.duration ?? 0) > 0
        let selectionSeconds = deck.selection.map { Double($0.count) / deck.sampleRate }

        return HStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("时长")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                    .fixedSize()
                Text(hasAudio ? DeckFormatting.duration(totalSeconds) : "--:--.-")
                    .font(SK.readout)
                    .foregroundStyle(hasAudio ? SK.ink : SK.inkTertiary)
                    .frame(width: 52, alignment: .trailing)
            }
            if let selectionSeconds {
                divider
                HStack(spacing: 4) {
                    Text("选区")
                        .font(SK.caption)
                        .foregroundStyle(SK.accent.opacity(0.85))
                        .fixedSize()
                    Text(DeckFormatting.duration(selectionSeconds))
                        .font(SK.readout)
                        .foregroundStyle(SK.ivory)
                        .frame(width: 52, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("音频时长")
        .accessibilityValue(hasAudio ? DeckFormatting.duration(totalSeconds) : String(localized: "无"))
    }

    private var divider: some View {
        Rectangle()
            .fill(SK.hairline)
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }

    // MARK: - Source Keys

    private var sourceKeys: some View {
        HStack(spacing: 6) {
            Button(action: onLoadCurrentSong) {
                Label("取当前歌曲", systemImage: "music.note")
                    .labelStyle(DeckKeyLabelStyle())
            }
            .buttonStyle(.skKey(padding: 9))
            .help("从播放器载入当前正在播放或暂停的歌曲")
            .accessibilityLabel("取当前歌曲")

            Button(action: presentOpenPanel) {
                Label("打开文件", systemImage: "folder")
                    .labelStyle(DeckKeyLabelStyle())
            }
            .buttonStyle(.skKey(padding: 9))
            .help("从本地选取 WAV、AIFF、MP3、FLAC 等音频文件")
            .accessibilityLabel("打开文件")

            Button(action: onToggleRecorder) {
                Label("录音", systemImage: "mic.fill")
                    .labelStyle(DeckKeyLabelStyle())
            }
            .buttonStyle(.skKey(isOn: isRecorderOpen, light: SK.accent, padding: 9))
            .help(isRecorderOpen ? "关闭麦克风录音面板" : "打开内嵌麦克风录音面板")
            .accessibilityLabel("录音")
            .accessibilityAddTraits(isRecorderOpen ? .isSelected : [])
        }
        .fixedSize()
    }

    private func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "打开音频文件")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        let types = AudioFiles.importableExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowedContentTypes = types.isEmpty ? [.audio] : types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        onOpenFile(url)
    }
}

struct DeckKeyLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
                .font(.system(size: 11, weight: .semibold))
            configuration.title
        }
    }
}
