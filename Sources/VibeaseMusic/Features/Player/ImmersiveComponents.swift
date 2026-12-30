import AppKit
import SwiftUI

// MARK: - Native-resolution artwork

/// Cover art decoded from the original upload at the exact pixel size it is
/// displayed at. A cached thumbnail fills in instantly while the original loads.
struct ImmersiveArtwork: View {
    let artworkURL: String?
    let side: CGFloat
    var cornerRadius: CGFloat = 22

    @Environment(\.displayScale) private var displayScale
    @State private var image: NSImage?
    @State private var shownURL: String?

    private var pixelSide: Int { Int((side * displayScale).rounded(.up)) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            Color.white.opacity(0.06)
            if let image = image ?? immediateImage {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: side, height: side)
                    .id(shownURL ?? artworkURL)
                    .transition(.opacity)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: side * 0.16, weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.32))
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(
                LinearGradient(
                    colors: [.white.opacity(0.30), .white.opacity(0.06), .white.opacity(0.14)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 0.7
            )
        )
        .background {
            GlassPanelShadow(
                cornerRadius: cornerRadius,
                isDark: true,
                radius: side * 0.085,
                yOffset: side * 0.045
            )
        }
        .task(id: "\(artworkURL ?? "")#\(pixelSide)") { await load() }
    }

    /// Best copy already in memory, so the first frame never shows an empty slot.
    private var immediateImage: NSImage? {
        guard let artworkURL else { return nil }
        let cache = ImageCache.shared
        return artworkURL.originalImageURL.flatMap { cache.memoryImage(for: $0, maxPixel: pixelSide) }
            ?? Self.thumbnailSizes.lazy.compactMap {
                artworkURL.resizedImageURL($0).flatMap { cache.memoryImage(for: $0) }
            }.first
    }

    /// The preview below, then the player bar's thumbnail.
    private static let thumbnailSizes = [768, 128]

    private func load() async {
        guard let artworkURL, let original = artworkURL.originalImageURL else {
            withAnimation(.easeInOut(duration: 0.4)) {
                image = nil
                shownURL = nil
            }
            return
        }
        let cache = ImageCache.shared
        if let ready = cache.memoryImage(for: original, maxPixel: pixelSide) {
            show(ready, for: artworkURL)
            return
        }
        if shownURL != artworkURL, let preview = artworkURL.resizedImageURL(768),
           let thumbnail = await cache.image(for: preview) {
            guard !Task.isCancelled else { return }
            show(thumbnail, for: artworkURL)
        }
        guard let full = await cache.image(for: original, maxPixel: pixelSide), !Task.isCancelled else { return }
        show(full, for: artworkURL)
    }

    /// Crossfades between covers but swaps resolutions of the same cover in place.
    private func show(_ next: NSImage, for url: String) {
        guard shownURL != url, shownURL != nil || immediateImage == nil else {
            image = next
            shownURL = url
            return
        }
        withAnimation(.easeInOut(duration: shownURL == nil ? 0.25 : 0.7)) {
            image = next
            shownURL = url
        }
    }
}

// MARK: - Glass surface

/// Clear Liquid Glass panel matching the player bar and menu bar player, tuned
/// for the always-dark immersive backdrop.
struct ImmersiveGlassSurface: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    ClearLiquidGlassBacking(cornerRadius: cornerRadius, tint: .black.opacity(0.16))
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.10), location: 0),
                            .init(color: .white.opacity(0.03), location: 0.30),
                            .init(color: .clear, location: 0.60),
                            .init(color: .white.opacity(0.04), location: 1),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(shape)
                    .allowsHitTesting(false)
                }
            }
            .clipShape(shape)
            .overlay(DualSpecularRim(cornerRadius: cornerRadius, tone: .adaptive(.dark)))
            .background {
                GlassPanelShadow(cornerRadius: cornerRadius, isDark: true, radius: 22, yOffset: 8)
            }
    }
}

extension View {
    func immersiveGlass(cornerRadius: CGFloat) -> some View {
        modifier(ImmersiveGlassSurface(cornerRadius: cornerRadius))
    }
}

// MARK: - Transport

/// Shuffle · previous · play · next · repeat in the monochrome glass language.
struct ImmersiveTransport: View {
    var spacing: CGFloat = 20
    /// Pushes shuffle and repeat to the edges of the available width.
    var spread = false
    var glyphScale: CGFloat = 1

    @Environment(PlayerService.self) private var player

    var body: some View {
        HStack(spacing: spread ? 0 : spacing) {
            leadingMode
            if spread { Spacer(minLength: 0) }
            HStack(spacing: spacing) {
                LiquidGlassBareGlyphButton(
                    systemName: "backward.end.fill", size: 17 * glyphScale, weight: .semibold,
                    hitSize: 36 * glyphScale, disabled: !player.hasCurrentTrack || player.isFMMode,
                    prominent: true
                ) { player.previous() }
                    .help("上一首")
                LiquidGlassPlayPauseButton(
                    isPlaying: player.isPlaying, isBuffering: player.isBuffering,
                    enabled: player.hasCurrentTrack, size: 27 * glyphScale, hitSize: 48 * glyphScale
                ) { player.togglePlayPause() }
                    .help(player.isPlaying ? "暂停" : "播放")
                LiquidGlassBareGlyphButton(
                    systemName: "forward.end.fill", size: 17 * glyphScale, weight: .semibold,
                    hitSize: 36 * glyphScale, disabled: !player.hasCurrentTrack, prominent: true
                ) { player.next() }
                    .help("下一首")
            }
            if spread { Spacer(minLength: 0) }
            trailingMode
        }
    }

    @ViewBuilder
    private var leadingMode: some View {
        if player.isFMMode {
            LiquidGlassBareGlyphButton(systemName: "trash", size: 14 * glyphScale, hitSize: 32 * glyphScale) {
                player.fmTrash()
            }
            .help("不喜欢，换一首")
        } else {
            LiquidGlassBareGlyphButton(
                systemName: "shuffle", size: 14 * glyphScale, hitSize: 32 * glyphScale,
                isActive: player.shuffleEnabled, showActiveDot: true
            ) { player.toggleShuffle() }
                .help("随机播放")
        }
    }

    @ViewBuilder
    private var trailingMode: some View {
        if player.isFMMode {
            Image(systemName: "wind")
                .font(.system(size: 14 * glyphScale, weight: .semibold))
                .foregroundStyle(.white.opacity(0.94))
                .frame(width: 32 * glyphScale, height: 32 * glyphScale)
                .help("私人漫游中")
        } else {
            LiquidGlassBareGlyphButton(
                systemName: player.repeatMode == .one ? "repeat.1" : "repeat",
                size: 14 * glyphScale, hitSize: 32 * glyphScale,
                isActive: player.repeatMode != .off, showActiveDot: true
            ) { player.cycleRepeatMode() }
                .help("循环模式")
        }
    }
}

// MARK: - Scrubber

/// Full-width grooved scrubber with elapsed and remaining time underneath.
struct ImmersiveScrubber: View {
    @Environment(PlayerService.self) private var player
    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    @State private var isWindowVisible = true
    @State private var frozenProgress: Double = 0
    @State private var progressToken: UUID?

    private var position: Double {
        if isDragging { return dragProgress }
        return isWindowVisible ? player.progress : frozenProgress
    }

    var body: some View {
        VStack(spacing: 4) {
            LiquidGlassPlumpSlider(
                fraction: player.duration > 0 ? position / player.duration : 0,
                enabled: player.duration > 0,
                showKnob: player.hasCurrentTrack,
                restingTrackHeight: 5,
                activeTrackHeight: 7,
                restingKnobSize: 11,
                activeKnobSize: 13.5,
                hitHeight: 18,
                onDragChanged: { fraction in
                    isDragging = true
                    player.isScrubbing = true
                    dragProgress = fraction * player.duration
                },
                onDragEnded: { fraction in
                    player.seek(to: fraction * player.duration)
                    endDrag()
                }
            )
            HStack {
                Text(Formatters.duration(position))
                Spacer()
                Text("-\(Formatters.duration(max(0, player.duration - position)))")
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.62))
        }
        .onWindowVisibilityChange { visible in
            isWindowVisible = visible
        }
        .onAppear { syncObservation() }
        .onChange(of: isWindowVisible) { syncObservation() }
        .onDisappear {
            if let token = progressToken {
                player.endProgressObservation(token)
                progressToken = nil
            }
            if isDragging { endDrag() }
        }
    }

    private func syncObservation() {
        if isWindowVisible {
            if progressToken == nil {
                progressToken = player.beginProgressObservation()
            }
        } else {
            frozenProgress = player.currentPlaybackTime
            if let token = progressToken {
                player.endProgressObservation(token)
                progressToken = nil
            }
        }
    }

    private func endDrag() {
        isDragging = false
        player.isScrubbing = false
    }
}

// MARK: - Volume

struct ImmersiveVolumeBar: View {
    @Environment(PlayerService.self) private var player
    @State private var volumeBeforeMute: Float = 0.8

    var body: some View {
        HStack(spacing: 8) {
            LiquidGlassBareGlyphButton(
                systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.fill",
                size: 11, hitSize: 24
            ) {
                if player.volume > 0.001 {
                    volumeBeforeMute = player.volume
                    player.volume = 0
                } else {
                    player.volume = max(volumeBeforeMute, 0.25)
                }
            }
            .help(player.volume <= 0.001 ? "取消静音" : "静音")
            LiquidGlassPlumpSlider(
                fraction: Double(player.volume),
                restingTrackHeight: 4,
                activeTrackHeight: 5.5,
                restingKnobSize: 9,
                activeKnobSize: 11,
                hitHeight: 16,
                onDragChanged: { player.volume = Float($0) },
                onDragEnded: { player.volume = Float($0) }
            )
            LiquidGlassBareGlyphButton(systemName: "speaker.wave.3.fill", size: 11, hitSize: 24) {
                player.volume = min(1, player.volume + 0.15)
            }
            .help("增大音量")
        }
    }
}

// MARK: - Lyrics area

/// Synced lyrics, or a quiet line of type when there is nothing to follow.
struct ImmersiveLyrics: View {
    let style: LyricsStyle

    @Environment(PlayerService.self) private var player

    var body: some View {
        if let lyrics = player.lyrics {
            if !lyrics.isEmpty {
                SyncedLyricsView(style: style)
            } else {
                note(lyrics.isInstrumental ? "纯音乐，请欣赏" : "暂无歌词")
            }
        } else if player.hasCurrentTrack {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Color.clear
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: style.fontSize * 0.86, weight: .semibold))
            .foregroundStyle(.white.opacity(0.36))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
