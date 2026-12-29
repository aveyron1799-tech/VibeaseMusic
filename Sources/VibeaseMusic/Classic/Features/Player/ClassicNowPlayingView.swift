import SwiftUI

/// Immersive in-window now-playing page: ambient artwork backdrop, cover and a
/// Clear Liquid Glass console on the left, synced lyrics on the right.
struct ClassicNowPlayingView: View {
    var isFullScreen: Bool = false
    let onNavigate: (Destination) -> Void

    @Environment(PlayerService.self) private var player
    @Environment(SettingsManager.self) private var settings

    var body: some View {
        GeometryReader { geometry in
            let metrics = Metrics(size: geometry.size)
            ZStack {
                ImmersiveBackdrop(
                    artworkURL: player.currentTrack?.album.picUrl,
                    isDrifting: player.isPlaying
                )

                HStack(spacing: metrics.columnGap) {
                    leftColumn(side: metrics.coverSide)
                        .frame(width: metrics.coverSide)
                    ImmersiveLyrics(style: metrics.lyrics)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.leading, metrics.leadingInset)
                .padding(.trailing, metrics.trailingInset)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .overlay(alignment: .top) { topChrome }
        .ignoresSafeArea()
        // Keep clicks from falling through to the views underneath (the
        // classic sidebar carries the same account chip at its bottom).
        .contentShape(Rectangle())
        // Scope dark appearance strictly downward so opening Now Playing never
        // mutates the host NSWindow.appearance via `.preferredColorScheme(.dark)`.
        .environment(\.colorScheme, .dark)
        .onExitCommand { close() }
    }

    private struct Metrics {
        let coverSide: CGFloat
        let columnGap: CGFloat
        let leadingInset: CGFloat
        let trailingInset: CGFloat
        let lyrics: LyricsStyle

        init(size: CGSize) {
            // 368pt covers the title row, the console and the vertical margins.
            coverSide = min(max(size.height - 368, 264), max(size.width * 0.34, 300), 560)
            columnGap = max(size.width * 0.06, 44)
            leadingInset = max(size.width * 0.065, 48)
            trailingInset = max(size.width * 0.045, 36)
            let font = min(max(size.width * 0.0235, 24), 42).rounded()
            lyrics = LyricsStyle(
                fontSize: font,
                translationSize: (font * 0.58).rounded(),
                lineSpacing: (font * 0.92).rounded()
            )
        }
    }

    private func close() {
        player.showNowPlaying = false
    }

    // MARK: - Top chrome

    private var topChrome: some View {
        HStack {
            LiquidGlassBareGlyphButton(
                systemName: "chevron.down", size: 13, weight: .semibold, hitSize: 34, prominent: true
            ) { close() }
                .immersiveGlass(cornerRadius: 17)
                .help("收起")

            Spacer()

            HStack(spacing: 4) {
                LiquidGlassBareGlyphButton(
                    systemName: settings.showDesktopLyrics ? "captions.bubble.fill" : "captions.bubble",
                    size: 13, hitSize: 30, isActive: settings.showDesktopLyrics, showActiveDot: true,
                    prominent: true
                ) { settings.showDesktopLyrics.toggle() }
                    .help("桌面歌词")
                LiquidGlassBareGlyphButton(
                    systemName: "arrow.up.left.and.arrow.down.right", size: 12, weight: .semibold,
                    hitSize: 30, disabled: !player.hasCurrentTrack, prominent: true
                ) { ImmersiveStageController.shared.present() }
                    .help("全屏沉浸播放")
                    .accessibilityLabel("全屏沉浸播放")
            }
            .padding(.horizontal, 6)
            .frame(height: 34)
            .immersiveGlass(cornerRadius: 17)
        }
        .padding(.horizontal, 24)
        // Below the title bar's drag region, which would otherwise swallow clicks.
        .padding(.top, isFullScreen ? 20 : 40)
    }

    // MARK: - Left column

    private func leftColumn(side: CGFloat) -> some View {
        VStack(spacing: 0) {
            ImmersiveArtwork(artworkURL: player.currentTrack?.album.picUrl, side: side)
                .scaleEffect(player.isPlaying ? 1 : 0.955)
                .animation(.spring(response: 0.5, dampingFraction: 0.78), value: player.isPlaying)

            identityRow
                .padding(.top, 22)

            VStack(spacing: 8) {
                ImmersiveScrubber()
                ImmersiveTransport(spacing: 18, spread: true)
                ImmersiveVolumeBar()
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)
            .immersiveGlass(cornerRadius: 26)
            .padding(.top, 18)
        }
        .padding(.top, 24)
    }

    private var identityRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                titleLabel
                    .frame(height: 25)
                creditLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let track = player.currentTrack {
                HStack(spacing: 2) {
                    LiquidGlassHeartButton(trackID: track.id, size: 16, hitSize: 32)
                    ClassicAddToPlaylistButton(track: track, size: 14.5)
                }
            }
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private var titleLabel: some View {
        let title = ClassicMarqueeText(
            text: player.currentTrack?.name ?? String(localized: "未在播放"),
            font: .system(size: 20, weight: .bold)
        )
        .foregroundStyle(.white.opacity(0.96))

        if let album = player.currentTrack?.album, album.id > 0 {
            Button { onNavigate(.album(album.id)) } label: { title.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .help("打开专辑：\(album.name)")
        } else {
            title
        }
    }

    @ViewBuilder
    private var creditLine: some View {
        if let track = player.currentTrack {
            HStack(spacing: 4) {
                if track.fee == 1 {
                    GlassMicroBadge(text: "VIP")
                        .padding(.trailing, 2)
                }
                ForEach(Array(track.artists.enumerated()), id: \.offset) { index, artist in
                    if index > 0 { Text("/").opacity(0.6) }
                    if artist.id > 0 {
                        Button(artist.name) { onNavigate(.artist(artist.id)) }
                            .buttonStyle(.plain)
                            .help("打开歌手：\(artist.name)")
                            .layoutPriority(1)
                    } else {
                        Text(artist.name)
                    }
                }
                if track.album.id > 0 {
                    Text("·").opacity(0.6)
                    Button(track.album.name) { onNavigate(.album(track.album.id)) }
                        .buttonStyle(.plain)
                        .help("打开专辑：\(track.album.name)")
                }
            }
            .font(.system(size: 13.5))
            .foregroundStyle(.white.opacity(0.62))
            .lineLimit(1)
        }
    }
}
