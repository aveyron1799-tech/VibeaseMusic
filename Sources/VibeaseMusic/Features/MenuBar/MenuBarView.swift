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

                    PlaybackBars.waveform(color: waveformColor, height: 12.5)
                }
                .frame(width: 52, height: 21)
                .background {
                    Capsule()
                        .fill(Color.black.opacity(0.90))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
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
        if let cached = ArtworkDiffusedPalette.cached(for: key) {
            waveformColor = cached.glowHighlight
            return
        }
        if let image = await ImageCache.shared.image(for: url) {
            let palette = await ArtworkDiffusedPalette.extractAsync(from: image, cacheKey: key)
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
    var isPanelVisible: Bool = true

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings

    @State private var isHoveringCover = false
    @State private var volumeBeforeMute: Float = 0.8
    @State private var diffusedPalette: ArtworkDiffusedPalette = .fallback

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
        .overlay(DualSpecularRim(cornerRadius: cardRadius, tone: .crystal))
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

    // MARK: - Main Now Playing Card

    private func nowPlayingGlassCard(track: Track) -> some View {
        VStack(spacing: 11) {
            cleanHeroArtwork(track: track)

            trackIdentityRow(track: track)
                .padding(.top, 1)

            MenuBarPlumpScrubber(isActive: isPanelVisible)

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
                ClassicMarqueeText(
                    text: track.name,
                    font: .system(size: 16.5, weight: .semibold),
                    isActive: isPanelVisible
                )
                .foregroundStyle(.white.opacity(0.96))
                .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                .frame(height: 21)
                .help(track.name)

                Text(track.artistNames)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(.white.opacity(0.80))
                    .shadow(color: .black.opacity(0.24), radius: 3, y: 0.5)
                    .lineLimit(1)
                    .help(track.artistNames)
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

// MARK: - Plump Reference-Grade Scrubber (5.5pt Track + 12.5pt Glowing White Dot)

private struct MenuBarPlumpScrubber: View {
    var isActive: Bool = true

    @Environment(PlayerService.self) private var player

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0
    @State private var frozenProgress: Double = 0
    @State private var progressToken: UUID?

    private var currentValue: Double {
        if isDragging { return dragProgress }
        return isActive ? player.progress : frozenProgress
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
        .onAppear { syncObservation() }
        .onChange(of: isActive) { syncObservation() }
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
        if isActive {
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
            .help(player.volume <= 0.001 ? "取消静音" : "静音")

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
            .help("增大音量")
        }
    }
}
