// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

// MARK: - Lyrics panel

struct ClassicLyricsPanel: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    private static let lyricsStyle = LyricsStyle(
        fontSize: 16,
        translationSize: 12.5,
        lineSpacing: 16,
        textColor: .labelColor,
        upcomingOpacity: 0.64,
        distantOpacity: 0.50,
        anchor: 0.40,
        horizontalInset: 20,
        edgeFade: 0.07
    )

    var body: some View {
        let isDark = colorScheme == .dark
        let radius = ClassicTheme.Radius.panel
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        VStack(spacing: 0) {
            header
            Divider().opacity(0.3)
            content
        }
        .frame(width: 320)
        .frame(maxHeight: .infinity)
        .background {
            ZStack {
                ClassicPanelGlassSurface(cornerRadius: radius)
                OverlayPointerBarrier()
            }
            .contentShape(shape)
            .onTapGesture {}
        }
        .clipShape(shape)
        .contentShape(shape)
        .environment(\.isInsideOverlayPanel, true)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .background {
            GlassPanelShadow(
                cornerRadius: radius,
                isVisible: true,
                isDark: isDark,
                radius: 18,
                yOffset: 6
            )
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("歌词")
                    .font(.headline)
                if let contributor = player.lyrics?.contributor {
                    Text("贡献者：\(contributor)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            LiquidGlassBareGlyphButton(
                systemName: "xmark",
                size: 11,
                weight: .semibold,
                hitSize: 24
            ) {
                player.activePanel = nil
            }
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var content: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            SyncedLyricsView(style: Self.lyricsStyle)
        } else if player.lyrics?.isInstrumental == true {
            ClassicEmptyStateView(icon: "music.quarternote.3", title: "纯音乐", subtitle: "请欣赏")
        } else if player.lyrics == nil, player.hasCurrentTrack {
            VStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("歌词加载中…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if player.hasCurrentTrack {
            ClassicEmptyStateView(icon: "quote.bubble", title: "暂无歌词",
                           subtitle: "这首歌曲没有可用歌词")
        } else {
            ClassicEmptyStateView(icon: "quote.bubble", title: "暂无歌词")
        }
    }
}

// MARK: - Queue panel

struct ClassicQueuePanel: View {
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let radius = ClassicTheme.Radius.panel
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let upcoming = player.upcomingTracks
        let fmHistory = player.isFMMode ? player.fmPlayedTracks : []
        let totalCount = upcoming.count + (player.hasCurrentTrack ? 1 : 0) + fmHistory.count
        VStack(spacing: 0) {
            header(count: totalCount)
            Divider().opacity(0.3)
            if let current = player.currentTrack {
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        sectionLabel("正在播放")
                        ClassicQueueRow(track: current, isCurrent: true)

                        if !fmHistory.isEmpty {
                            sectionLabel("本次漫游已播放")
                                .padding(.top, 10)
                            ForEach(Array(fmHistory.enumerated()), id: \.offset) { _, track in
                                ClassicQueueRow(track: track, isCurrent: false, isHistory: true)
                            }
                        }

                        if !upcoming.isEmpty {
                            sectionLabel("即将播放")
                                .padding(.top, 10)
                            let entries = upcoming.prefix(100).enumerated().map {
                                (key: "\($0.offset)-\($0.element.id)", track: $0.element)
                            }
                            ForEach(entries, id: \.key) { item in
                                ClassicQueueRow(track: item.track, isCurrent: false)
                            }
                        }
                    }
                    .padding(10)
                }
            } else {
                ClassicEmptyStateView(icon: "list.bullet", title: "播放队列是空的",
                               subtitle: "播放一些音乐吧")
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity)
        .background {
            ZStack {
                ClassicPanelGlassSurface(cornerRadius: radius)
                OverlayPointerBarrier()
            }
            .contentShape(shape)
            .onTapGesture {}
        }
        .clipShape(shape)
        .contentShape(shape)
        .environment(\.isInsideOverlayPanel, true)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .background {
            GlassPanelShadow(
                cornerRadius: radius,
                isVisible: true,
                isDark: isDark,
                radius: 18,
                yOffset: 6
            )
        }
    }

    private func header(count: Int) -> some View {
        HStack {
            Text("播放队列")
                .font(.headline)
            Text("\(count) 首")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
            LiquidGlassBareGlyphButton(
                systemName: "xmark",
                size: 11,
                weight: .semibold,
                hitSize: 24
            ) {
                player.activePanel = nil
            }
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func sectionLabel(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }
}

private struct ClassicQueueRow: View {
    let track: Track
    let isCurrent: Bool
    var isHistory = false

    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Button {
            guard !isCurrent else { return }
            player.jumpTo(track)
        } label: {
            HStack(spacing: 10) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 36, height: 36)
                    .clipShape(coverShape)
                    .overlay(
                        coverShape.strokeBorder(
                            .white.opacity(isDark ? 0.22 : 0.72),
                            lineWidth: 0.55
                        )
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(
                            isCurrent
                                ? (isDark ? Color.white.opacity(0.98) : Color.black.opacity(0.92))
                                : .primary
                        )
                        .lineLimit(1)
                    Text(track.artistNames)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if isCurrent {
                    ClassicPlayingIndicator(animating: player.isPlaying)
                } else if isHovering && !isHistory {
                    LiquidGlassBareGlyphButton(
                        systemName: "xmark",
                        size: 9.5,
                        weight: .semibold,
                        hitSize: 22
                    ) {
                        player.removeFromUpcoming(track)
                    }
                    .help("从队列移除")
                } else {
                    Text(track.durationText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.quaternary)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(LiquidGlassRowBackdrop(cornerRadius: 10, isActive: isCurrent, isHovering: isHovering))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.985, pressedOpacity: 0.86))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovering = hovering }
        }
    }
}

// MARK: - Panel backdrop

/// Deterministic frosted glass surface shared by the lyrics and queue panels.
///
/// Native `Glass.clear` renders much more transparent on an active primary
/// display than on an inactive secondary display on macOS 26/27, so artwork
/// behind the panel bleeds through the lyrics and queue rows. This fixed
/// surface matches the calmer, high-legibility look of the secondary display
/// on every display and in both active and inactive states.
private struct ClassicPanelGlassSurface: View {
    let cornerRadius: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let isDark = colorScheme == .dark

        ZStack {
            shape.fill(
                LinearGradient(
                    stops: isDark
                        ? [
                            .init(color: Color(white: 0.12).opacity(0.93), location: 0.0),
                            .init(color: Color(white: 0.092).opacity(0.93), location: 1.0),
                        ]
                        : [
                            .init(color: Color.white.opacity(0.93), location: 0.0),
                            .init(color: Color(white: 0.965).opacity(0.93), location: 1.0),
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.055 : 0.34), location: 0.0),
                    .init(color: .white.opacity(isDark ? 0.015 : 0.10), location: 0.28),
                    .init(color: .clear, location: 0.56),
                    .init(color: .white.opacity(isDark ? 0.025 : 0.12), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
        }
        .allowsHitTesting(false)
    }
}
