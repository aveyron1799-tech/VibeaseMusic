// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

enum ClassicTrackRowStyle {
    /// Artwork + album column (playlists, search, daily).
    case full
    /// Track number, no artwork (album pages).
    case albumTrack
    /// Compact with artwork, no album column (artist hot songs, panels).
    case compact
}

// MARK: - Row

struct ClassicTrackRow: View {
    let track: Track
    let index: Int
    var style: ClassicTrackRowStyle = .full
    var playability: TrackPlayability = .playable
    /// Extra trailing text (e.g. play count for recents).
    var trailingText: String?
    /// Set when the row lives inside a user's own playlist (enables 删除).
    var removableFromPlaylistID: Int?
    var onRemoved: (() -> Void)?
    var onAddToPlaylist: ((Track) -> Void)?
    let onPlay: () -> Void

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var isHoveringAlbum = false

    private var isCurrent: Bool { player.currentTrack?.id == track.id }
    private var isPlayable: Bool { playability == .playable }
    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: ClassicTheme.Radius.small, style: .continuous)

        HStack(spacing: 12) {
            leadingIndicator

            if style != .albumTrack {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 42, height: 42)
                    .clipShape(coverShape)
                    .overlay(
                        coverShape.strokeBorder(
                            .white.opacity(isDark ? 0.16 : 0.65),
                            lineWidth: 0.5
                        )
                    )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.name)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(
                            isCurrent
                                ? (isDark ? Color.white.opacity(0.98) : Color.black.opacity(0.94))
                                : .primary
                        )
                        .lineLimit(1)
                    if let subtitle = track.subtitle {
                        Text("(\(subtitle))")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if track.fee == 1 {
                        GlassMicroBadge(text: "VIP")
                    }
                }
                Text(track.artistNames)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if style == .full {
                albumLabel
                    .frame(maxWidth: 220, alignment: .leading)
            }

            if let reason = playability.reason {
                Text(reason)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            }

            if let trailingText {
                Text(trailingText)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }

            likeAndDuration
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        // Fixed row height keeps lazy-stack height estimation exact,
        // preventing scroll-offset jumps in long lists (#3).
        .frame(height: style == .albumTrack ? 46 : 52)
        .opacity(isPlayable ? 1 : 0.45)
        .background(
            LiquidGlassRowBackdrop(
                cornerRadius: 10,
                isActive: isCurrent,
                isHovering: isHovering
            )
        )
        .contentShape(Rectangle())
        .onSettledHover { hovering in
            withAnimation(ClassicAnimation.quick) { isHovering = hovering }
        }
        .onTapGesture(count: 2) {
            if isPlayable { onPlay() }
        }
        .contextMenu { contextMenuItems }
    }

    /// A fast scroll builds dozens of rows per second, and the album link and like
    /// button are a sizeable share of each. They only exist while the pointer is on
    /// the row; the context menu offers the same actions without it.
    @ViewBuilder
    private var albumLabel: some View {
        let label = Text(track.album.name)
            .font(.system(size: 12))
            .foregroundStyle(isHoveringAlbum ? .primary : .secondary)
            .underline(isHoveringAlbum)
            .lineLimit(1)
        if isHovering {
            NavigationLink(value: Destination.album(track.album.id)) { label }
                .buttonStyle(.plain)
                .onHover { isHoveringAlbum = $0 }
                .onDisappear { isHoveringAlbum = false }
        } else {
            label
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        ZStack {
            if isCurrent {
                ClassicPlayingIndicator(animating: player.isPlaying)
            } else if isHovering, isPlayable {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.classicPressable)
            } else {
                Text(String(index))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: 28)
    }

    private var likeAndDuration: some View {
        HStack(spacing: 6) {
            let liked = account.isLiked(track.id)
            ZStack {
                if liked || isHovering {
                    LiquidGlassHeartButton(trackID: track.id, size: 12.5, hitSize: 24)
                        .transition(.opacity)
                }
            }
            .frame(width: 24)

            Text(track.durationText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 36, alignment: .trailing)
        }
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        Button("播放") { onPlay() }
        Button("下一首播放") {
            player.addToPlayNext(track)
        }
        Divider()
        let liked = account.isLiked(track.id)
        Button(liked ? String(localized: "从「我喜欢」中移除") : String(localized: "添加到「我喜欢」")) {
            Task { await account.toggleLike(trackID: track.id) }
        }
        if let onAddToPlaylist {
            Button("收藏到歌单…") {
                onAddToPlaylist(track)
            }
        }
        if let pid = removableFromPlaylistID {
            Button("从歌单中删除", role: .destructive) {
                Task {
                    do {
                        try await NeteaseAPI.playlistTracks(op: "del", playlistID: pid, trackIDs: [track.id])
                        onRemoved?()
                        ToastCenter.shared.show(String(localized: "已从歌单中删除"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
        }
        Divider()
        if track.album.id > 0 {
            NavigationLink(value: Destination.album(track.album.id)) {
                Text("查看专辑")
            }
        }
        ForEach(track.artists.prefix(3)) { artist in
            NavigationLink(value: Destination.artist(artist.id)) {
                Text("查看歌手：\(artist.name)")
            }
        }
        Divider()
        Button("复制链接") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
                "https://music.163.com/#/song?id=\(track.id)", forType: .string
            )
            ToastCenter.shared.show(String(localized: "链接已复制"))
        }
    }
}

// MARK: - Playing indicator

struct ClassicPlayingIndicator: View {
    var animating: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PlaybackBars(
            motion: .level,
            color: colorScheme == .dark ? .white.opacity(0.95) : Color(white: 0.14).opacity(0.86),
            barWidth: 2.5,
            spacing: 2,
            heights: [12, 12, 12, 12],
            animating: animating
        )
        .frame(height: 14)
    }
}

// MARK: - Track list

struct ClassicTrackListView: View {
    let tracks: [Track]
    var style: ClassicTrackRowStyle = .full
    var privileges: [Int: TrackPrivilege] = [:]
    var source: PlaySource = .none
    var removableFromPlaylistID: Int?
    var onRemoved: ((Track) -> Void)?

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @State private var addToPlaylistTrack: Track?

    var body: some View {
        let entries = tracks.enumerated().map { (key: "\($0.offset)-\($0.element.id)", index: $0.offset, track: $0.element) }
        LazyVStack(spacing: 1) {
            if style == .full, !tracks.isEmpty {
                columnHeader
            }
            ForEach(entries, id: \.key) { entry in
                let track = entry.track
                ClassicTrackRow(
                    track: track,
                    index: style == .albumTrack ? (track.trackNo > 0 ? track.trackNo : entry.index + 1) : entry.index + 1,
                    style: style,
                    playability: playability(of: track),
                    removableFromPlaylistID: removableFromPlaylistID,
                    onRemoved: { onRemoved?(track) },
                    onAddToPlaylist: { addToPlaylistTrack = $0 }
                ) {
                    player.play(tracks: playableTracks, source: source, startAt: track)
                }
            }
        }
        .sheet(item: $addToPlaylistTrack) { track in
            ClassicAddToPlaylistSheet(track: track)
        }
    }

    private var columnHeader: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Text("#")
                    .frame(width: 28)
                Text("标题")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("专辑")
                    .frame(maxWidth: 220, alignment: .leading)
                Text("时长")
                    .frame(width: 58, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 10)
            Rectangle()
                .fill(.primary.opacity(0.06))
                .frame(height: 0.5)
                .padding(.horizontal, 10)
        }
        .padding(.bottom, 4)
    }

    private var playableTracks: [Track] {
        tracks.filter { playability(of: $0) == .playable }
    }

    private func playability(of track: Track) -> TrackPlayability {
        // With unblock enabled, gray tracks resolve from third-party sources.
        if SettingsManager.shared.enableUnblock { return .playable }
        return track.playability(
            privilege: privileges[track.id],
            isLoggedIn: account.isLoggedIn,
            vipType: account.vipType
        )
    }
}

// MARK: - Add to playlist

struct ClassicAddToPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ClassicAddToPlaylistPickerContent(track: track, isPopover: false) {
            dismiss()
        }
    }
}
