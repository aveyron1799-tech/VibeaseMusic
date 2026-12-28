// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

// MARK: - Lyrics panel

struct ClassicLyricsPanel: View {
    @Environment(PlayerService.self) private var player
    @Environment(SettingsManager.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    @State private var activeIndex: Int?
    @State private var isUserScrolling = false
    @State private var resumeTask: Task<Void, Never>?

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
            ClearLiquidGlassBacking(
                cornerRadius: radius,
                tint: isDark ? Color(white: 0.08).opacity(0.54) : Color.white.opacity(0.60)
            )
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .shadow(color: .black.opacity(isDark ? 0.34 : 0.09), radius: 18, y: 6)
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
            Button {
                player.activePanel = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.classicPressable)
            .help("关闭")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var content: some View {
        if let lyrics = player.lyrics, !lyrics.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        Color.clear.frame(height: 120)
                        ForEach(lyrics.lines) { line in
                            lyricLine(line, isActive: line.id == activeIndex)
                                .id(line.id)
                        }
                        Color.clear.frame(height: 160)
                    }
                    .padding(.horizontal, 20)
                }
                .onAppear {
                    activeIndex = player.activeLyricIndex
                    if let activeIndex { proxy.scrollTo(activeIndex, anchor: .center) }
                }
                .onChange(of: player.activeLyricIndex) {
                    let index = player.activeLyricIndex
                    guard index != activeIndex else { return }
                    activeIndex = index
                    guard !isUserScrolling, let index else { return }
                    withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) {
                        proxy.scrollTo(index, anchor: .center)
                    }
                }
                .onChange(of: player.currentTrack?.id) {
                    activeIndex = nil
                    proxy.scrollTo(0, anchor: .top)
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

    private func lyricLine(_ line: LyricLine, isActive: Bool) -> some View {
        Button {
            player.seek(to: line.time)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: isActive ? 16 : 14, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                if settings.showLyricsTranslation, let translation = line.translation {
                    Text(translation)
                        .font(.system(size: isActive ? 13 : 12))
                        .foregroundStyle(isActive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(isActive ? 1 : 0.75)
        }
        .buttonStyle(.plain)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: isActive)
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
            ClearLiquidGlassBacking(
                cornerRadius: radius,
                tint: isDark ? Color(white: 0.08).opacity(0.54) : Color.white.opacity(0.60)
            )
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .shadow(color: .black.opacity(isDark ? 0.34 : 0.09), radius: 18, y: 6)
    }

    private func header(count: Int) -> some View {
        HStack {
            Text("播放队列")
                .font(.headline)
            Text("\(count) 首")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
            Button {
                player.activePanel = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .background(.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.classicPressable)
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
    @State private var isHovering = false

    var body: some View {
        Button {
            guard !isCurrent else { return }
            player.jumpTo(track)
        } label: {
            HStack(spacing: 10) {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 36, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(track.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isCurrent ? ClassicTheme.accent : .primary)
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
                    Button {
                        player.removeFromUpcoming(track)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.classicPressable)
                } else {
                    Text(track.durationText)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.quaternary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.classicInteractiveRow)
        .onHover { isHovering = $0 }
    }
}
