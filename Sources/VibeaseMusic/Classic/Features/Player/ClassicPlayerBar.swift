// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

struct ClassicPlayerBar: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.classicSidebarLeadingInset) private var sidebarLeadingInset
    @Environment(\.classicSidebarResizing) private var isResizing
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let radius = ClassicTheme.Layout.playerBarHeight / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        GeometryReader { proxy in
            let compact = proxy.size.width < 840
            // Keep at least ~240pt for the center scrubber even on 1020pt window + 280pt sidebar.
            let maxSide = max(172, (proxy.size.width - 28 - 24 - 244) / 2)
            let sideWidth = min(compact ? 216 : 280, maxSide)
            HStack(spacing: 12) {
                songInfoSection
                    .frame(width: sideWidth, alignment: .leading)
                centerSection
                    .frame(maxWidth: .infinity)
                optionsSection(compact: compact)
                    .frame(width: sideWidth, alignment: .trailing)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: ClassicTheme.Layout.playerBarHeight)
        .background {
            ClearLiquidGlassBacking(
                cornerRadius: radius,
                tint: isDark ? Color(white: 0.08).opacity(0.54) : Color.white.opacity(0.60)
            )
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
        .padding(.leading, sidebarLeadingInset > 0 ? sidebarLeadingInset + 14 : 16)
        .padding(.trailing, 16)
        .padding(.bottom, 10)
        .background(alignment: .bottom) { bottomFade }
        .animation(isResizing ? nil : .spring(response: 0.26, dampingFraction: 0.90), value: sidebarLeadingInset)
    }

    // MARK: - Left: artwork + titles + like

    private var songInfoSection: some View {
        HStack(spacing: 10) {
            artworkButton
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    ClassicMarqueeText(text: player.currentTrack?.name ?? String(localized: "未在播放"))
                        .frame(height: 17)
                        .help(player.currentTrack?.name ?? String(localized: "未在播放"))
                    if player.currentTrack?.fee == 1 {
                        ClassicVIPBadge()
                    }
                }
                Text(player.currentTrack?.artistNames ?? "VibeaseMusic")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(player.currentTrack?.artistNames ?? "VibeaseMusic")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let track = player.currentTrack {
                HStack(spacing: 2) {
                    ClassicLikeButton(trackID: track.id)
                    ClassicAddToPlaylistButton(track: track)
                }
            }
        }
    }

    private var artworkButton: some View {
        Button {
            guard player.hasCurrentTrack else { return }
            withAnimation(ClassicAnimation.smooth) {
                player.showNowPlaying = true
            }
        } label: {
            CachedAsyncImage(url: player.currentTrack?.album.picUrl?.resizedImageURL(128))
                .frame(width: 38, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: ClassicTheme.Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: ClassicTheme.Radius.small, style: .continuous)
                        .strokeBorder(.primary.opacity(0.1), lineWidth: 0.5)
                )
                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        }
        .buttonStyle(.classicPressable)
        .disabled(!player.hasCurrentTrack)
        .help("打开播放页")
    }

    // MARK: - Center: transport + scrubber

    private var centerSection: some View {
        VStack(spacing: 3) {
            HStack(spacing: 10) {
                if player.isFMMode {
                    ClassicPlayerIconButton(icon: "trash", size: 12) {
                        player.fmTrash()
                    }
                    .help("不喜欢，换一首")
                } else {
                    ClassicPlayerIconButton(
                        icon: "shuffle", size: 12,
                        isActive: player.shuffleEnabled
                    ) {
                        player.toggleShuffle()
                    }
                    .help("随机播放")
                }

                ClassicPlayerIconButton(icon: "backward.fill", size: 14, disabled: !player.hasCurrentTrack || player.isFMMode) {
                    player.previous()
                }

                playPauseButton

                ClassicPlayerIconButton(icon: "forward.fill", size: 14, disabled: !player.hasCurrentTrack) {
                    player.next()
                }

                if player.isFMMode {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(ClassicTheme.accent)
                        .frame(width: 26, height: 26)
                        .help("私人漫游中")
                } else {
                    ClassicPlayerIconButton(
                        icon: player.repeatMode == .one ? "repeat.1" : "repeat", size: 12,
                        isActive: player.repeatMode != .off
                    ) {
                        player.cycleRepeatMode()
                    }
                    .help("循环模式")
                }
            }
            ClassicScrubberLane()
        }
        .padding(.vertical, 4)
        .opacity(player.hasCurrentTrack ? 1 : 0.5)
    }

    private var playPauseButton: some View {
        Button {
            player.togglePlayPause()
        } label: {
            ZStack {
                Circle()
                    .fill(ClassicTheme.accentGradient)
                    .frame(width: 30, height: 30)
                    .shadow(color: ClassicTheme.accent.opacity(0.35), radius: 5, y: 1)
                if player.isBuffering && player.isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                        .scaleEffect(0.7)
                } else {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: player.isPlaying ? 0 : 1)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
        }
        .buttonStyle(.classicPressable)
        .disabled(!player.hasCurrentTrack)
        .padding(.horizontal, 2)
    }

    // MARK: - Right: quality / panels / volume

    private func optionsSection(compact: Bool) -> some View {
        HStack(spacing: 7) {
            if !compact, let level = player.servedQuality,
               let quality = AudioQuality(rawValue: level) {
                ClassicQualityTag(text: quality.badge)
                    .padding(.trailing, 2)
            } else if !compact, player.unblockSource != nil {
                ClassicQualityTag(text: String(localized: "音源"))
                    .padding(.trailing, 2)
                    .help("来自 \(player.unblockSource ?? "")")
            }
            ClassicPlayerIconButton(
                icon: "quote.bubble", size: 13,
                isActive: player.activePanel == .lyrics
            ) {
                player.activePanel = player.activePanel == .lyrics ? nil : .lyrics
            }
            .help("歌词")
            ClassicPlayerIconButton(
                icon: "inset.filled.bottomthird.square", size: 13,
                isActive: SettingsManager.shared.showDesktopLyrics
            ) {
                SettingsManager.shared.showDesktopLyrics.toggle()
            }
            .help("桌面歌词")
            ClassicPlayerIconButton(
                icon: "list.bullet", size: 13,
                isActive: player.activePanel == .queue
            ) {
                player.activePanel = player.activePanel == .queue ? nil : .queue
            }
            .help("播放队列")
            ClassicVolumeControl()
        }
    }

    private var bottomFade: some View {
        LinearGradient(
            colors: [
                Color(nsColor: .windowBackgroundColor).opacity(0),
                Color(nsColor: .windowBackgroundColor).opacity(0.25),
            ],
            startPoint: .top, endPoint: .bottom
        )
        .frame(height: 50)
        .padding(.leading, sidebarLeadingInset)
        .allowsHitTesting(false)
    }
}

// MARK: - Icon button

struct ClassicPlayerIconButton: View {
    let icon: String
    var size: CGFloat = 14
    var isActive = false
    var disabled = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(isActive ? AnyShapeStyle(ClassicTheme.accent) : AnyShapeStyle(.primary))
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(backgroundColor)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.classicPressable)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { isHovering = $0 }
        .animation(ClassicAnimation.quick, value: isHovering)
    }

    private var backgroundColor: Color {
        let base: Color = colorScheme == .dark ? .white : .black
        if isHovering, !disabled { return base.opacity(0.08) }
        if isActive { return base.opacity(0.05) }
        return .clear
    }
}

// MARK: - Like button

struct ClassicLikeButton: View {
    let trackID: Int
    var size: CGFloat = 13

    @Environment(AccountStore.self) private var account

    var body: some View {
        let liked = account.isLiked(trackID)
        ClassicPlayerIconButton(
            icon: liked ? "heart.fill" : "heart", size: size,
            isActive: liked
        ) {
            Task { await account.toggleLike(trackID: trackID) }
        }
        .help(liked ? String(localized: "取消喜欢") : String(localized: "喜欢"))
    }
}

// MARK: - Scrubber

struct ClassicScrubberLane: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var fraction: Double {
        guard player.duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : player.progress
        return min(max(value / player.duration, 0), 1)
    }

    var body: some View {
        HStack(spacing: 8) {
            timeLabel(isDragging ? dragProgress : player.progress)
            track
            timeLabel(player.duration)
        }
        .frame(maxWidth: 460)
    }

    private func timeLabel(_ value: TimeInterval) -> some View {
        Text(Formatters.duration(value))
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 34)
    }

    private var track: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.18) : .black.opacity(0.15))
                    .frame(height: 3.5)
                Capsule()
                    .fill(ClassicTheme.accent)
                    .frame(width: max(3.5, width * fraction), height: 3.5)
                Circle()
                    .fill(.white)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .offset(x: min(max(0, width * fraction - thumbDiameter / 2), max(0, width - thumbDiameter)))
                    .opacity(isHovering || isDragging ? 1 : 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard player.duration > 0, width > 0 else { return }
                        isDragging = true
                        player.isScrubbing = true
                        dragProgress = min(max(value.location.x / width, 0), 1) * player.duration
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
        .frame(height: 14)
        .onHover { hovering in
            withAnimation(ClassicAnimation.quick) { isHovering = hovering }
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                player.isScrubbing = false
            }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.72), value: isDragging)
    }

    private var thumbDiameter: CGFloat {
        isDragging ? 12 : (isHovering ? 10 : 8)
    }
}

// MARK: - Volume

struct ClassicVolumeControl: View {
    @Environment(PlayerService.self) private var player
    @State private var showPopover = false

    var body: some View {
        ClassicPlayerIconButton(icon: volumeIcon, size: 13) {
            showPopover.toggle()
        }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            ClassicVolumeSlider()
                .padding(.vertical, 12)
                .padding(.horizontal, 10)
        }
        .help("音量")
    }

    private var volumeIcon: String {
        switch player.volume {
        case 0: return "speaker.slash"
        case ..<0.4: return "speaker.wave.1"
        case ..<0.75: return "speaker.wave.2"
        default: return "speaker.wave.3"
        }
    }
}

struct ClassicVolumeSlider: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geo in
            let height = geo.size.height
            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.18) : .black.opacity(0.15))
                    .frame(width: 4)
                Capsule()
                    .fill(ClassicTheme.accent)
                    .frame(width: 4, height: max(4, height * CGFloat(player.volume)))
                Circle()
                    .fill(.white)
                    .frame(width: 10, height: 10)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .offset(y: -min(max(0, height * CGFloat(player.volume) - 5), max(0, height - 10)))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard height > 0 else { return }
                        player.volume = Float(min(max(1 - value.location.y / height, 0), 1))
                    }
            )
        }
        .frame(width: 22, height: 110)
    }
}
