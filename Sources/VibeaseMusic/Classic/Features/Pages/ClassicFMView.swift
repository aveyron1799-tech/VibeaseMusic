// Classic theme: Personal FM page redesigned in the Clear Liquid Glass optical
// language matching ClassicPlayerBar, ClassicSidebarView, and ClassicNowPlayingView.
import SwiftUI

/// 私人漫游 — immersive Clear Liquid Glass personal FM page.
struct ClassicFMView: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.openLogin) private var openLogin
    @Environment(\.colorScheme) private var colorScheme

    @State private var diffusedPalette: ArtworkDiffusedPalette = .fallback
    @State private var isHoveringCover = false
    @State private var isHoveringStart = false
    @State private var isHoveringLogin = false
    @State private var showAddToPlaylist = false

    private var isDark: Bool { colorScheme == .dark }

    private var controlPalette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: isDark, diffused: true)
    }

    private var track: Track? {
        player.isFMMode ? player.currentTrack : nil
    }

    private var dockGlassTint: Color {
        isDark
            ? Color(white: 0.08).opacity(0.46)
            : Color.white.opacity(0.58)
    }

    var body: some View {
        GeometryReader { geometry in
            let maxHeightBased = geometry.size.height - 270
            let maxWidthBased = geometry.size.width - 120
            let coverSize = min(312, max(164, min(maxHeightBased, maxWidthBased)))

            Group {
                if account.hasAuthCookie {
                    content(coverSize: coverSize)
                } else {
                    loginPrompt
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        // Full-bleed artwork-driven diffused aurora extends behind the floating Clear Liquid Glass sidebar & player bar.
        .background { backdrop.ignoresSafeArea() }
        .preference(key: ClassicSuppressTopFadeKey.self, value: true)
        .navigationTitle("漫游")
        .toolbarBackgroundVisibility(.hidden, for: .automatic)
        .task(id: track?.album.picUrl ?? "fm-idle") {
            await loadDiffusedPalette()
        }
    }

    // MARK: - Artwork-Driven Diffused Backdrop

    private var backdrop: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)

            DiffusedGlassGradientBackdrop(
                palette: diffusedPalette,
                cornerRadius: 0,
                meshOpacity: isDark ? 0.58 : 0.28,
                highlightOpacity: isDark ? 0.30 : 0.24,
                accentOpacity: isDark ? 0.36 : 0.24
            )
            .ignoresSafeArea()

            // Soft atmospheric depth veil keeping typography razor-sharp in both light and dark modes.
            LinearGradient(
                stops: isDark
                    ? [
                        .init(color: Color.black.opacity(0.24), location: 0.0),
                        .init(color: Color.black.opacity(0.10), location: 0.45),
                        .init(color: Color.black.opacity(0.38), location: 1.0),
                    ]
                    : [
                        .init(color: Color.white.opacity(0.48), location: 0.0),
                        .init(color: Color.white.opacity(0.30), location: 0.48),
                        .init(color: Color.white.opacity(0.58), location: 1.0),
                    ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
        .animation(.easeInOut(duration: 0.65), value: diffusedPalette)
    }

    private func loadDiffusedPalette() async {
        guard let url = track?.album.picUrl?.resizedImageURL(160) else {
            withAnimation(.easeInOut(duration: 0.55)) {
                diffusedPalette = .fallback
            }
            return
        }
        let cacheKey = url.absoluteString
        if let cached = ArtworkDiffusedPalette.cached(for: cacheKey) {
            withAnimation(.easeInOut(duration: 0.55)) {
                diffusedPalette = cached
            }
            return
        }
        if let image = await ImageCache.shared.image(for: url) {
            let extracted = await ArtworkDiffusedPalette.extractAsync(from: image, cacheKey: cacheKey)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.65)) {
                diffusedPalette = extracted
            }
        }
    }

    // MARK: - Main Content

    private func content(coverSize: CGFloat) -> some View {
        let p = controlPalette
        return VStack(spacing: 22) {
            statusPill

            coverArtwork(size: coverSize)

            VStack(spacing: 6) {
                HStack(spacing: 7) {
                    Text(track?.name ?? String(localized: "私人漫游"))
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(p.base.opacity(p.primaryOpacity))
                        .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 0.5)
                        .lineLimit(1)

                    if track?.fee == 1 {
                        GlassMicroBadge(text: "VIP", diffused: true)
                    }
                }

                Text(subtitleText)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(p.base.opacity(p.secondaryOpacity))
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius * 0.75, y: 0.5)
                    .lineLimit(1)
            }
            .frame(maxWidth: 460)

            if player.isFMMode {
                fmControlDock
            } else {
                startFMButton
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 16)
    }

    private var subtitleText: String {
        guard let track else {
            return String(localized: "根据你的听歌口味，持续发现契合心境的好音乐")
        }
        let albumName = track.album.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if albumName.isEmpty {
            return track.artistNames
        }
        return "\(track.artistNames) · \(albumName)"
    }

    // MARK: - Top Status Pill

    private var statusPill: some View {
        let p = controlPalette
        let radius: CGFloat = 14
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let active = player.isFMMode && player.isPlaying

        return HStack(spacing: 6) {
            Image(systemName: "wind")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(p.base.opacity(active ? p.activeIconOpacity : p.secondaryOpacity))

            Text(
                player.isFMMode
                    ? (player.isPlaying ? String(localized: "私人漫游 · 正在播放") : String(localized: "私人漫游 · 已暂停"))
                    : String(localized: "私人漫游")
            )
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(p.base.opacity(p.secondaryOpacity))

            if active {
                Circle()
                    .fill(p.base.opacity(p.activeIconOpacity))
                    .frame(width: 5, height: 5)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background { glassPanelSurface(cornerRadius: radius, tint: dockGlassTint) }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
    }

    // MARK: - Cover Artwork

    private func coverArtwork(size: CGFloat) -> some View {
        let radius: CGFloat = 22
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isActivePlaying = player.isPlaying && player.isFMMode

        return Button {
            if player.isFMMode, player.hasCurrentTrack {
                player.showNowPlaying = true
            } else {
                player.startFM()
            }
        } label: {
            ZStack {
                if let cover = track?.album.picUrl?.resizedImageURL(768) {
                    CachedAsyncImage(url: cover)
                        .frame(width: size, height: size)
                        .clipShape(shape)
                        .overlay(
                            shape.strokeBorder(
                                LinearGradient(
                                    colors: isDark
                                        ? [.white.opacity(0.32), .white.opacity(0.08), .white.opacity(0.16)]
                                        : [.white.opacity(0.92), .white.opacity(0.30), .black.opacity(0.10)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                        )
                } else {
                    idleGlassCover(size: size, cornerRadius: radius)
                }
            }
            .frame(width: size, height: size)
            .background {
                GlassPanelShadow(
                    cornerRadius: radius,
                    isVisible: true,
                    isDark: isDark,
                    radius: isDark ? 28 : 22,
                    yOffset: 12
                )
            }
            .scaleEffect(isHoveringCover ? (isActivePlaying ? 1.02 : 0.98) : (isActivePlaying ? 1.0 : 0.95))
            .animation(.spring(response: 0.42, dampingFraction: 0.78), value: isActivePlaying)
            .animation(.spring(response: 0.30, dampingFraction: 0.80), value: isHoveringCover)
        }
        .buttonStyle(.plain)
        .onHover { isHoveringCover = $0 }
        .help(player.isFMMode ? String(localized: "打开沉浸播放页") : String(localized: "点击开始私人漫游"))
    }

    private func idleGlassCover(size: CGFloat, cornerRadius: CGFloat) -> some View {
        let p = controlPalette
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return ZStack {
            glassPanelSurface(cornerRadius: cornerRadius, tint: dockGlassTint)

            // Concentric frosted glass disc rings
            ForEach([0.74, 0.54, 0.34], id: \.self) { ratio in
                Circle()
                    .strokeBorder(
                        p.base.opacity(isDark ? 0.10 : 0.08),
                        lineWidth: 0.8
                    )
                    .frame(width: size * ratio, height: size * ratio)
            }

            Image(systemName: "wind")
                .font(.system(size: size * 0.20, weight: .ultraLight))
                .foregroundStyle(p.base.opacity(isDark ? 0.68 : 0.56))
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: cornerRadius, tone: .adaptive(colorScheme)))
    }

    // MARK: - Clear Liquid Glass Control Dock

    private var fmControlDock: some View {
        let radius: CGFloat = 29
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return HStack(spacing: 8) {
            LiquidGlassBareGlyphButton(
                systemName: "trash",
                size: 15.5,
                weight: .medium,
                hitSize: 40,
                diffused: true
            ) {
                player.fmTrash()
            }
            .help("不喜欢，换一首")
            .accessibilityLabel("不喜欢，换一首")

            dockDivider

            HStack(spacing: 10) {
                LiquidGlassPlayPauseButton(
                    isPlaying: player.isPlaying,
                    isBuffering: player.isBuffering,
                    enabled: player.hasCurrentTrack,
                    size: 22,
                    hitSize: 46,
                    diffused: true
                ) {
                    player.togglePlayPause()
                }
                .help(player.isPlaying ? "暂停" : "播放")

                LiquidGlassBareGlyphButton(
                    systemName: "forward.end.fill",
                    size: 16.5,
                    weight: .semibold,
                    hitSize: 40,
                    prominent: true,
                    diffused: true
                ) {
                    player.fmNext()
                }
                .help("下一首")
                .accessibilityLabel("下一首")
            }

            if let track {
                dockDivider

                LiquidGlassHeartButton(
                    trackID: track.id,
                    size: 16,
                    hitSize: 40,
                    diffused: true
                )

                LiquidGlassBareGlyphButton(
                    systemName: "text.badge.plus",
                    size: 15.5,
                    weight: .medium,
                    hitSize: 40,
                    isActive: showAddToPlaylist,
                    diffused: true
                ) {
                    showAddToPlaylist.toggle()
                }
                .help("收藏到歌单")
                .accessibilityLabel("收藏到歌单")
                .popover(isPresented: $showAddToPlaylist, arrowEdge: .top) {
                    ClassicAddToPlaylistPickerContent(track: track, isPopover: true) {
                        showAddToPlaylist = false
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 58)
        .background { glassPanelSurface(cornerRadius: radius, tint: dockGlassTint) }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .background {
            GlassPanelShadow(
                cornerRadius: radius,
                isVisible: true,
                isDark: isDark,
                radius: isDark ? 20 : 16,
                yOffset: 7
            )
        }
    }

    private var dockDivider: some View {
        Rectangle()
            .fill(controlPalette.base.opacity(isDark ? 0.14 : 0.10))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 2)
    }

    // MARK: - Clear Liquid Glass CTA Button

    private var startFMButton: some View {
        let p = controlPalette
        let radius: CGFloat = 24
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return Button {
            player.startFM()
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "play.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                Text("开始漫游")
                    .font(.system(size: 14.5, weight: .semibold))
            }
            .foregroundStyle(p.base.opacity(p.activeIconOpacity))
            .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 0.5)
            .padding(.horizontal, 28)
            .frame(height: 48)
            .background {
                ZStack {
                    glassPanelSurface(cornerRadius: radius, tint: dockGlassTint, interactive: true)
                    if isHoveringStart {
                        shape
                            .fill(p.base.opacity(isDark ? 0.08 : 0.05))
                            .allowsHitTesting(false)
                    }
                }
            }
            .clipShape(shape)
            .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
            .background {
                GlassPanelShadow(
                    cornerRadius: radius,
                    isVisible: true,
                    isDark: isDark,
                    radius: isDark ? 18 : 14,
                    yOffset: 6
                )
            }
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.95, pressedOpacity: 0.85))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHoveringStart = hovering }
        }
    }

    // MARK: - Logged-Out Glass Card

    private var loginPrompt: some View {
        let p = controlPalette
        let cardRadius: CGFloat = 24
        let cardShape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
        let btnRadius: CGFloat = 20
        let btnShape = RoundedRectangle(cornerRadius: btnRadius, style: .continuous)

        return VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(p.base.opacity(isDark ? 0.10 : 0.06))
                    .frame(width: 64, height: 64)
                    .overlay(
                        Circle()
                            .strokeBorder(p.base.opacity(isDark ? 0.18 : 0.10), lineWidth: 0.7)
                    )
                Image(systemName: "wind")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(p.base.opacity(p.primaryOpacity))
            }

            VStack(spacing: 6) {
                Text("登录后开启私人漫游")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.base.opacity(p.primaryOpacity))
                Text("网易云会根据你的听歌口味持续推荐好音乐")
                    .font(.system(size: 13))
                    .foregroundStyle(p.base.opacity(p.secondaryOpacity))
                    .multilineTextAlignment(.center)
            }

            Button {
                openLogin()
            } label: {
                Text("登录")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(p.base.opacity(p.activeIconOpacity))
                    .padding(.horizontal, 28)
                    .frame(height: 40)
                    .background {
                        ZStack {
                            glassPanelSurface(cornerRadius: btnRadius, tint: dockGlassTint, interactive: true)
                            if isHoveringLogin {
                                btnShape
                                    .fill(p.base.opacity(isDark ? 0.08 : 0.05))
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .clipShape(btnShape)
                    .overlay(DualSpecularRim(cornerRadius: btnRadius, tone: .adaptive(colorScheme)))
            }
            .buttonStyle(GlassPressStyle(pressScale: 0.95, pressedOpacity: 0.85))
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.15)) { isHoveringLogin = hovering }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 32)
        .frame(maxWidth: 360)
        .background { glassPanelSurface(cornerRadius: cardRadius, tint: dockGlassTint) }
        .clipShape(cardShape)
        .overlay(DualSpecularRim(cornerRadius: cardRadius, tone: .adaptive(colorScheme)))
        .background {
            GlassPanelShadow(
                cornerRadius: cardRadius,
                isVisible: true,
                isDark: isDark,
                radius: isDark ? 22 : 18,
                yOffset: 8
            )
        }
    }

    // MARK: - Shared Clear Liquid Glass Panel Surface

    private func glassPanelSurface(
        cornerRadius: CGFloat,
        tint: Color,
        interactive: Bool = false
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack {
            ClearLiquidGlassBacking(cornerRadius: cornerRadius, tint: tint, interactive: interactive)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.06 : 0.48), location: 0.0),
                    .init(color: .white.opacity(isDark ? 0.02 : 0.14), location: 0.24),
                    .init(color: .clear, location: 0.54),
                    .init(color: .white.opacity(isDark ? 0.025 : 0.16), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
            .allowsHitTesting(false)
        }
    }
}
