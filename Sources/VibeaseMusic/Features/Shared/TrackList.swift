import SwiftUI

enum TrackRowStyle {
    /// Artwork + album column (playlists, search, daily).
    case full
    /// Track number, no artwork (album pages).
    case albumTrack
    /// Compact with artwork, no album column (artist hot songs, panels).
    case compact
}

// MARK: - Row

struct TrackRow: View {
    let track: Track
    let index: Int
    var style: TrackRowStyle = .full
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
    @State private var isHovering = false
    @State private var isHoveringAlbum = false

    private var isCurrent: Bool { player.currentTrack?.id == track.id }
    private var isPlayable: Bool { playability == .playable }

    var body: some View {
        HStack(spacing: 12) {
            leadingIndicator

            if style != .albumTrack {
                CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.5))
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(track.name)
                        .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Theme.accent : Theme.ink.opacity(0.92))
                        .lineLimit(1)
                    if let subtitle = track.subtitle {
                        Text("(\(subtitle))")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                    if track.fee == 1 {
                        VIPBadge()
                    }
                }
                Text(track.artistNames)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink.opacity(0.52))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if style == .full {
                NavigationLink(value: Destination.album(track.album.id)) {
                    Text(track.album.name)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.ink.opacity(isHoveringAlbum ? 0.9 : 0.5))
                        .underline(isHoveringAlbum)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .onHover { isHoveringAlbum = $0 }
                .frame(maxWidth: 220, alignment: .leading)
            }

            if let reason = playability.reason {
                Text(reason)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Theme.hairline, lineWidth: 0.75))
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
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                    .fill(isHovering ? Theme.wash : (isCurrent ? Theme.accent.opacity(0.05) : .clear))
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 2.5, height: isCurrent ? 18 : 0)
                    .opacity(isCurrent ? 1 : 0)
                    .animation(AppAnimation.spring, value: isCurrent)
            }
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            withAnimation(AppAnimation.quick) { isHovering = hovering }
        }
        .onTapGesture(count: 2) {
            if isPlayable { onPlay() }
        }
        .contextMenu { contextMenuItems }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        ZStack {
            if isCurrent {
                PlayingIndicator(animating: player.isPlaying)
            } else if isHovering, isPlayable {
                Button(action: onPlay) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                Text(String(format: "%02d", index))
                    .font(.serif(13).monospacedDigit())
                    .foregroundStyle(Theme.ink.opacity(0.38))
            }
        }
        .frame(width: 28)
    }

    private var likeAndDuration: some View {
        HStack(spacing: 8) {
            let liked = account.isLiked(track.id)
            LikeButton(trackID: track.id, size: 12, restingColor: Theme.ink.opacity(0.5), diameter: 24)
                .opacity(liked || isHovering ? 1 : 0)
                .allowsHitTesting(liked || isHovering)
                .accessibilityHidden(!(liked || isHovering))

            Text(track.durationText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(Theme.ink.opacity(0.4))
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

struct PlayingIndicator: View {
    var animating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 20, paused: !animating)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            // Three reeds swaying at their own pace.
            HStack(spacing: 2.5) {
                ForEach(0..<3, id: \.self) { i in
                    let phase = t * (1.6 + Double(i) * 0.45) + Double(i) * 1.3
                    let height: CGFloat = animating ? 4 + 9 * (0.5 + 0.5 * sin(phase)) : 3
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: 2, height: height)
                }
            }
            .frame(height: 14, alignment: .center)
        }
    }
}

// MARK: - Track list

struct TrackListView: View {
    let tracks: [Track]
    var style: TrackRowStyle = .full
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
                TrackRow(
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
            AddToPlaylistSheet(track: track)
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
                    .frame(width: 68, alignment: .trailing)
            }
            .font(.system(size: 10.5, weight: .medium))
            .tracking(1)
            .foregroundStyle(Theme.ink.opacity(0.38))
            .padding(.horizontal, 10)
            Rectangle()
                .fill(Theme.hairline)
                .frame(height: 0.75)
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

struct AddToPlaylistSheet: View {
    let track: Track
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AddToPlaylistPickerContent(track: track, isPopover: false) {
            dismiss()
        }
    }
}
