import SwiftUI

/// Floating Clear Liquid Glass bottom player bar aligned with the menu bar
/// player's optical language: zero accent color, bare-glyph transport controls,
/// plump grooved sliders, concentric corner radii, and an optional artwork-driven
/// diffused gradient backdrop controlled independently in Settings.
struct ClassicPlayerBar: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings
    @Environment(\.classicSidebarLeadingInset) private var sidebarLeadingInset
    @Environment(\.classicSidebarResizing) private var isResizing
    @Environment(\.colorScheme) private var colorScheme

    @State private var isHoveringCover = false
    @State private var volumeBeforeMute: Float = 0.8
    @State private var diffusedPalette: ArtworkDiffusedPalette = .fallback

    private var isDark: Bool { colorScheme == .dark }
    private var isDiffused: Bool { settings.playerBarDiffusedGradient }
    private var controlPalette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: isDark, diffused: isDiffused)
    }

    private var glassTint: Color {
        if isDiffused {
            return isDark
                ? Color(white: 0.06).opacity(0.32)
                : Color.white.opacity(0.52)
        }
        // Match ClassicSidebarView's strictly achromatic neutral crystal tint.
        return isDark
            ? Color(white: 0.08).opacity(0.52)
            : Color.white.opacity(0.56)
    }

    var body: some View {
        let radius = ClassicTheme.Radius.playerBar
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        GeometryReader { proxy in
            let barWidth = proxy.size.width
            let showInlineVolume = barWidth >= 840
            let showUnblockBadge = barWidth >= 920 && player.unblockSource != nil
            let maxSide = max(180, (barWidth - 24 - 24 - 260) / 2)
            let sideWidth = min(showInlineVolume ? (showUnblockBadge ? 280 : 268) : 210, maxSide)

            HStack(spacing: 12) {
                songInfoSection
                    .frame(width: sideWidth, alignment: .leading)
                centerSection
                    .frame(maxWidth: .infinity)
                optionsSection(
                    showInlineVolume: showInlineVolume,
                    showUnblockBadge: showUnblockBadge
                )
                .frame(width: sideWidth, alignment: .trailing)
            }
            .padding(.horizontal, 10)
        }
        .frame(height: ClassicTheme.Layout.playerBarHeight)
        .background {
            ZStack {
                // 1. Native pure Clear Liquid Glass refraction backing
                ClearLiquidGlassBacking(cornerRadius: radius, tint: glassTint)

                // 2. Optional artwork-driven diffused mesh gradient (toggleable in Settings)
                if isDiffused {
                    DiffusedGlassGradientBackdrop(
                        palette: diffusedPalette,
                        cornerRadius: radius,
                        meshOpacity: isDark ? 0.46 : 0.26,
                        highlightOpacity: isDark ? 0.24 : 0.20,
                        accentOpacity: isDark ? 0.30 : 0.22
                    )
                    .transition(.opacity)
                    .allowsHitTesting(false)

                    // Soft light-mode veil preserves watercolor tint while keeping dark glyphs crisp.
                    if !isDark {
                        shape
                            .fill(Color.white.opacity(0.18))
                            .allowsHitTesting(false)
                    }
                }

                // 3. Neutral crystalline diagonal catch-light matching ClassicSidebarView
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(isDark ? 0.045 : 0.48), location: 0.0),
                        .init(color: .white.opacity(isDark ? 0.015 : 0.14), location: 0.24),
                        .init(color: .clear, location: 0.54),
                        .init(color: .white.opacity(isDark ? 0.02 : 0.16), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(shape)
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .background {
            GlassPanelShadow(
                cornerRadius: radius,
                isVisible: true,
                isDark: isDark,
                radius: isDark ? 18 : 16,
                yOffset: 6
            )
        }
        .padding(.leading, sidebarLeadingInset > 0 ? sidebarLeadingInset + 10 : 12)
        .padding(.trailing, 12)
        .padding(.bottom, 10)
        .animation(.easeInOut(duration: 0.35), value: isDiffused)
        .animation(isResizing ? nil : .spring(response: 0.26, dampingFraction: 0.90), value: sidebarLeadingInset)
        .task(id: "\(player.currentTrack?.album.picUrl ?? "")-\(isDiffused)") {
            guard isDiffused else { return }
            await loadDiffusedPalette()
        }
    }

    private func loadDiffusedPalette() async {
        // Share the exact 160px cache key with MenuBarPlayerView to avoid duplicate extraction.
        guard let url = player.currentTrack?.album.picUrl?.resizedImageURL(160) else {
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

    // MARK: - Left: concentric cover + titles + achromatic actions

    private var songInfoSection: some View {
        let p = controlPalette
        return HStack(spacing: 10) {
            artworkButton
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    ClassicMarqueeText(
                        text: player.currentTrack?.name ?? String(localized: "未在播放"),
                        font: .system(size: 13, weight: .semibold),
                        isActive: !player.showNowPlaying
                    )
                    .foregroundStyle(p.base.opacity(p.primaryOpacity))
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 0.5)
                    .frame(height: 17)
                    .help(player.currentTrack?.name ?? String(localized: "未在播放"))

                    if player.currentTrack?.fee == 1 {
                        GlassMicroBadge(text: "VIP", diffused: isDiffused)
                    }
                }
                Text(player.currentTrack?.artistNames ?? "VibeaseMusic")
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(p.base.opacity(p.secondaryOpacity))
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius * 0.75, y: 0.5)
                    .lineLimit(1)
                    .help(player.currentTrack?.artistNames ?? "VibeaseMusic")
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let track = player.currentTrack {
                HStack(spacing: 2) {
                    LiquidGlassHeartButton(trackID: track.id, size: 14, hitSize: 28, diffused: isDiffused)
                    ClassicAddToPlaylistButton(track: track, size: 13.5)
                }
            }
        }
    }

    private var artworkButton: some View {
        // Concentric with the 22pt outer bar radius: (62 - 42) / 2 = 10pt inset → 12pt cover radius.
        let coverShape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let p = controlPalette

        return Button {
            guard player.hasCurrentTrack else { return }
            player.showNowPlaying = true
        } label: {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128)) {
                ZStack {
                    LinearGradient(
                        colors: [
                            p.base.opacity(isDark ? 0.12 : 0.07),
                            p.base.opacity(isDark ? 0.05 : 0.03),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(p.base.opacity(isDark ? 0.45 : 0.35))
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(coverShape)
            .overlay(
                coverShape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [.white.opacity(0.36), .white.opacity(0.10)]
                            : [.white.opacity(0.88), .black.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
            )
            .shadow(color: .black.opacity(isDark ? 0.26 : 0.14), radius: 6, y: 2.5)
            .scaleEffect(isHoveringCover && player.hasCurrentTrack ? 1.04 : 1.0)
            .animation(.spring(response: 0.34, dampingFraction: 0.80), value: isHoveringCover)
        }
        .buttonStyle(.plain)
        .disabled(!player.hasCurrentTrack)
        .onHover { isHoveringCover = $0 }
        .help("打开播放页")
        // Have the page's colors ready before it is opened.
        .task(id: player.currentTrack?.album.picUrl) {
            guard let artworkURL = player.currentTrack?.album.picUrl else { return }
            _ = await ImmersiveBackdropArtwork.load(for: artworkURL)
        }
    }

    // MARK: - Center: bare-glyph transport + plump scrubber

    private var centerSection: some View {
        let p = controlPalette
        return VStack(spacing: 2) {
            HStack(spacing: 14) {
                if player.isFMMode {
                    LiquidGlassBareGlyphButton(
                        systemName: "trash",
                        size: 13,
                        weight: .medium,
                        hitSize: 26,
                        diffused: isDiffused
                    ) {
                        player.fmTrash()
                    }
                    .help("不喜欢，换一首")
                } else {
                    LiquidGlassBareGlyphButton(
                        systemName: "shuffle",
                        size: 13,
                        weight: .medium,
                        hitSize: 26,
                        isActive: player.shuffleEnabled,
                        showActiveDot: true,
                        diffused: isDiffused
                    ) {
                        player.toggleShuffle()
                    }
                    .help("随机播放")
                }

                HStack(spacing: 14) {
                    LiquidGlassBareGlyphButton(
                        systemName: "backward.end.fill",
                        size: 14.5,
                        weight: .semibold,
                        hitSize: 28,
                        disabled: !player.hasCurrentTrack || player.isFMMode,
                        prominent: true,
                        diffused: isDiffused
                    ) {
                        player.previous()
                    }
                    .help("上一首")

                    LiquidGlassPlayPauseButton(
                        isPlaying: player.isPlaying,
                        isBuffering: player.isBuffering,
                        enabled: player.hasCurrentTrack,
                        size: 19.5,
                        hitSize: 34,
                        diffused: isDiffused
                    ) {
                        player.togglePlayPause()
                    }
                    .help(player.isPlaying ? "暂停" : "播放")

                    LiquidGlassBareGlyphButton(
                        systemName: "forward.end.fill",
                        size: 14.5,
                        weight: .semibold,
                        hitSize: 28,
                        disabled: !player.hasCurrentTrack,
                        prominent: true,
                        diffused: isDiffused
                    ) {
                        player.next()
                    }
                    .help("下一首")
                }

                if player.isFMMode {
                    Image(systemName: "wind")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.base.opacity(p.activeIconOpacity))
                        .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 1)
                        .frame(width: 26, height: 26)
                        .help("私人漫游中")
                } else {
                    LiquidGlassBareGlyphButton(
                        systemName: player.repeatMode == .one ? "repeat.1" : "repeat",
                        size: 13,
                        weight: .medium,
                        hitSize: 26,
                        isActive: player.repeatMode != .off,
                        showActiveDot: true,
                        diffused: isDiffused
                    ) {
                        player.cycleRepeatMode()
                    }
                    .help("循环模式")
                }
            }
            .frame(height: 32)

            ClassicScrubberLane(diffused: isDiffused, isActive: !player.showNowPlaying)
        }
        .padding(.vertical, 4)
        .opacity(player.hasCurrentTrack ? 1 : 0.55)
    }

    // MARK: - Right: unblock source badge / panels / inline or popover volume

    private func optionsSection(showInlineVolume: Bool, showUnblockBadge: Bool) -> some View {
        HStack(spacing: 4) {
            if showUnblockBadge, let source = player.unblockSource {
                GlassMicroBadge(text: String(localized: "音源"), diffused: isDiffused)
                    .padding(.trailing, 3)
                    .help("来自 \(source)")
            }

            LiquidGlassBareGlyphButton(
                systemName: player.activePanel == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                size: 13,
                hitSize: 28,
                isActive: player.activePanel == .lyrics,
                showActiveDot: true,
                diffused: isDiffused
            ) {
                player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
            }
            .help("歌词")

            LiquidGlassBareGlyphButton(
                systemName: settings.showDesktopLyrics ? "captions.bubble.fill" : "captions.bubble",
                size: 13,
                hitSize: 28,
                isActive: settings.showDesktopLyrics,
                showActiveDot: true,
                diffused: isDiffused
            ) {
                settings.showDesktopLyrics.toggle()
            }
            .help("桌面歌词")

            LiquidGlassBareGlyphButton(
                systemName: "list.bullet",
                size: 13,
                hitSize: 28,
                isActive: player.activePanel == .queue,
                showActiveDot: true,
                diffused: isDiffused
            ) {
                player.activePanel = player.activePanel == .queue ? nil : .queue
            }
            .help("播放队列")

            LiquidGlassBareGlyphButton(
                systemName: "waveform",
                size: 13,
                hitSize: 28,
                disabled: !player.hasCurrentTrack,
                diffused: isDiffused
            ) {
                SamplerWindowController.shared.show(loadingCurrentSong: true)
            }
            .help("采样这首歌")

            if showInlineVolume {
                PlayerBarInlineVolumeControl(
                    volumeBeforeMute: $volumeBeforeMute,
                    diffused: isDiffused
                )
                .padding(.leading, 4)
                .padding(.trailing, 4)
            } else {
                ClassicVolumeControl(diffused: isDiffused)
            }
        }
    }
}

// MARK: - Achromatic Micro Badge (VIP / Unblock Source)

struct GlassMicroBadge: View {
    let text: String
    var diffused: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let fill = isDark ? Color.white.opacity(diffused ? 0.14 : 0.10) : Color.black.opacity(0.065)
        let stroke = isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.11)
        let fg = isDark ? Color.white.opacity(0.82) : Color.black.opacity(0.68)

        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .tracking(0.3)
            .foregroundStyle(fg)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.6))
    }
}

// MARK: - Icon button (shared with ClassicAddToPlaylistButton)

struct ClassicPlayerIconButton: View {
    let icon: String
    var size: CGFloat = 13.5
    var isActive = false
    var disabled = false
    let action: () -> Void

    @Environment(SettingsManager.self) private var settings

    var body: some View {
        LiquidGlassBareGlyphButton(
            systemName: icon,
            size: size,
            hitSize: 28,
            isActive: isActive,
            showActiveDot: true,
            disabled: disabled,
            diffused: settings.playerBarDiffusedGradient,
            action: action
        )
    }
}

// MARK: - Like button

struct ClassicLikeButton: View {
    let trackID: Int
    var size: CGFloat = 14

    @Environment(SettingsManager.self) private var settings

    var body: some View {
        LiquidGlassHeartButton(
            trackID: trackID,
            size: size,
            hitSize: 28,
            diffused: settings.playerBarDiffusedGradient
        )
    }
}

// MARK: - Plump Scrubber Lane

struct ClassicScrubberLane: View {
    var diffused: Bool = false
    var isActive: Bool = true

    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    @AppStorage("playerBar.showRemainingTime") private var showRemainingTime = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    @State private var isWindowVisible = true
    @State private var frozenProgress: Double = 0
    @State private var progressToken: UUID?

    private var effectivelyActive: Bool { isActive && isWindowVisible }

    private var currentValue: Double {
        if isDragging { return dragProgress }
        return effectivelyActive ? player.progress : frozenProgress
    }

    private var fraction: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(currentValue / player.duration, 0), 1)
    }

    private var trailingTimeText: String {
        if showRemainingTime {
            let remaining = max(0, player.duration - currentValue)
            return "-\(Formatters.duration(remaining))"
        }
        return Formatters.duration(player.duration)
    }

    var body: some View {
        let p = LiquidGlassControlPalette(isDark: colorScheme == .dark, diffused: diffused)
        HStack(spacing: 8) {
            Text(Formatters.duration(currentValue))
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundStyle(p.base.opacity(p.secondaryOpacity))
                .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius * 0.7, y: 0.5)
                .frame(width: 34, alignment: .trailing)

            LiquidGlassPlumpSlider(
                fraction: fraction,
                enabled: player.duration > 0,
                showKnob: player.hasCurrentTrack,
                restingTrackHeight: 4.5,
                activeTrackHeight: 6.0,
                restingKnobSize: 9.5,
                activeKnobSize: 11.5,
                hitHeight: 15,
                diffused: diffused,
                onDragChanged: { pct in
                    isDragging = true
                    player.isScrubbing = true
                    dragProgress = pct * player.duration
                },
                onDragEnded: { pct in
                    defer {
                        isDragging = false
                        player.isScrubbing = false
                    }
                    let target = pct * player.duration
                    dragProgress = target
                    player.seek(to: target)
                }
            )

            Button {
                showRemainingTime.toggle()
            } label: {
                Text(trailingTimeText)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(p.base.opacity(p.secondaryOpacity))
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius * 0.7, y: 0.5)
                    .frame(width: 38, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("点击切换剩余时间 / 总时长")
        }
        .frame(maxWidth: 460)
        .onWindowVisibilityChange { visible in
            isWindowVisible = visible
        }
        .onAppear { syncObservation() }
        .onChange(of: effectivelyActive) { syncObservation() }
        .onDisappear {
            if let token = progressToken {
                player.endProgressObservation(token)
                progressToken = nil
            }
            if isDragging {
                isDragging = false
                player.isScrubbing = false
            }
        }
    }

    private func syncObservation() {
        if effectivelyActive {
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
}

// MARK: - Inline Horizontal Plump Volume Bar (Wide Layout)

private struct PlayerBarInlineVolumeControl: View {
    @Environment(PlayerService.self) private var player
    @Binding var volumeBeforeMute: Float
    var diffused: Bool = false

    private var muteIcon: String {
        switch player.volume {
        case ...0.001: return "speaker.slash.fill"
        case ..<0.38: return "speaker.wave.1.fill"
        case ..<0.75: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            LiquidGlassBareGlyphButton(
                systemName: muteIcon,
                size: 11.5,
                weight: .medium,
                hitSize: 24,
                diffused: diffused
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
                enabled: true,
                showKnob: true,
                restingTrackHeight: 4.0,
                activeTrackHeight: 5.5,
                restingKnobSize: 8.5,
                activeKnobSize: 10.5,
                hitHeight: 14,
                diffused: diffused,
                onDragChanged: { pct in
                    player.volume = Float(pct)
                },
                onDragEnded: { pct in
                    player.volume = Float(pct)
                }
            )
            .frame(width: 74)
        }
    }
}

// MARK: - Compact Popover Volume Control (Narrow Layout & Now Playing)

struct ClassicVolumeControl: View {
    var diffused: Bool = false

    @Environment(PlayerService.self) private var player
    @State private var showPopover = false
    @State private var volumeBeforeMute: Float = 0.8

    var body: some View {
        LiquidGlassBareGlyphButton(
            systemName: volumeIcon,
            size: 13,
            hitSize: 28,
            isActive: showPopover,
            showActiveDot: true,
            diffused: diffused
        ) {
            showPopover.toggle()
        }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            HStack(spacing: 8) {
                LiquidGlassBareGlyphButton(
                    systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.fill",
                    size: 11,
                    hitSize: 22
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
                    enabled: true,
                    showKnob: true,
                    restingTrackHeight: 4.5,
                    activeTrackHeight: 6.0,
                    restingKnobSize: 10.0,
                    activeKnobSize: 11.5,
                    hitHeight: 16,
                    onDragChanged: { player.volume = Float($0) },
                    onDragEnded: { player.volume = Float($0) }
                )
                .frame(width: 112)

                LiquidGlassBareGlyphButton(
                    systemName: "speaker.wave.3.fill",
                    size: 11,
                    hitSize: 22
                ) {
                    player.volume = min(1.0, player.volume + 0.15)
                }
                .help("增大音量")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .help("音量")
    }

    private var volumeIcon: String {
        switch player.volume {
        case ...0.001: return "speaker.slash.fill"
        case ..<0.4: return "speaker.wave.1.fill"
        case ..<0.75: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
