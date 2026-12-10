import SwiftUI

/// Toolbar / Now-Playing button next to `LikeButton` that opens a popover to
/// create a new playlist or add the track to an existing playlist.
struct AddToPlaylistButton: View {
    let track: Track
    var size: CGFloat = 13
    var diameter: CGFloat = 26
    var showsBorder: Bool = false

    @State private var showPopover = false
    @State private var isHovering = false

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            Image(systemName: "text.badge.plus")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(showPopover ? Theme.accent : Theme.ink.opacity(isHovering ? 0.95 : 0.72))
                .frame(width: diameter, height: diameter)
                .background {
                    if showsBorder {
                        Circle()
                            .fill(isHovering ? Theme.wash : .clear)
                            .overlay(Circle().strokeBorder(Theme.ink.opacity(0.14), lineWidth: 0.75))
                    } else {
                        Circle()
                            .fill(isHovering ? Theme.wash : .clear)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.pressable)
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
        .help("收藏到歌单")
        .accessibilityLabel("收藏到歌单")
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            AddToPlaylistPickerContent(track: track, isPopover: true) {
                showPopover = false
            }
        }
    }
}

/// Shared picker content used by both the player popover and the track-row sheet.
struct AddToPlaylistPickerContent: View {
    let track: Track
    var isPopover: Bool = true
    let onDismiss: () -> Void

    @Environment(AccountStore.self) private var account
    @Environment(\.openLogin) private var openLogin

    @State private var newName = ""
    @State private var isPrivate = false
    @State private var filterText = ""
    @State private var isCreating = false
    @State private var addingPlaylistID: Int?
    @State private var addedPlaylistID: Int?

    private var trimmedName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredPlaylists: [PlaylistSummary] {
        let query = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return account.createdPlaylists }
        return account.createdPlaylists.filter {
            $0.name.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.hairline).frame(height: 0.75)

            if !account.isLoggedIn {
                loggedOutBody
            } else {
                createSection
                Rectangle().fill(Theme.hairline).frame(height: 0.75)

                if account.createdPlaylists.count > 6 {
                    filterBar
                    Rectangle().fill(Theme.hairline).frame(height: 0.75)
                }

                playlistListSection
            }
        }
        .frame(width: 340)
        .background {
            if !isPopover {
                PaperBackground()
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(80), animated: false)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.5)
                )

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("收藏到歌单")
                        .font(.serif(14, .bold))
                        .foregroundStyle(Theme.ink)
                    Circle().fill(Theme.accent).frame(width: 4, height: 4)
                }
                Text("\(track.name) · \(track.artistNames)")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.ink.opacity(0.55))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isPopover {
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.55))
                        .frame(width: 24, height: 24)
                        .background(Theme.wash, in: Circle())
                }
                .buttonStyle(.pressable)
                .help("关闭")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var loggedOutBody: some View {
        VStack(spacing: 14) {
            Image(systemName: "music.note.list")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Theme.ink.opacity(0.45))
            Text("登录后即可收藏歌曲到歌单")
                .font(.system(size: 12.5))
                .foregroundStyle(Theme.ink.opacity(0.65))
            Button("登录") {
                let shouldDefer = !isPopover
                onDismiss()
                if shouldDefer {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        openLogin()
                    }
                } else {
                    openLogin()
                }
            }
            .buttonStyle(.ink)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 16)
    }

    private var createSection: some View {
        HStack(spacing: 8) {
            TextField("新建歌单名称", text: $newName)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Theme.sheet, in: RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: 0.75)
                )
                .onSubmit {
                    createAndAdd()
                }

            Button {
                isPrivate.toggle()
            } label: {
                Image(systemName: isPrivate ? "lock.fill" : "lock.open")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(isPrivate ? Theme.accent : Theme.ink.opacity(0.55))
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                            .fill(isPrivate ? Theme.accent.opacity(0.12) : Theme.wash)
                    )
            }
            .buttonStyle(.pressable)
            .help(isPrivate ? String(localized: "隐私歌单（仅自己可见）") : String(localized: "公开歌单"))

            Button {
                createAndAdd()
            } label: {
                if isCreating {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 56)
                } else {
                    Text("创建并添加")
                        .font(.system(size: 12, weight: .semibold))
                }
            }
            .buttonStyle(.inkOutline)
            .disabled(trimmedName.isEmpty || isCreating || addingPlaylistID != nil)
        }
        .padding(12)
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.ink.opacity(0.45))
            TextField("筛选歌单", text: $filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.ink.opacity(0.4))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    @ViewBuilder
    private var playlistListSection: some View {
        if account.createdPlaylists.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(Theme.ink.opacity(0.35))
                Text("还没有创建歌单，在上方输入名称即可新建并添加")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.ink.opacity(0.5))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .padding(.horizontal, 20)
        } else if filteredPlaylists.isEmpty {
            Text("没有找到匹配的歌单")
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink.opacity(0.5))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredPlaylists) { playlist in
                        playlistRow(playlist)
                    }
                }
                .padding(8)
            }
            .hoverScrollIndicators()
            .frame(height: min(CGFloat(filteredPlaylists.count) * 48 + 16, 240))
        }
    }

    private func playlistRow(_ playlist: PlaylistSummary) -> some View {
        Button {
            add(to: playlist)
        } label: {
            HStack(spacing: 10) {
                CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(80), animated: false)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: 0.5)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(playlist.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(1)
                        if playlist.privacy == 10 {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Theme.ink.opacity(0.4))
                        }
                    }
                    Text("\(playlist.trackCount) 首")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Theme.ink.opacity(0.5))
                }
                Spacer(minLength: 4)

                if addingPlaylistID == playlist.id {
                    ProgressView()
                        .controlSize(.small)
                } else if addedPlaylistID == playlist.id {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.accent)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.ink.opacity(0.35))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.interactiveRow)
        .disabled(addingPlaylistID != nil || isCreating)
    }

    private func add(to playlist: PlaylistSummary) {
        guard addingPlaylistID == nil, !isCreating else { return }
        addingPlaylistID = playlist.id
        Task {
            do {
                try await NeteaseAPI.playlistTracks(op: "add", playlistID: playlist.id, trackIDs: [track.id])
                addedPlaylistID = playlist.id
                ToastCenter.shared.show(String(localized: "已收藏到「\(playlist.name)」"))
                Task { await account.refreshLibrary() }
                try? await Task.sleep(for: .milliseconds(160))
                addingPlaylistID = nil
                onDismiss()
            } catch {
                addingPlaylistID = nil
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private func createAndAdd() {
        let name = trimmedName
        guard !name.isEmpty, !isCreating, addingPlaylistID == nil else { return }
        isCreating = true
        let privacyFlag = isPrivate
        Task {
            defer { isCreating = false }
            let createdID: Int
            do {
                guard let id = try await NeteaseAPI.createPlaylist(name: name, isPrivate: privacyFlag) else {
                    ToastCenter.shared.show(String(localized: "创建歌单失败"))
                    return
                }
                createdID = id
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
                return
            }

            newName = ""
            Task { await account.refreshLibrary() }

            do {
                try await NeteaseAPI.playlistTracks(op: "add", playlistID: createdID, trackIDs: [track.id])
                ToastCenter.shared.show(String(localized: "已收藏到「\(name)」"))
                Task { await account.refreshLibrary() }
                onDismiss()
            } catch {
                ToastCenter.shared.show(String(localized: "歌单已创建，但添加歌曲失败"))
            }
        }
    }
}
