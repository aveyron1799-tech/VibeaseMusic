// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

/// Immersive full-window now-playing page: artwork-tinted gradient backdrop,
/// large artwork on the left, big synced lyrics on the right.
struct ClassicNowPlayingView: View {
    var isFullScreen: Bool = false
    let onNavigate: (Destination) -> Void

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings

    @State private var artworkImage: NSImage?
    @State private var colors: ArtworkColors = .fallback
    @State private var activeIndex: Int?
    @State private var isUserScrolling = false
    @State private var resumeTask: Task<Void, Never>?
    @State private var showVolumePopover = false

    var body: some View {
        ZStack {
            backdrop

            HStack(spacing: 0) {
                leftColumn
                    .frame(maxWidth: .infinity)
                if hasLyricsColumn {
                    lyricsColumn
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 48)
            .padding(.vertical, 40)
        }
        .overlay(alignment: .topLeading) {
            Button {
                close()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .background(.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.classicPressable)
            .help("收起")
            .padding(.top, isFullScreen ? 20 : 40)
            .padding(.leading, 24)
        }
        .ignoresSafeArea()
        // Keep clicks from falling through to the views underneath (the
        // classic sidebar carries the same account chip at its bottom).
        .contentShape(Rectangle())
        .preferredColorScheme(.dark)
        .task(id: player.currentTrack?.id) {
            await loadArtwork()
        }
        .onExitCommand {
            close()
        }
    }

    private var hasLyricsColumn: Bool {
        player.hasCurrentTrack
    }

    private func close() {
        player.showNowPlaying = false
    }

    // MARK: - Backdrop

    private var backdrop: some View {
        ZStack {
            LinearGradient(
                colors: [colors.primary, colors.secondary],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [.white.opacity(0.12), .clear],
                center: .topLeading, startRadius: 0, endRadius: 700
            )
            LinearGradient(
                colors: [.clear, .black.opacity(0.35)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: colors)
    }

    private func loadArtwork() async {
        guard let urlString = player.currentTrack?.album.picUrl,
              let url = urlString.resizedImageURL(768) else {
            artworkImage = nil
            colors = .fallback
            return
        }
        let image = await ImageCache.shared.image(for: url)
        guard !Task.isCancelled else { return }
        artworkImage = image
        if let image {
            let extracted = await ArtworkPalette.extractAsync(from: image, cacheKey: urlString)
            guard !Task.isCancelled else { return }
            colors = extracted
        } else {
            colors = .fallback
        }
    }

    // MARK: - Left column

    private var leftColumn: some View {
        VStack(spacing: 26) {
            Spacer()

            Group {
                if let artworkImage {
                    Image(nsImage: artworkImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Rectangle()
                        .fill(.white.opacity(0.06))
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: 48, weight: .light))
                                .foregroundStyle(.white.opacity(0.3))
                        )
                }
            }
            .frame(width: 340, height: 340)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.45), radius: 36, y: 18)
            .scaleEffect(player.isPlaying ? 1 : 0.95)
            .animation(ClassicAnimation.bouncy, value: player.isPlaying)

            if let track = player.currentTrack {
                VStack(spacing: 5) {
                    HStack(spacing: 8) {
                        if track.album.id > 0 {
                            navigationButton(track.name, destination: .album(track.album.id),
                                             font: .system(size: 21, weight: .bold), color: .white)
                                .help("打开专辑：\(track.album.name)")
                        } else {
                            Text(track.name)
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        if track.fee == 1 { ClassicVIPBadge() }
                    }
                    HStack(spacing: 3) {
                        ForEach(Array(track.artists.enumerated()), id: \.offset) { index, artist in
                            if index > 0 {
                                Text("/").foregroundStyle(.white.opacity(0.5))
                            }
                            if artist.id > 0 {
                                navigationButton(artist.name, destination: .artist(artist.id),
                                                 font: .system(size: 13.5), color: .white.opacity(0.7))
                                    .help("打开歌手：\(artist.name)")
                            } else {
                                Text(artist.name)
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                        if track.album.id > 0 {
                            Text("—").foregroundStyle(.white.opacity(0.5))
                            navigationButton(track.album.name, destination: .album(track.album.id),
                                             font: .system(size: 13.5), color: .white.opacity(0.7))
                                .help("打开专辑：\(track.album.name)")
                        }
                    }
                    .font(.system(size: 13.5))
                    .lineLimit(1)
                }
                .frame(maxWidth: 400)
            }

            VStack(spacing: 14) {
                ClassicNowPlayingScrubber()
                    .frame(maxWidth: 380)
                controls
            }

            Spacer()
        }
        .padding(.trailing, hasLyricsColumn ? 30 : 0)
    }

    private func navigationButton(_ title: String, destination: Destination,
                                  font: Font, color: Color) -> some View {
        Button {
            onNavigate(destination)
        } label: {
            Text(title)
                .font(font)
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            // Primary transport: Play/Pause centered with dedicated Shuffle & Repeat controls
            HStack(spacing: 22) {
                if player.isFMMode {
                    circleButton(icon: "trash", size: 14) {
                        player.fmTrash()
                    }
                    .help("不喜欢，换一首")
                } else {
                    circleButton(
                        icon: "shuffle",
                        size: 14,
                        tint: player.shuffleEnabled ? ClassicTheme.accent : nil
                    ) {
                        player.toggleShuffle()
                    }
                    .help("随机播放")
                }

                circleButton(icon: "backward.fill", size: 16, disabled: player.isFMMode) {
                    player.previous()
                }
                .help("上一首")

                Button {
                    player.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(.white)
                            .frame(width: 58, height: 58)
                            .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(.black.opacity(0.85))
                            .offset(x: player.isPlaying ? 0 : 2)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .buttonStyle(.classicPressable)
                .help(player.isPlaying ? "暂停" : "播放")

                circleButton(icon: "forward.fill", size: 16) {
                    player.next()
                }
                .help("下一首")

                if player.isFMMode {
                    Image(systemName: "wave.3.right.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(ClassicTheme.accent.opacity(0.9))
                        .frame(width: 40, height: 40)
                        .help("私人漫游中")
                } else {
                    circleButton(
                        icon: player.repeatMode == .one ? "repeat.1" : "repeat",
                        size: 14,
                        tint: player.repeatMode != .off ? ClassicTheme.accent : nil
                    ) {
                        player.cycleRepeatMode()
                    }
                    .help("循环模式")
                }
            }

            // Secondary utilities: Like, Add to Playlist, Volume, Desktop Lyrics
            HStack(spacing: 16) {
                if let track = player.currentTrack {
                    let liked = account.isLiked(track.id)
                    circleButton(
                        icon: liked ? "heart.fill" : "heart",
                        size: 14,
                        diameter: 36,
                        tint: liked ? ClassicTheme.accent : nil
                    ) {
                        Task { await account.toggleLike(trackID: track.id) }
                    }
                    .help(liked ? String(localized: "取消喜欢") : String(localized: "喜欢"))

                    ClassicAddToPlaylistButton(track: track, size: 14, isCircular: true, diameter: 36)
                }

                circleButton(icon: volumeIcon, size: 14, diameter: 36) {
                    showVolumePopover.toggle()
                }
                .popover(isPresented: $showVolumePopover, arrowEdge: .top) {
                    ClassicVolumeSlider()
                        .padding(.vertical, 12)
                        .padding(.horizontal, 10)
                }
                .help("音量")

                circleButton(
                    icon: "inset.filled.bottomthird.square",
                    size: 14,
                    diameter: 36,
                    tint: settings.showDesktopLyrics ? ClassicTheme.accent : nil
                ) {
                    settings.showDesktopLyrics.toggle()
                }
                .help("桌面歌词")
            }
        }
    }

    private var volumeIcon: String {
        switch player.volume {
        case 0: return "speaker.slash"
        case ..<0.4: return "speaker.wave.1"
        case ..<0.75: return "speaker.wave.2"
        default: return "speaker.wave.3"
        }
    }

    private func circleButton(icon: String, size: CGFloat, diameter: CGFloat = 40,
                              tint: Color? = nil, disabled: Bool = false,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(tint ?? .white.opacity(0.82))
                .frame(width: diameter, height: diameter)
                .background(.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.classicPressable)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
    }

    // MARK: - Lyrics column

    @ViewBuilder
    private var lyricsColumn: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        Color.clear.frame(height: 200)
                        ForEach(lyrics.lines) { line in
                            bigLyricLine(line, isActive: line.id == activeIndex)
                                .id(line.id)
                        }
                        Color.clear.frame(height: 240)
                    }
                    .padding(.horizontal, 24)
                }
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.12),
                            .init(color: .black, location: 0.85),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .onAppear {
                    activeIndex = player.activeLyricIndex
                    if let activeIndex { proxy.scrollTo(activeIndex, anchor: .center) }
                }
                .onChange(of: player.activeLyricIndex) {
                    let index = player.activeLyricIndex
                    guard index != activeIndex else { return }
                    activeIndex = index
                    guard !isUserScrolling, let index else { return }
                    withAnimation(.spring(response: 0.8, dampingFraction: 0.85)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onChange(of: player.currentTrack?.id) {
                    activeIndex = nil
                }
                .onScrollPhaseChange { _, phase in
                    // Wheel and trackpad scrolling don't produce drag gestures on macOS.
                    if phase == .interacting || phase == .decelerating {
                        isUserScrolling = true
                        resumeTask?.cancel()
                    } else if phase == .idle, isUserScrolling {
                        resumeTask?.cancel()
                        resumeTask = Task {
                            try? await Task.sleep(for: .seconds(3))
                            guard !Task.isCancelled else { return }
                            isUserScrolling = false
                        }
                    }
                }
            }
        } else if player.lyrics?.isInstrumental == true {
            VStack(spacing: 10) {
                Image(systemName: "music.quarternote.3")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.white.opacity(0.4))
                Text("纯音乐，请欣赏")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if player.lyrics == nil {
            ProgressView()
                .controlSize(.small)
                .tint(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "quote.bubble")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.white.opacity(0.45))
                Text("暂无歌词")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func bigLyricLine(_ line: LyricLine, isActive: Bool) -> some View {
        Button {
            player.seek(to: line.time)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: isActive ? 26 : 20, weight: isActive ? .bold : .semibold))
                    .foregroundStyle(.white.opacity(isActive ? 1 : 0.45))
                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: isActive ? 16 : 14, weight: .medium))
                        .foregroundStyle(.white.opacity(isActive ? 0.7 : 0.35))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isActive)
    }
}

// MARK: - Scrubber (white-on-dark variant)

struct ClassicNowPlayingScrubber: View {
    @Environment(PlayerService.self) private var player

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var dragProgress: Double = 0

    private var fraction: Double {
        guard player.duration > 0 else { return 0 }
        let value = isDragging ? dragProgress : player.progress
        return min(max(value / player.duration, 0), 1)
    }

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.25))
                        .frame(height: 4)
                    Capsule()
                        .fill(.white)
                        .frame(width: max(4, width * fraction), height: 4)
                    Circle()
                        .fill(.white)
                        .frame(width: thumbDiameter, height: thumbDiameter)
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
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

            HStack {
                Text(Formatters.duration(isDragging ? dragProgress : player.progress))
                Spacer()
                Text(Formatters.duration(player.duration))
            }
            .font(.system(size: 10.5).monospacedDigit())
            .foregroundStyle(.white.opacity(0.55))
        }
        .onDisappear {
            if isDragging {
                isDragging = false
                player.isScrubbing = false
            }
        }
    }

    private var thumbDiameter: CGFloat {
        isDragging ? 13 : (isHovering ? 11 : 9)
    }
}
