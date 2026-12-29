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
        HStack(spacing: 10) {
            artworkSlot
            metadataColumn
                .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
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
                HStack(spacing: 8) {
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
                Text("波形台")
                    .font(SK.moduleTitle)
                    .foregroundStyle(SK.inkSecondary)
                Text("拖入音频文件或载入当前歌曲")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                    .lineLimit(1)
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

    // MARK: - BPM / Key / Duration Readouts

    private var readoutWell: some View {
        HStack(spacing: 12) {
            bpmReadout
            divider
            keyReadout
            divider
            durationReadout
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .skWell(radius: SK.keyRadius)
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
                    tempo == nil ? "---.-" : String(format: "%.1f", val)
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
        let estimate = deck.key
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
                .foregroundStyle(estimate == nil ? SK.inkTertiary : SK.ivory)
                .opacity(estimate != nil && isUncertain ? 0.48 : 1)
                .frame(width: 64, alignment: .leading)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("调性")
        .accessibilityValue(estimate.map { "\($0.key.name)，Camelot \($0.key.camelot)" } ?? String(localized: "未知"))
        .help("检测到的音乐调性与 Camelot 编号")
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
