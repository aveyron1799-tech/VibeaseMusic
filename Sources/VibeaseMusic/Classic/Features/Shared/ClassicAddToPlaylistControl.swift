// Classic theme: Liquid Glass add-to-playlist popover & sheet.
import SwiftUI

/// Toolbar / Now-Playing button next to `ClassicLikeButton` that opens a popover
/// to create a new playlist or add the track to an existing playlist.
struct ClassicAddToPlaylistButton: View {
    let track: Track
    var size: CGFloat = 13

    @State private var showPopover = false

    var body: some View {
        ClassicPlayerIconButton(
            icon: "text.badge.plus",
            size: size,
            isActive: showPopover
        ) {
            showPopover.toggle()
        }
        .help("收藏到歌单")
        .accessibilityLabel("收藏到歌单")
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            ClassicAddToPlaylistPickerContent(track: track, isPopover: true) {
                showPopover = false
            }
        }
    }
}

/// Shared picker content used by both the player popover and the track-row sheet.
struct ClassicAddToPlaylistPickerContent: View {
    let track: Track
    var isPopover: Bool = true
    let onDismiss: () -> Void

    @Environment(AccountStore.self) private var account
    @Environment(\.openLogin) private var openLogin
    @Environment(\.colorScheme) private var colorScheme

    @State private var newName = ""
    @State private var isPrivate = false
    @State private var filterText = ""
    @State private var isCreating = false
    @State private var addingPlaylistID: Int?
    @State private var addedPlaylistID: Int?
    @FocusState private var createFocused: Bool
    @FocusState private var filterFocused: Bool

    private var isDark: Bool { colorScheme == .dark }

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
        let sheetRadius: CGFloat = 18

        VStack(alignment: .leading, spacing: 0) {
            header
            glassDivider

            if !account.isLoggedIn {
                loggedOutBody
            } else {
                createSection
                glassDivider

                if account.createdPlaylists.count > 6 {
                    filterBar
                    glassDivider
                }

                playlistListSection
            }
        }
        .frame(width: 348)
        .background {
            if !isPopover {
                ZStack {
                    BehindWindowLiquidGlass(style: .regular, cornerRadius: sheetRadius, isDark: isDark)
                    LinearGradient(
                        stops: isDark
                            ? [
                                .init(color: Color(white: 0.11).opacity(0.56), location: 0.0),
                                .init(color: Color(white: 0.085).opacity(0.68), location: 1.0),
                            ]
                            : [
                                .init(color: Color.white.opacity(0.78), location: 0.0),
                                .init(color: Color(white: 0.95).opacity(0.82), location: 1.0),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: isPopover ? 14 : sheetRadius, style: .continuous))
        .overlay {
            if !isPopover {
                DualSpecularRim(cornerRadius: sheetRadius, tone: .adaptive(colorScheme))
            }
        }
        .focusEffectDisabled()
    }

    private var glassDivider: some View {
        Rectangle()
            .fill(isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06))
            .frame(height: 0.6)
    }

    private var header: some View {
        let coverShape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        return HStack(spacing: 10) {
            CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(80), animated: false)
                .frame(width: 36, height: 36)
                .clipShape(coverShape)
                .overlay(
                    coverShape.strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [.white.opacity(0.32), .white.opacity(0.08)]
                                : [.white.opacity(0.90), .black.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.6
                    )
                )
                .shadow(color: .black.opacity(isDark ? 0.24 : 0.10), radius: 4, y: 1.5)

            VStack(alignment: .leading, spacing: 2) {
                Text("收藏到歌单")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.90))
                Text("\(track.name) · \(track.artistNames)")
                    .font(.system(size: 11))
                    .foregroundStyle(isDark ? Color.white.opacity(0.60) : Color.black.opacity(0.54))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isPopover {
                LiquidGlassBareGlyphButton(
                    systemName: "xmark",
                    size: 10.5,
                    weight: .semibold,
                    hitSize: 26
                ) {
                    onDismiss()
                }
                .help("关闭")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private var loggedOutBody: some View {
        VStack(spacing: 12) {
            Image(systemName: "music.note.list")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.tertiary)
            Text("登录后即可收藏歌曲到歌单")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
            LiquidGlassCapsuleButton("登录", role: .prominent, size: .compact) {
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
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .padding(.horizontal, 16)
    }

    private var createSection: some View {
        HStack(spacing: 8) {
            TextField("新建歌单名称", text: $newName)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($createFocused)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background { LiquidGlassInputCapsule(isFocused: createFocused) }
                .onSubmit {
                    createAndAdd()
                }

            Button {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.80)) {
                    isPrivate.toggle()
                }
            } label: {
                privacyToggleLabel
            }
            .buttonStyle(GlassPressStyle())
            .help(isPrivate ? String(localized: "隐私歌单（仅自己可见）") : String(localized: "公开歌单"))

            LiquidGlassCapsuleButton(
                role: .prominent,
                size: .compact,
                disabled: trimmedName.isEmpty || isCreating || addingPlaylistID != nil,
                action: createAndAdd
            ) {
                if isCreating {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 56)
                } else {
                    Text("创建并添加")
                }
            }
        }
        .padding(12)
    }

    private var privacyToggleLabel: some View {
        let fill: Color = isPrivate
            ? (isDark ? Color.white.opacity(0.24) : Color.white.opacity(0.95))
            : (isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
        let stroke: Color = isPrivate
            ? (isDark ? Color.white.opacity(0.38) : Color.black.opacity(0.10))
            : (isDark ? Color.white.opacity(0.15) : Color.black.opacity(0.07))
        let fg: Color = isDark
            ? Color.white.opacity(isPrivate ? 0.96 : 0.62)
            : Color.black.opacity(isPrivate ? 0.90 : 0.56)

        return ZStack {
            Circle()
                .fill(fill)
                .overlay(Circle().strokeBorder(stroke, lineWidth: 0.7))
            Image(systemName: isPrivate ? "lock.fill" : "lock.open")
                .font(.system(size: 11, weight: isPrivate ? .semibold : .medium))
                .foregroundStyle(fg)
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
    }

    private var filterBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("筛选歌单", text: $filterText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($filterFocused)
            if !filterText.isEmpty {
                Button {
                    filterText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5.5)
        .background { LiquidGlassInputCapsule(isFocused: filterFocused) }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var playlistListSection: some View {
        if account.createdPlaylists.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "music.note.list")
                    .font(.system(size: 26, weight: .light))
                    .foregroundStyle(.tertiary)
                Text("还没有创建歌单，在上方输入名称即可新建并添加")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 34)
            .padding(.horizontal, 20)
        } else if filteredPlaylists.isEmpty {
            Text("没有找到匹配的歌单")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(filteredPlaylists) { playlist in
                        AddToPlaylistGlassRow(
                            playlist: playlist,
                            isAdding: addingPlaylistID == playlist.id,
                            isAdded: addedPlaylistID == playlist.id,
                            disabled: addingPlaylistID != nil || isCreating
                        ) {
                            add(to: playlist)
                        }
                    }
                }
                .padding(8)
            }
            .classicHoverScrollIndicators()
            .frame(height: min(CGFloat(filteredPlaylists.count) * 48 + 16, 240))
        }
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

private struct AddToPlaylistGlassRow: View {
    let playlist: PlaylistSummary
    let isAdding: Bool
    let isAdded: Bool
    let disabled: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: 7, style: .continuous)

        Button(action: action) {
            HStack(spacing: 10) {
                CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(80), animated: false)
                    .frame(width: 34, height: 34)
                    .clipShape(coverShape)
                    .overlay(
                        coverShape.strokeBorder(
                            .white.opacity(isDark ? 0.24 : 0.72),
                            lineWidth: 0.55
                        )
                    )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(playlist.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.88))
                            .lineLimit(1)
                        if playlist.privacy == 10 {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Text("\(playlist.trackCount) 首")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)

                if isAdding {
                    ProgressView()
                        .controlSize(.small)
                } else if isAdded {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(isDark ? Color.white.opacity(0.96) : Color.black.opacity(0.88))
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(
                            isDark
                                ? Color.white.opacity(isHovering ? 0.85 : 0.45)
                                : Color.black.opacity(isHovering ? 0.75 : 0.36)
                        )
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(LiquidGlassRowBackdrop(cornerRadius: 10, isActive: isAdded, isHovering: isHovering))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.98, pressedOpacity: 0.85))
        .disabled(disabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovering = hovering }
        }
    }
}
