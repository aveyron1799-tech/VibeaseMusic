import AppKit
import SamplerCore
import SwiftUI
import UniformTypeIdentifiers

/// Source deck module: track header, full-song overview strip, frequency-coloured
/// waveform with slicing and playhead, inline recorder, and slicing/save tools.
struct WaveformDeckView: View {
    let session: SamplerSession

    @State private var viewport = DeckViewportCoordinator()
    @State private var isRecorderOpen = false
    @State private var transientSensitivity: Double = 0.55
    @State private var isDropTargeted = false
    @State private var lastLoadAction: LastLoadAction = .currentSong

    private enum LastLoadAction {
        case currentSong
        case file(URL)
    }

    private var deck: SourceDeck { session.deck }

    var body: some View {
        VStack(spacing: 6) {
            DeckHeaderView(
                session: session,
                isRecorderOpen: isRecorderOpen,
                onLoadCurrentSong: loadCurrentSong,
                onOpenFile: loadFile,
                onToggleRecorder: toggleRecorder
            )

            if isRecorderOpen {
                DeckRecorderView(session: session) {
                    isRecorderOpen = false
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
                .skScreen()
            } else {
                screenStack
            }

            DeckToolBarView(
                session: session,
                viewport: viewport,
                transientSensitivity: $transientSensitivity,
                isDisabled: isRecorderOpen
            )
        }
        .padding(SK.inset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .skModule(isFocused: session.playbackFocus == .deck)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: SK.moduleRadius, style: .continuous)
                    .strokeBorder(SK.amber, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .background {
            // Leaf observer so external `deck.visible` changes sync into the coordinator
            // without forcing header, toolbar or canvases to re-diff at 60 fps.
            VisibleSyncBridge(deck: deck, viewport: viewport)
            ModuleFocusCatcher {
                if session.playbackFocus != .deck {
                    session.playbackFocus = .deck
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleFileDrop(providers)
        }
    }

    // MARK: - Overview + Main Waveform Screen Stack

    private var screenStack: some View {
        let hasWaveform = deck.waveform != nil && deck.frameCount > 0

        return VStack(spacing: 5) {
            if hasWaveform {
                DeckOverviewView(
                    session: session,
                    viewport: viewport,
                    waveformRevision: deck.waveformRevision,
                    selection: deck.selection,
                    markers: deck.markers,
                    isDeckPlaying: session.isDeckPlaying,
                    onDropFile: loadFile
                )
                .frame(height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .skScreen(radius: 5)
            }

            ZStack {
                if hasWaveform {
                    let selectedPad = session.selectedPad
                    let padSettings = session.project.pads[selectedPad]
                    let selectedPadRange = session.deckRange(forPad: selectedPad)

                    WaveformCanvasView(
                        session: session,
                        viewport: viewport,
                        waveformRevision: deck.waveformRevision,
                        tempo: deck.tempo,
                        selection: deck.selection,
                        markers: deck.markers,
                        cursor: deck.cursor,
                        isDeckPlaying: session.isDeckPlaying,
                        isLiveChop: deck.isLiveChop,
                        previewedSliceIndex: deck.previewedSliceIndex,
                        selectedPad: selectedPad,
                        selectedPadRange: selectedPadRange,
                        selectedPadColor: SK.padNSColor(padSettings.colorIndex),
                        deckRevealRevision: session.deckRevealRevision,
                        onDropFile: loadFile
                    )
                }

                DeckStateOverlay(
                    phase: deck.phase,
                    sourceTitle: deck.source?.title,
                    hasWaveform: hasWaveform,
                    onLoadCurrentSong: loadCurrentSong,
                    onRetry: retryLastLoad
                )

                if hasWaveform && deck.isLiveChop {
                    liveChopIndicator
                } else if hasWaveform && deck.isSlicePreviewMode {
                    slicePreviewIndicator
                }
            }
            .overlay(alignment: .topTrailing) {
                if hasWaveform && !deck.isLiveChop && !deck.isSlicePreviewMode,
                   let padRange = session.deckRange(forPad: session.selectedPad) {
                    selectedPadIndicator(range: padRange)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
            .skScreen()
        }
    }

    private func selectedPadIndicator(range: Range<Double>) -> some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let bankName = SamplerConstants.bankNames[pad / SamplerConstants.padsPerBank]
        let padNum = pad % SamplerConstants.padsPerBank + 1
        let color = SK.padColor(settings.colorIndex)
        let dur = DeckFormatting.duration((range.upperBound - range.lowerBound) / max(deck.sampleRate, 1))

        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text("\(bankName)\(padNum) · \(session.padName(pad))")
                .font(SK.caption)
                .foregroundStyle(SK.ivory)
                .lineLimit(1)
            Text(dur)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(SK.inkSecondary)
            Text("拖底部起止柄微调")
                .font(.system(size: 10))
                .foregroundStyle(SK.inkTertiary)
            Button {
                let span = max(range.upperBound - range.lowerBound, 60)
                let margin = max(span * 0.22, 32)
                viewport.setVisible((range.lowerBound - margin)..<(range.upperBound + margin), in: deck)
            } label: {
                Image(systemName: "viewfinder")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: 18, height: 16)
                    .background {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(color.opacity(0.16))
                            .overlay {
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(color.opacity(0.55), lineWidth: 0.75)
                            }
                    }
            }
            .buttonStyle(.plain)
            .help("缩放波形台以聚焦当前打击垫切片")
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(SK.screen.opacity(0.90))
                .overlay {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(color.opacity(0.65), lineWidth: 1)
                }
        }
        .padding(.top, WaveformCanvasNSView.rulerHeight + 6)
        .padding(.trailing, 8)
    }

    private var liveChopIndicator: some View {
        VStack {
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    SKLamp(isOn: true, color: SK.accent)
                    Text(session.isDeckPlaying ? "边听边切 · 敲击打击垫落刀" : "边听边切已开启")
                        .font(SK.caption)
                        .foregroundStyle(SK.ivory)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(SK.screen.opacity(0.9))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(SK.accent.opacity(0.65), lineWidth: 1)
                        }
                }
                .padding(.top, WaveformCanvasNSView.rulerHeight + 6)
                .padding(.trailing, 8)
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("边听边切状态")
        .accessibilityValue(session.isDeckPlaying ? "试听中，敲击打击垫落下切片" : "已开启")
    }

    private var slicePreviewIndicator: some View {
        VStack {
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    SKLamp(isOn: true, color: SK.amber)
                    Text("键盘试切 · Z–4 预览切片 1–16，←/→ 切换")
                        .font(SK.caption)
                        .foregroundStyle(SK.ivory)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(SK.screen.opacity(0.9))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(SK.amber.opacity(0.65), lineWidth: 1)
                        }
                }
                .padding(.top, WaveformCanvasNSView.rulerHeight + 6)
                .padding(.trailing, 8)
            }
            Spacer()
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("键盘试切模式")
        .accessibilityValue("按 Z 到 4 直接预览切片 1 到 16")
    }

    // MARK: - Actions

    private func loadCurrentSong() {
        isRecorderOpen = false
        lastLoadAction = .currentSong
        session.loadCurrentSong()
    }

    private func loadFile(_ url: URL) {
        isRecorderOpen = false
        lastLoadAction = .file(url)
        session.loadFile(url)
    }

    private func retryLastLoad() {
        switch lastLoadAction {
        case .currentSong:
            session.loadCurrentSong()
        case .file(let url):
            session.loadFile(url)
        }
    }

    private func toggleRecorder() {
        if !isRecorderOpen {
            session.stopDeck()
        }
        isRecorderOpen.toggle()
    }

    private func handleFileDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard let first = fileProviders.first else { return false }
        first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else if let nsurl = item as? NSURL {
                url = nsurl as URL
            } else {
                url = nil
            }
            guard let url, AudioFiles.canImport(url) else { return }
            Task { @MainActor in
                loadFile(url)
            }
        }
        return true
    }
}

/// Zero-size SwiftUI leaf that mirrors external changes to `deck.visible` into `viewport`.
private struct VisibleSyncBridge: View {
    let deck: SourceDeck
    let viewport: DeckViewportCoordinator

    var body: some View {
        let range = deck.visible
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                viewport.syncFromDeck(deck)
            }
            .onChange(of: range) { _, _ in
                viewport.syncFromDeck(deck)
            }
            .onChange(of: deck.waveformRevision) { _, _ in
                viewport.syncFromDeck(deck)
            }
    }
}
