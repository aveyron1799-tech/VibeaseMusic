import AppKit
import SwiftUI

// MARK: - Menu Bar Status Label

struct MenuBarStatusLabel: View {
    @Environment(PlayerService.self) private var player
    @State private var waveformColor: Color = .white.opacity(0.92)

    private var showPlayingPill: Bool {
        player.isPlaying && player.currentTrack != nil
    }

    var body: some View {
        Group {
            if showPlayingPill, let track = player.currentTrack {
                HStack(spacing: 6) {
                    CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(64), animated: false) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(0.14))
                    }
                    .frame(width: 15.5, height: 15.5)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5)
                    )

                    Image(systemName: "waveform")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(waveformColor)
                        .symbolEffect(.variableColor.iterative, options: .repeating)
                }
                .frame(width: 52, height: 21)
                .background {
                    Capsule()
                        .fill(Color.black.opacity(0.90))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                        )
                }
                .transition(.scale(scale: 0.86).combined(with: .opacity))
            } else {
                MenuBarBeamedNotesIcon()
                    .foregroundStyle(.primary)
                    .frame(width: 14, height: 15.5)
                    .frame(width: 18, height: 22)
                    .transition(.scale(scale: 0.86).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.84), value: showPlayingPill)
        .task(id: player.currentTrack?.album.picUrl) {
            await updateWaveformColor()
        }
    }

    private func updateWaveformColor() async {
        guard let url = player.currentTrack?.album.picUrl?.resizedImageURL(160) else {
            waveformColor = .white.opacity(0.92)
            return
        }
        let key = url.absoluteString
        if let cached = MenuBarDiffusedPalette.cached(for: key) {
            waveformColor = cached.glowHighlight
            return
        }
        if let image = await ImageCache.shared.image(for: url) {
            let palette = await MenuBarDiffusedPalette.extractAsync(from: image, cacheKey: key)
            guard !Task.isCancelled else { return }
            waveformColor = palette.glowHighlight
        } else {
            waveformColor = .white.opacity(0.92)
        }
    }
}

/// Sculpted beamed double-note icon (Option C), tightly normalized to its bounding box
/// and drawn as separate non-cancelling primitives so overlapping stems and beam stay solid.
struct MenuBarBeamedNotesIcon: View {
    private static let designSize = CGSize(width: 15.2, height: 18.2)
    static let iconSize = CGSize(width: 14, height: 15.5)

    private struct Primitives {
        let filledParts: [Path]
        let beam: Path
        let beamLineWidth: CGFloat
    }

    private static func primitives(in rect: CGRect) -> Primitives {
        let sx = rect.width / designSize.width
        let sy = rect.height / designSize.height
        let ox = rect.minX
        let oy = rect.minY
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: ox + x * sx, y: oy + y * sy)
        }

        // Left & right plump noteheads
        let headR: CGFloat = 3.05
        let leftHead = Path(ellipseIn: CGRect(
            x: ox + (3.05 - headR) * sx,
            y: oy + (15.15 - headR) * sy,
            width: headR * 2 * sx,
            height: headR * 2 * sy
        ))
        let rightHead = Path(ellipseIn: CGRect(
            x: ox + (12.15 - headR) * sx,
            y: oy + (13.15 - headR) * sy,
            width: headR * 2 * sx,
            height: headR * 2 * sy
        ))

        // Left & right stems
        let leftStem = Path(roundedRect: CGRect(
            x: ox + 4.20 * sx,
            y: oy + 3.45 * sy,
            width: 1.90 * sx,
            height: 11.85 * sy
        ), cornerRadius: 0.9 * sx)
        let rightStem = Path(roundedRect: CGRect(
            x: ox + 13.30 * sx,
            y: oy + 1.15 * sy,
            width: 1.90 * sx,
            height: 12.15 * sy
        ), cornerRadius: 0.9 * sx)

        // Slanted top beam drawn independently (no winding-rule hole where beam meets stems)
        var beam = Path()
        beam.move(to: p(5.15, 4.00))
        beam.addLine(to: p(14.25, 1.70))

        return Primitives(
            filledParts: [leftHead, rightHead, leftStem, rightStem],
            beam: beam,
            beamLineWidth: 3.15 * min(sx, sy)
        )
    }

    /// Renders a native template `NSImage` for `NSStatusBarButton.image` so AppKit
    /// applies menu bar vibrancy and dims the icon on inactive displays.
    static func makeTemplateImage() -> NSImage {
        // Leave slight padding around the 14×15.5 bounds so rounded beam caps are never clipped.
        let canvasSize = NSSize(width: iconSize.width + 2, height: iconSize.height + 2.5)
        let drawRect = CGRect(
            x: (canvasSize.width - iconSize.width) / 2,
            y: (canvasSize.height - iconSize.height) / 2,
            width: iconSize.width,
            height: iconSize.height
        )
        let image = NSImage(size: canvasSize, flipped: true) { _ in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            let parts = primitives(in: drawRect)
            cg.setFillColor(CGColor.black)
            for path in parts.filledParts {
                cg.addPath(path.cgPath)
                cg.fillPath()
            }
            cg.setStrokeColor(CGColor.black)
            cg.setLineWidth(parts.beamLineWidth)
            cg.setLineCap(.round)
            cg.setLineJoin(.round)
            cg.addPath(parts.beam.cgPath)
            cg.strokePath()
            return true
        }
        image.isTemplate = true
        return image
    }

    var body: some View {
        Canvas { ctx, size in
            let parts = Self.primitives(in: CGRect(origin: .zero, size: size))
            for path in parts.filledParts {
                ctx.fill(path, with: .foreground)
            }
            ctx.stroke(
                parts.beam,
                with: .foreground,
                style: StrokeStyle(lineWidth: parts.beamLineWidth, lineCap: .round, lineJoin: .round)
            )
        }
    }
}

// MARK: - Menu Bar Player View (Pure Clear Liquid Glass + Clean Hero Artwork)

struct MenuBarPlayerView: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings

    @State private var isHoveringCover = false
    @State private var volumeBeforeMute: Float = 0.8
    @State private var diffusedPalette: MenuBarDiffusedPalette = .fallback

    private let panelWidth: CGFloat = 280
    private let outerInset: CGFloat = 18
    private var coverSize: CGFloat { panelWidth - outerInset * 2 } // 244×244
    private let coverRadius: CGFloat = 16
    private let cardRadius: CGFloat = MenuBarPanelController.panelCornerRadius // 28

    var body: some View {
        ZStack {
            // Optional album-driven diffused mesh gradient inside the clear Liquid Glass
            if settings.menuBarDiffusedGradient {
                DiffusedGlassGradientBackdrop(
                    palette: diffusedPalette,
                    cornerRadius: cardRadius
                )
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            Group {
                if let track = player.currentTrack {
                    nowPlayingGlassCard(track: track)
                } else {
                    emptyGlassCard
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: settings.menuBarDiffusedGradient)
        .frame(width: panelWidth)
        .overlay(dualSpecularEdgeLights)
        .task(id: "\(player.currentTrack?.album.picUrl ?? "")-\(settings.menuBarDiffusedGradient)") {
            guard settings.menuBarDiffusedGradient else { return }
            await loadDiffusedPalette()
        }
    }

    private func loadDiffusedPalette() async {
        guard let url = player.currentTrack?.album.picUrl?.resizedImageURL(160) else {
            withAnimation(.easeInOut(duration: 0.55)) {
                diffusedPalette = .fallback
            }
            return
        }
        let cacheKey = url.absoluteString
        if let cached = MenuBarDiffusedPalette.cached(for: cacheKey) {
            withAnimation(.easeInOut(duration: 0.55)) {
                diffusedPalette = cached
            }
            return
        }
        if let image = await ImageCache.shared.image(for: url) {
            let extracted = await MenuBarDiffusedPalette.extractAsync(from: image, cacheKey: cacheKey)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.65)) {
                diffusedPalette = extracted
            }
        }
    }

    // MARK: - Dual-Layer Specular Edge Lights (Volumetric Crystal Rim)

    private var dualSpecularEdgeLights: some View {
        ZStack {
            // Outer primary specular edge (top-left & bottom-right catch light)
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.72), location: 0.0),
                            .init(color: .white.opacity(0.18), location: 0.30),
                            .init(color: Color(red: 0.78, green: 0.90, blue: 1.0).opacity(0.16), location: 0.52),
                            .init(color: Color(red: 1.0, green: 0.82, blue: 0.96).opacity(0.22), location: 0.76),
                            .init(color: .white.opacity(0.55), location: 1.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.95
                )

            // Secondary inset inner light (adds tangible optical glass thickness)
            RoundedRectangle(cornerRadius: cardRadius - 1.5, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.26), location: 0.0),
                            .init(color: .clear, location: 0.42),
                            .init(color: .clear, location: 0.64),
                            .init(color: .white.opacity(0.18), location: 1.0),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.8
                )
                .padding(1.5)
        }
        .allowsHitTesting(false)
    }

    // MARK: - Main Now Playing Card

    private func nowPlayingGlassCard(track: Track) -> some View {
        VStack(spacing: 11) {
            cleanHeroArtwork(track: track)

            trackIdentityRow(track: track)
                .padding(.top, 1)

            MenuBarPlumpScrubber()

            playbackControlsSection

            MenuBarPlumpVolumeBar(volumeBeforeMute: $volumeBeforeMute)

            bottomUtilityRow
                .padding(.top, 1)
        }
        .padding(.horizontal, outerInset)
        .padding(.top, outerInset)
        .padding(.bottom, 13)
    }

    // MARK: - 100% Clean, Unobstructed Framed Hero Artwork

    private func cleanHeroArtwork(track: Track) -> some View {
        let shape = RoundedRectangle(cornerRadius: coverRadius, style: .continuous)

        return Button {
            MenuBarPanelController.shared.hide()
            WindowManager.showMainWindow()
        } label: {
            CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(600)) {
                ZStack {
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.12),
                            Color.white.opacity(0.05),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: 40, weight: .ultraLight))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: coverSize, height: coverSize)
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            .white.opacity(0.38),
                            .white.opacity(0.12),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.6
                )
            )
            .shadow(color: .black.opacity(0.24), radius: 14, y: 6)
            .scaleEffect(isHoveringCover ? 1.018 : 1.0)
            .animation(.spring(response: 0.38, dampingFraction: 0.84), value: isHoveringCover)
        }
        .buttonStyle(.plain)
        .onHover { isHoveringCover = $0 }
        .help("打开主界面")
    }

    // MARK: - Track Identity (Floating Directly on Liquid Glass)

    private func trackIdentityRow(track: Track) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2.5) {
                Text(track.name)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.96))
                    .shadow(color: .black.opacity(0.26), radius: 4, y: 1)
                    .lineLimit(1)

                Text(track.artistNames)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.76))
                    .shadow(color: .black.opacity(0.22), radius: 3, y: 0.5)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            MenuBarGlassHeartButton(trackID: track.id)
        }
    }

    // MARK: - Plump Bare White Transport Controls (Zero Accent Color)

    private var playbackControlsSection: some View {
        HStack(spacing: 0) {
            if player.isFMMode {
                GlassBareGlyphButton(
                    systemName: "trash",
                    size: 14,
                    weight: .medium,
                    hitSize: 28,
                    opacity: 0.78
                ) {
                    player.fmTrash()
                }
                .help("不喜欢，换一首")
            } else {
                GlassBareGlyphButton(
                    systemName: "shuffle",
                    size: 14,
                    weight: player.shuffleEnabled ? .semibold : .medium,
                    hitSize: 28,
                    opacity: player.shuffleEnabled ? 0.98 : 0.52,
                    showActiveDot: player.shuffleEnabled
                ) {
                    player.toggleShuffle()
                }
                .help("随机播放")
            }

            Spacer(minLength: 0)

            HStack(spacing: 24) {
                GlassBareGlyphButton(
                    systemName: "backward.end.fill",
                    size: 16,
                    weight: .semibold,
                    hitSize: 30,
                    opacity: (!player.hasCurrentTrack || player.isFMMode) ? 0.30 : 0.94
                ) {
                    player.previous()
                }
                .disabled(!player.hasCurrentTrack || player.isFMMode)
                .help("上一首")

                GlassPlayPauseGlyphButton(
                    isPlaying: player.isPlaying,
                    isBuffering: player.isBuffering,
                    enabled: player.hasCurrentTrack
                ) {
                    player.togglePlayPause()
                }
                .disabled(!player.hasCurrentTrack)
                .help(player.isPlaying ? "暂停" : "播放")

                GlassBareGlyphButton(
                    systemName: "forward.end.fill",
                    size: 16,
                    weight: .semibold,
                    hitSize: 30,
                    opacity: player.hasCurrentTrack ? 0.94 : 0.30
                ) {
                    player.next()
                }
                .disabled(!player.hasCurrentTrack)
                .help("下一首")
            }

            Spacer(minLength: 0)

            if player.isFMMode {
                Image(systemName: "wind")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.94))
                    .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                    .frame(width: 28, height: 28)
                    .help("私人漫游中")
            } else {
                let repeatActive = player.repeatMode != .off
                GlassBareGlyphButton(
                    systemName: player.repeatMode == .one ? "repeat.1" : "repeat",
                    size: 14,
                    weight: repeatActive ? .semibold : .medium,
                    hitSize: 28,
                    opacity: repeatActive ? 0.98 : 0.52,
                    showActiveDot: repeatActive
                ) {
                    player.cycleRepeatMode()
                }
                .help("循环模式")
            }
        }
        .padding(.vertical, 1)
    }

    // MARK: - Minimal Bare Utility Footer (Zero Cover Clutter, Zero Text)

    private var bottomUtilityRow: some View {
        HStack {
            GlassBareGlyphButton(
                systemName: "macwindow",
                size: 12.5,
                weight: .medium,
                hitSize: 24,
                opacity: 0.80
            ) {
                MenuBarPanelController.shared.hide()
                WindowManager.showMainWindow()
            }
            .help("打开主界面")

            Spacer()

            GlassBareGlyphButton(
                systemName: settings.showDesktopLyrics ? "captions.bubble.fill" : "captions.bubble",
                size: 12.5,
                weight: .medium,
                hitSize: 24,
                opacity: settings.showDesktopLyrics ? 0.98 : 0.80,
                showActiveDot: settings.showDesktopLyrics
            ) {
                settings.showDesktopLyrics.toggle()
            }
            .help("桌面歌词")

            Spacer()

            GlassBareGlyphButton(
                systemName: "power",
                size: 12,
                weight: .semibold,
                hitSize: 24,
                opacity: 0.78
            ) {
                NSApp.terminate(nil)
            }
            .help("退出 VibeaseMusic")
        }
        .padding(.horizontal, 12)
    }

    // MARK: - Empty State Card

    private var emptyGlassCard: some View {
        VStack(spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.12))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.7))
                    .frame(width: 68, height: 68)
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.white.opacity(0.85))
                    .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
            }
            .padding(.top, 10)

            HStack(spacing: 26) {
                GlassBareGlyphButton(
                    systemName: "wind",
                    size: 16,
                    weight: .medium,
                    hitSize: 34,
                    opacity: 0.90
                ) {
                    player.startFM()
                }
                .help("私人漫游")

                GlassBareGlyphButton(
                    systemName: "macwindow",
                    size: 16,
                    weight: .medium,
                    hitSize: 34,
                    opacity: 0.90
                ) {
                    MenuBarPanelController.shared.hide()
                    WindowManager.showMainWindow()
                }
                .help("打开主界面")
            }

            bottomUtilityRow
                .padding(.top, 4)
        }
        .padding(.horizontal, outerInset)
        .padding(.vertical, 16)
    }
}

// MARK: - Luminous Pure-White Bare Glyph Buttons

private struct GlassBareGlyphButton: View {
    let systemName: String
    let size: CGFloat
    var weight: Font.Weight = .medium
    var hitSize: CGFloat = 28
    var opacity: Double = 0.90
    var showActiveDot: Bool = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isHovering ? 0.16 : 0))
                    .frame(width: hitSize, height: hitSize)

                Image(systemName: systemName)
                    .font(.system(size: size, weight: weight))
                    .foregroundStyle(.white.opacity(isHovering ? min(1.0, opacity + 0.14) : opacity))
                    .shadow(color: .black.opacity(0.26), radius: 3, y: 1)
                    .contentTransition(.symbolEffect(.replace))
                    .overlay(alignment: .bottom) {
                        if showActiveDot {
                            Circle()
                                .fill(.white.opacity(0.95))
                                .shadow(color: .black.opacity(0.24), radius: 2, y: 0.5)
                                .frame(width: 3, height: 3)
                                .offset(y: 6.5)
                        }
                    }
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}

private struct GlassPlayPauseGlyphButton: View {
    let isPlaying: Bool
    let isBuffering: Bool
    let enabled: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isHovering ? 0.18 : 0))
                    .frame(width: 38, height: 38)

                if isBuffering && isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.white.opacity(enabled ? 0.98 : 0.35))
                        .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                        .offset(x: isPlaying ? 0 : 1.5)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 38, height: 38)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}

private struct MenuBarGlassHeartButton: View {
    let trackID: Int

    @Environment(AccountStore.self) private var account
    @State private var isHovering = false

    var body: some View {
        let liked = account.isLiked(trackID)
        Button {
            Task { await account.toggleLike(trackID: trackID) }
        } label: {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(isHovering ? 0.16 : 0))
                    .frame(width: 28, height: 28)

                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(liked ? 0.98 : (isHovering ? 0.92 : 0.62)))
                    .shadow(color: .black.opacity(0.26), radius: 3, y: 1)
                    .symbolEffect(.bounce, value: liked)
            }
            .frame(width: 28, height: 28)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .help(liked ? String(localized: "取消喜欢") : String(localized: "喜欢"))
    }
}

private struct GlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.76), value: configuration.isPressed)
    }
}

// MARK: - Plump Reference-Grade Scrubber (5.5pt Track + 12.5pt Glowing White Dot)

private struct MenuBarPlumpScrubber: View {
    @Environment(PlayerService.self) private var player

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var currentValue: Double {
        isDragging ? dragProgress : player.progress
    }

    private var fraction: Double {
        guard player.duration > 0 else { return 0 }
        return min(max(currentValue / player.duration, 0), 1)
    }

    private var remainingText: String {
        let remaining = max(0, player.duration - currentValue)
        return "-\(Formatters.duration(remaining))"
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(Formatters.duration(currentValue))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 0.5)
                Spacer()
                Text(remainingText)
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.84))
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 0.5)
            }

            GeometryReader { geo in
                let width = geo.size.width
                let active = isHovering || isDragging
                let trackHeight: CGFloat = active ? 7.0 : 5.5
                let knobSize: CGFloat = active ? 14.0 : 12.5
                let fillWidth = max(0, width * CGFloat(fraction))

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.26))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                        )
                        .frame(height: trackHeight)

                    Capsule()
                        .fill(Color.white.opacity(0.96))
                        .shadow(color: .white.opacity(0.25), radius: 3, y: 0)
                        .frame(width: fillWidth, height: trackHeight)

                    if player.hasCurrentTrack {
                        Circle()
                            .fill(Color.white)
                            .shadow(color: .white.opacity(0.40), radius: active ? 5 : 3, y: 0)
                            .shadow(color: .black.opacity(0.24), radius: 3, y: 1)
                            .frame(width: knobSize, height: knobSize)
                            .offset(
                                x: min(
                                    max(0, fillWidth - knobSize / 2),
                                    max(0, width - knobSize)
                                )
                            )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: active)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard player.duration > 0, width > 0 else { return }
                            isDragging = true
                            player.isScrubbing = true
                            let pct = min(max(value.location.x / width, 0), 1)
                            dragProgress = Double(pct) * player.duration
                        }
                        .onEnded { _ in
                            defer {
                                isDragging = false
                                player.isScrubbing = false
                            }
                            guard isDragging else { return }
                            player.seek(to: dragProgress)
                        }
                )
            }
            .frame(height: 15)
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                player.isScrubbing = false
            }
        }
    }
}

// MARK: - Plump White Volume Bar (4.5pt Track + 10pt White Dot)

private struct MenuBarPlumpVolumeBar: View {
    @Environment(PlayerService.self) private var player
    @Binding var volumeBeforeMute: Float

    @State private var isHovering = false
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 9) {
            Button {
                if player.volume > 0.001 {
                    volumeBeforeMute = player.volume
                    player.volume = 0
                } else {
                    player.volume = max(volumeBeforeMute, 0.25)
                }
            } label: {
                Image(systemName: player.volume <= 0.001 ? "speaker.slash.fill" : "speaker.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 0.5)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassPressStyle())
            .help("音量")

            GeometryReader { geo in
                let width = geo.size.width
                let active = isHovering || isDragging
                let trackHeight: CGFloat = active ? 6.0 : 4.5
                let knobSize: CGFloat = active ? 11.5 : 10.0
                let frac = min(max(CGFloat(player.volume), 0), 1)
                let fillWidth = width * frac

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.24))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5)
                        )
                        .frame(height: trackHeight)

                    Capsule()
                        .fill(Color.white.opacity(0.92))
                        .frame(width: fillWidth, height: trackHeight)

                    Circle()
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.24), radius: 2.5, y: 1)
                        .frame(width: knobSize, height: knobSize)
                        .offset(
                            x: min(
                                max(0, fillWidth - knobSize / 2),
                                max(0, width - knobSize)
                            )
                        )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onHover { isHovering = $0 }
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: active)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard width > 0 else { return }
                            isDragging = true
                            let pct = min(max(value.location.x / width, 0), 1)
                            player.volume = Float(pct)
                        }
                        .onEnded { _ in
                            isDragging = false
                        }
                )
            }
            .frame(height: 14)

            Button {
                player.volume = min(1.0, player.volume + 0.15)
            } label: {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.76))
                    .shadow(color: .black.opacity(0.22), radius: 2, y: 0.5)
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(GlassPressStyle())
            .help("音量")
        }
    }
}


// MARK: - Album-Driven Diffused Mesh Gradient (弥散渐变)

private struct DiffusedGlassGradientBackdrop: View {
    let palette: MenuBarDiffusedPalette
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        ZStack {
            // Smooth GPU-interpolated 3×3 Coons-patch diffused gradient
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0.0, 0.0], [0.52, 0.0], [1.0, 0.0],
                    [0.0, 0.48], [0.44, 0.54], [1.0, 0.46],
                    [0.0, 1.0], [0.56, 1.0], [1.0, 1.0],
                ],
                colors: [
                    palette.topLeft, palette.topMid, palette.topRight,
                    palette.midLeft, palette.center, palette.midRight,
                    palette.bottomLeft, palette.bottomMid, palette.bottomRight,
                ],
                smoothsColors: true
            )
            .opacity(colorScheme == .dark ? 0.56 : 0.48)

            // Soft upper-left diffused light orb
            RadialGradient(
                colors: [
                    palette.glowHighlight.opacity(colorScheme == .dark ? 0.30 : 0.34),
                    .clear,
                ],
                center: UnitPoint(x: 0.16, y: 0.14),
                startRadius: 8,
                endRadius: 210
            )
            .blendMode(.plusLighter)

            // Soft lower-right jewel diffusion pool behind controls
            RadialGradient(
                colors: [
                    palette.glowAccent.opacity(colorScheme == .dark ? 0.36 : 0.30),
                    .clear,
                ],
                center: UnitPoint(x: 0.84, y: 0.86),
                startRadius: 12,
                endRadius: 220
            )
        }
        .clipShape(shape)
    }
}

private struct MenuBarDiffusedPalette: Equatable, Sendable {
    var topLeft: Color
    var topMid: Color
    var topRight: Color
    var midLeft: Color
    var center: Color
    var midRight: Color
    var bottomLeft: Color
    var bottomMid: Color
    var bottomRight: Color
    var glowHighlight: Color
    var glowAccent: Color

    /// Default dreamy pearl-sapphire diffused aurora (also used for empty state & achromatic covers).
    static let fallback = MenuBarDiffusedPalette(
        topLeft: Color(hue: 0.56, saturation: 0.46, brightness: 0.72),
        topMid: Color(hue: 0.62, saturation: 0.38, brightness: 0.62),
        topRight: Color(hue: 0.72, saturation: 0.42, brightness: 0.64),
        midLeft: Color(hue: 0.58, saturation: 0.54, brightness: 0.56),
        center: Color(hue: 0.64, saturation: 0.52, brightness: 0.48),
        midRight: Color(hue: 0.74, saturation: 0.48, brightness: 0.50),
        bottomLeft: Color(hue: 0.61, saturation: 0.62, brightness: 0.44),
        bottomMid: Color(hue: 0.66, saturation: 0.56, brightness: 0.38),
        bottomRight: Color(hue: 0.76, saturation: 0.52, brightness: 0.42),
        glowHighlight: Color(hue: 0.54, saturation: 0.35, brightness: 0.90),
        glowAccent: Color(hue: 0.68, saturation: 0.58, brightness: 0.64)
    )

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: MenuBarDiffusedPalette] = [:]

    static func cached(for key: String) -> MenuBarDiffusedPalette? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private static func store(_ palette: MenuBarDiffusedPalette, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if cache.count > 120 { cache.removeAll() }
        cache[key] = palette
    }

    @MainActor
    static func extractAsync(from image: NSImage, cacheKey: String) async -> MenuBarDiffusedPalette {
        if let hit = cached(for: cacheKey) { return hit }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .fallback
        }
        let result = await Task.detached(priority: .utility) {
            compute(from: cg)
        }.value
        store(result, for: cacheKey)
        return result
    }

    private struct HSB {
        var h: Double
        var s: Double
        var b: Double
    }

    private static func compute(from cgImage: CGImage) -> MenuBarDiffusedPalette {
        let size = 16
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &buffer,
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return .fallback
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        func sampleRegion(xRange: Range<Int>, yRange: Range<Int>) -> HSB {
            var sinSum = 0.0, cosSum = 0.0, satSum = 0.0, brightSum = 0.0, weightSum = 0.0
            for y in yRange {
                for x in xRange {
                    let i = (y * size + x) * 4
                    let a = Double(buffer[i + 3]) / 255.0
                    let invA = a > 0.001 ? 1.0 / a : 0
                    let r = min(max(Double(buffer[i]) / 255.0 * invA, 0), 1)
                    let g = min(max(Double(buffer[i + 1]) / 255.0 * invA, 0), 1)
                    let b = min(max(Double(buffer[i + 2]) / 255.0 * invA, 0), 1)

                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let delta = maxC - minC

                    var hue = 0.0
                    if delta > 0.0001 {
                        if maxC == r {
                            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                        } else if maxC == g {
                            hue = (b - r) / delta + 2
                        } else {
                            hue = (r - g) / delta + 4
                        }
                        hue /= 6
                        if hue < 0 { hue += 1 }
                    }
                    let sat = maxC > 0.0001 ? delta / maxC : 0
                    let bright = maxC
                    // Favor rich mid-bright chromatic tones over flat black/white borders
                    let weight = max(sat * sat * (1.0 - abs(bright - 0.52)), 0.008)
                    let angle = hue * 2.0 * .pi
                    sinSum += sin(angle) * weight
                    cosSum += cos(angle) * weight
                    satSum += sat * weight
                    brightSum += bright * weight
                    weightSum += weight
                }
            }
            guard weightSum > 0 else { return HSB(h: 0.60, s: 0.40, b: 0.55) }
            var h = atan2(sinSum, cosSum) / (2.0 * .pi)
            if h < 0 { h += 1 }
            return HSB(h: h, s: satSum / weightSum, b: brightSum / weightSum)
        }

        let half = size / 2
        let qTL = sampleRegion(xRange: 0..<half, yRange: 0..<half)
        let qTR = sampleRegion(xRange: half..<size, yRange: 0..<half)
        let qBL = sampleRegion(xRange: 0..<half, yRange: half..<size)
        let qBR = sampleRegion(xRange: half..<size, yRange: half..<size)
        let whole = sampleRegion(xRange: 0..<size, yRange: 0..<size)

        // If the cover is essentially monochrome/B&W, fall back to the luminous pearl-sapphire aurora.
        if whole.s < 0.11 {
            return .fallback
        }

        func tuned(_ q: HSB, hueShift: Double = 0, minB: Double, maxB: Double, satBoost: Double = 1.38) -> Color {
            let baseH = q.s > 0.12 ? q.h : whole.h
            var h = (baseH + hueShift).truncatingRemainder(dividingBy: 1.0)
            if h < 0 { h += 1 }
            let s = min(max(max(q.s, whole.s * 0.72) * satBoost, 0.34), 0.76)
            let b = min(max(q.b * 0.92 + 0.16, minB), maxB)
            return Color(hue: h, saturation: s, brightness: b)
        }

        // Introduce subtle analogous hue drift across the 3×3 mesh so even single-color covers
        // diffuse into a rich multi-tone ambient gradient instead of a flat tint.
        let topLeft = tuned(qTL, hueShift: -0.04, minB: 0.56, maxB: 0.76)
        let topMid = tuned(whole, hueShift: 0.0, minB: 0.52, maxB: 0.70)
        let topRight = tuned(qTR, hueShift: 0.05, minB: 0.54, maxB: 0.74)

        let midLeft = tuned(qTL, hueShift: -0.02, minB: 0.44, maxB: 0.62)
        let center = tuned(whole, hueShift: 0.03, minB: 0.40, maxB: 0.58)
        let midRight = tuned(qTR, hueShift: 0.07, minB: 0.42, maxB: 0.60)

        let bottomLeft = tuned(qBL, hueShift: -0.05, minB: 0.34, maxB: 0.50, satBoost: 1.48)
        let bottomMid = tuned(whole, hueShift: 0.02, minB: 0.30, maxB: 0.46, satBoost: 1.45)
        let bottomRight = tuned(qBR, hueShift: 0.08, minB: 0.34, maxB: 0.52, satBoost: 1.50)

        let glowHighlight = tuned(qTL, hueShift: -0.03, minB: 0.76, maxB: 0.90, satBoost: 1.15)
        let glowAccent = tuned(qBR, hueShift: 0.09, minB: 0.52, maxB: 0.72, satBoost: 1.55)

        return MenuBarDiffusedPalette(
            topLeft: topLeft,
            topMid: topMid,
            topRight: topRight,
            midLeft: midLeft,
            center: center,
            midRight: midRight,
            bottomLeft: bottomLeft,
            bottomMid: bottomMid,
            bottomRight: bottomRight,
            glowHighlight: glowHighlight,
            glowAccent: glowAccent
        )
    }
}
