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
        .skModule()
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
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: SK.wellRadius, style: .continuous))
            .skScreen()
        }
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
