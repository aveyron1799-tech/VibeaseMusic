// Classic theme: floating pure Clear Liquid Glass sidebar aligned with the menu
// bar player's optical standard (Clear glass + dual specular rim + restrained
// luminous controls + floating account pill, without diffused color wash).
import AppKit
import SwiftUI

/// Equatable on its visible inputs only: row action closures never compare
/// equal, so without this every sidebar show/hide re-evaluates every row.
struct ClassicSidebarView: View, Equatable {
    nonisolated static func == (lhs: ClassicSidebarView, rhs: ClassicSidebarView) -> Bool {
        MainActor.assumeIsolated {
            lhs.selection == rhs.selection && lhs.showLogin == rhs.showLogin
        }
    }

    @Binding var selection: SidebarItem
    @Binding var showLogin: Bool
    let onHomeDoubleClick: () -> Void

    @Environment(AccountStore.self) private var account
    @Environment(PlayerService.self) private var player
    @Environment(\.colorScheme) private var colorScheme

    @State private var showNewPlaylist = false
    @State private var newPlaylistName = ""
    @State private var avatarImage: NSImage?

    static let cornerRadius: CGFloat = 20

    private var isDark: Bool { colorScheme == .dark }

    private var glassTint: Color {
        // Strictly achromatic neutral crystal tint (R == G == B) so inactive/secondary
        // displays never amplify a cool-blue cast.
        isDark
            ? Color(white: 0.08).opacity(0.52)
            : Color.white.opacity(0.56)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)

        ZStack {
            // 1. Native pure Clear Liquid Glass refraction backing
            ClearLiquidGlassBacking(cornerRadius: Self.cornerRadius, tint: glassTint)

            // 2. Neutral crystalline diagonal catch-light (zero blue tint, subtle in dark mode)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.045 : 0.48), location: 0.0),
                    .init(color: .white.opacity(isDark ? 0.015 : 0.14), location: 0.24),
                    .init(color: .clear, location: 0.54),
                    .init(color: .white.opacity(isDark ? 0.02 : 0.16), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
            .allowsHitTesting(false)

            // 3. Foreground content
            VStack(spacing: 0) {
                topChromeBar

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 2) {
                        row(.home, title: "推荐", icon: "house", selectedIcon: "house.fill")
                        row(.explore, title: "精选", icon: "square.grid.2x2", selectedIcon: "square.grid.2x2.fill")
                        row(.fm, title: "漫游", icon: "wind", selectedIcon: "wind")

                        if account.hasAuthCookie {
                            sectionHeader("我的")
                            row(.likedSongs, title: "我喜欢的音乐", icon: "heart", selectedIcon: "heart.fill")
                            row(.daily, title: "每日推荐", icon: "calendar", selectedIcon: "calendar")
                            row(.recents, title: "最近播放", icon: "clock", selectedIcon: "clock.fill")
                            row(.collections, title: "我的收藏", icon: "star", selectedIcon: "star.fill")
                            row(.cloud, title: "音乐云盘", icon: "icloud", selectedIcon: "icloud.fill")

                            HStack(spacing: 4) {
                                sectionTitle("创建的歌单")
                                Spacer(minLength: 4)
                                SidebarGlassIconButton(
                                    systemName: "plus",
                                    size: 10.5,
                                    weight: .semibold,
                                    hitSize: 22,
                                    action: { showNewPlaylist = true }
                                )
                                .help("新建歌单")
                            }
                            .padding(.leading, 10)
                            .padding(.trailing, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 4)

                            ForEach(account.createdPlaylists) { playlist in
                                playlistRow(playlist)
                            }

                            if !account.subscribedPlaylists.isEmpty {
                                sectionHeader("收藏的歌单")
                                ForEach(account.subscribedPlaylists) { playlist in
                                    playlistRow(playlist)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 22)
                }
                .scrollContentBackground(.hidden)
                .thinAutoScrollIndicators(.vertical)
                .mask(scrollEdgeFadeMask)

                accountFooter
            }
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: Self.cornerRadius, tone: .adaptive(colorScheme)))
        .task(id: account.profile?.avatarUrl) {
            if let url = account.profile?.avatarUrl?.resizedImageURL(96) {
                avatarImage = await ImageCache.shared.image(for: url)
            } else {
                avatarImage = nil
            }
        }
        .alert("新建歌单", isPresented: $showNewPlaylist) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("创建") {
                let name = newPlaylistName.trimmingCharacters(in: .whitespaces)
                newPlaylistName = ""
                guard !name.isEmpty else { return }
                Task {
                    do {
                        try await NeteaseAPI.createPlaylist(name: name, isPrivate: false)
                        await account.refreshLibrary()
                        ToastCenter.shared.show(String(localized: "歌单已创建"))
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription)
                    }
                }
            }
            Button("取消", role: .cancel) { newPlaylistName = "" }
        }
    }

    // MARK: - Top Bar (Traffic Lights & Toolbar Sidebar Toggle Clearance)

    private var topChromeBar: some View {
        // Native traffic lights and the toolbar's interactive sidebar toggle
        // float directly over this band with comfortable clearance from the 20pt corner.
        Color.clear
            .frame(height: 42)
    }

    private var scrollEdgeFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 12)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 24)
        }
    }

    // MARK: - Section Headers & Rows

    private func sectionTitle(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(isDark ? Color.white.opacity(0.46) : Color.black.opacity(0.40))
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        sectionTitle(title)
            .padding(.leading, 10)
            .padding(.top, 14)
            .padding(.bottom, 4)
    }

    private var activeDotColor: Color {
        isDark ? .white.opacity(0.95) : Color(white: 0.20).opacity(0.62)
    }

    private func row(
        _ item: SidebarItem,
        title: LocalizedStringKey,
        icon: String,
        selectedIcon: String
    ) -> some View {
        LiquidGlassSidebarRow(
            title: title,
            icon: icon,
            selectedIcon: selectedIcon,
            isSelected: selection == item,
            activeDotColor: activeDotColor,
            action: { selection = item },
            onDoubleClick: item == .home ? onHomeDoubleClick : nil
        )
    }

    private func playlistRow(_ playlist: PlaylistSummary) -> some View {
        let isPlayingSource = player.hasCurrentTrack && player.source == .playlist(playlist.id)
        return LiquidGlassPlaylistRow(
            playlist: playlist,
            isSelected: selection == .playlist(playlist.id),
            isPlayingSource: isPlayingSource,
            isPlayingAudio: isPlayingSource && player.isPlaying,
            activeDotColor: activeDotColor,
            action: { selection = .playlist(playlist.id) }
        )
        .contextMenu {
            Button("播放") {
                Task {
                    if let detail = try? await NeteaseAPI.playlistDetail(id: playlist.id) {
                        await playPlaylist(detail)
                    }
                }
            }
            Divider()
            if playlist.creator?.userId == account.profile?.userId {
                Button("删除歌单", role: .destructive) {
                    Task {
                        try? await NeteaseAPI.deletePlaylist(id: playlist.id)
                        await account.refreshLibrary()
                    }
                }
            } else {
                Button("取消收藏") {
                    Task {
                        try? await NeteaseAPI.subscribePlaylist(id: playlist.id, subscribe: false)
                        await account.refreshLibrary()
                    }
                }
            }
        }
    }

    private func playPlaylist(_ detail: NeteaseAPI.PlaylistDetailResponse) async {
        var tracks = detail.playlist.tracks
        if tracks.count < detail.playlist.trackCount {
            let ids = detail.playlist.trackIds.map(\.id)
            if let full = try? await NeteaseAPI.songDetails(ids: Array(ids.prefix(1000))) {
                tracks = full.songs
            }
        }
        PlayerService.shared.play(tracks: tracks, source: .playlist(detail.playlist.id))
    }

    // MARK: - Seamless Floating Account Glass Pill (Zero Material Seam)

    @ViewBuilder
    private var accountFooter: some View {
        Group {
            if let profile = account.profile {
                LiquidGlassAccountPill(profile: profile, avatarImage: avatarImage)
            } else {
                LiquidGlassLoginPill {
                    showLogin = true
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }
}

// MARK: - Glass Icon Button (Matches MenuBarView's GlassBareGlyphButton)

struct SidebarGlassIconButton: View {
    let systemName: String
    var size: CGFloat = 13.5
    var weight: Font.Weight = .medium
    var hitSize: CGFloat = 28
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(
                        isHovering
                            ? (isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.68))
                            : .clear
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isHovering
                                    ? (isDark ? Color.white.opacity(0.28) : Color.white.opacity(0.88))
                                    : .clear,
                                lineWidth: 0.65
                            )
                    )
                    .shadow(
                        color: isHovering && !isDark ? .black.opacity(0.06) : .clear,
                        radius: 4,
                        y: 1.5
                    )
                    .frame(width: hitSize, height: hitSize)

                Image(systemName: systemName)
                    .font(.system(size: size, weight: weight))
                    .foregroundStyle(
                        isDark
                            ? Color.white.opacity(isHovering ? 0.96 : 0.72)
                            : Color.black.opacity(isHovering ? 0.88 : 0.56)
                    )
                    .shadow(color: isDark ? .black.opacity(0.24) : .clear, radius: 2, y: 1)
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

// MARK: - Luminous Glass Selection Pill Backdrop

private struct SidebarGlassRowBackdrop: View {
    let isSelected: Bool
    let isHovering: Bool

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    private let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

    var body: some View {
        ZStack {
            if isSelected {
                shape
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color.white.opacity(0.22), Color.white.opacity(0.13)]
                                : [Color.white.opacity(0.86), Color.white.opacity(0.66)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                stops: isDark
                                    ? [
                                        .init(color: .white.opacity(0.22), location: 0.0),
                                        .init(color: .white.opacity(0.07), location: 0.48),
                                        .init(color: .white.opacity(0.14), location: 1.0),
                                    ]
                                    : [
                                        .init(color: .white.opacity(0.98), location: 0.0),
                                        .init(color: .white.opacity(0.45), location: 0.50),
                                        .init(color: .white.opacity(0.80), location: 1.0),
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.8
                        )
                    )
                    .overlay {
                        if !isDark {
                            shape.strokeBorder(Color.black.opacity(0.055), lineWidth: 0.5)
                        }
                    }
                    .shadow(
                        color: .black.opacity(isDark ? 0.22 : 0.065),
                        radius: isDark ? 6 : 7,
                        x: 0,
                        y: 2
                    )
            } else if isHovering {
                shape
                    .fill(isDark ? Color.white.opacity(0.10) : Color.white.opacity(0.42))
                    .overlay(
                        shape.strokeBorder(
                            isDark ? Color.white.opacity(0.16) : Color.white.opacity(0.65),
                            lineWidth: 0.55
                        )
                    )
            }
        }
        .animation(.easeOut(duration: 0.16), value: isHovering)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isSelected)
    }
}

// MARK: - Navigation Rows

private struct LiquidGlassSidebarRow: View {
    let title: LocalizedStringKey
    let icon: String
    let selectedIcon: String
    let isSelected: Bool
    let activeDotColor: Color
    let action: () -> Void
    let onDoubleClick: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: isSelected ? selectedIcon : icon)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(iconColor)
                    .shadow(color: isDark ? .black.opacity(0.22) : .clear, radius: 2, y: 0.5)
                    .frame(width: 19, alignment: .center)
                    .symbolEffect(.bounce, value: isSelected)

                Text(title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(textColor)
                    .shadow(color: isDark ? .black.opacity(0.20) : .clear, radius: 2, y: 0.5)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isSelected {
                    Circle()
                        .fill(activeDotColor)
                        .shadow(color: activeDotColor.opacity(isDark ? 0.55 : 0.35), radius: 3, y: 0)
                        .frame(width: 4.5, height: 4.5)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 6.5)
            .background(SidebarGlassRowBackdrop(isSelected: isSelected, isHovering: isHovering))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.975, pressedOpacity: 0.84))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { onDoubleClick?() })
    }

    private var iconColor: Color {
        if isDark {
            return .white.opacity(isSelected ? 0.98 : (isHovering ? 0.88 : 0.68))
        } else {
            return .black.opacity(isSelected ? 0.90 : (isHovering ? 0.76 : 0.56))
        }
    }

    private var textColor: Color {
        if isDark {
            return .white.opacity(isSelected ? 0.98 : (isHovering ? 0.92 : 0.82))
        } else {
            return .black.opacity(isSelected ? 0.92 : (isHovering ? 0.88 : 0.78))
        }
    }
}

private struct LiquidGlassPlaylistRow: View {
    let playlist: PlaylistSummary
    let isSelected: Bool
    let isPlayingSource: Bool
    let isPlayingAudio: Bool
    let activeDotColor: Color
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let coverShape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)

        Button(action: action) {
            HStack(spacing: 9) {
                CachedAsyncImage(url: playlist.coverURL?.resizedImageURL(64), animated: false) {
                    ZStack {
                        coverShape.fill(isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                        Image(systemName: "music.note")
                            .font(.system(size: 10, weight: .light))
                            .foregroundStyle(isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.35))
                    }
                }
                .frame(width: 24, height: 24)
                .clipShape(coverShape)
                .overlay(
                    coverShape.strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(isDark ? 0.40 : 0.78),
                                .white.opacity(isDark ? 0.10 : 0.22),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.6
                    )
                )
                .shadow(color: .black.opacity(isDark ? 0.26 : 0.12), radius: 3, y: 1.5)
                .scaleEffect(isHovering ? 1.05 : 1.0)
                .animation(.spring(response: 0.26, dampingFraction: 0.8), value: isHovering)

                Text(playlist.name)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(
                        isDark
                            ? Color.white.opacity(isSelected ? 0.98 : (isHovering ? 0.92 : 0.80))
                            : Color.black.opacity(isSelected ? 0.92 : (isHovering ? 0.88 : 0.78))
                    )
                    .shadow(color: isDark ? .black.opacity(0.20) : .clear, radius: 2, y: 0.5)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if isPlayingSource {
                    PlaybackBars.waveform(color: activeDotColor, height: 10.5, animating: isPlayingAudio)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if isSelected {
                    Circle()
                        .fill(activeDotColor)
                        .shadow(color: activeDotColor.opacity(isDark ? 0.55 : 0.35), radius: 3, y: 0)
                        .frame(width: 4.5, height: 4.5)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 5)
            .background(SidebarGlassRowBackdrop(isSelected: isSelected, isHovering: isHovering))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.975, pressedOpacity: 0.84))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}

// MARK: - Floating Inner Account Glass Pill

private struct LiquidGlassAccountPill: View {
    let profile: UserProfile
    let avatarImage: NSImage?

    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @State private var showPopover = false
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }
    private let pillShape = RoundedRectangle(cornerRadius: 13, style: .continuous)

    var body: some View {
        Button {
            showPopover.toggle()
        } label: {
            HStack(spacing: 9) {
                avatar(diameter: 28)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(profile.nickname)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.88))
                        .shadow(color: isDark ? .black.opacity(0.22) : .clear, radius: 2, y: 0.5)
                        .lineLimit(1)

                    if profile.vipType > 0 {
                        Text("黑胶 VIP")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(
                                isDark
                                    ? Color.white.opacity(0.72)
                                    : Color.black.opacity(0.62)
                            )
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(
                        isDark
                            ? Color.white.opacity(isHovering ? 0.78 : 0.45)
                            : Color.black.opacity(isHovering ? 0.64 : 0.36)
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7.5)
            .background {
                pillShape
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [
                                    Color.white.opacity(isHovering ? 0.18 : 0.11),
                                    Color.white.opacity(isHovering ? 0.11 : 0.06),
                                ]
                                : [
                                    Color.white.opacity(isHovering ? 0.80 : 0.56),
                                    Color.white.opacity(isHovering ? 0.62 : 0.38),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        pillShape.strokeBorder(
                            LinearGradient(
                                colors: isDark
                                    ? [Color.white.opacity(isHovering ? 0.24 : 0.14), Color.white.opacity(0.05)]
                                    : [Color.white.opacity(0.95), Color.white.opacity(0.35)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.75
                        )
                    )
                    .overlay {
                        if !isDark {
                            pillShape.strokeBorder(Color.black.opacity(0.05), lineWidth: 0.5)
                        }
                    }
                    .shadow(
                        color: .black.opacity(isDark ? 0.18 : (isHovering ? 0.065 : 0.04)),
                        radius: isHovering ? 6 : 4,
                        y: 1.5
                    )
            }
            .contentShape(pillShape)
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.975, pressedOpacity: 0.86))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .popover(isPresented: $showPopover, arrowEdge: .top) {
            ClassicAccountCardView(profile: profile, avatarImage: avatarImage) {
                showPopover = false
            }
        }
    }

    @ViewBuilder
    private func avatar(diameter: CGFloat) -> some View {
        ClassicAccountAvatarView(avatarImage: avatarImage, diameter: diameter)
    }
}

struct ClassicAccountAvatarView: View {
    let avatarImage: NSImage?
    let diameter: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        if let avatarImage {
            Image(nsImage: avatarImage)
                .resizable()
                .scaledToFill()
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(isDark ? 0.52 : 0.92),
                                .white.opacity(isDark ? 0.14 : 0.32),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                )
                .shadow(color: .black.opacity(isDark ? 0.28 : 0.12), radius: 4, y: 1.5)
        } else {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: diameter - 2))
                .foregroundStyle(isDark ? Color.white.opacity(0.55) : Color.black.opacity(0.38))
                .frame(width: diameter, height: diameter)
        }
    }
}

struct ClassicAccountCardView: View {
    let profile: UserProfile
    let avatarImage: NSImage?
    let onDismiss: () -> Void

    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        VStack(spacing: 12) {
            ClassicAccountAvatarView(avatarImage: avatarImage, diameter: 56)
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(profile.nickname)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.90))
                    if profile.vipType > 0 {
                        GlassMicroBadge(text: "VIP")
                    }
                }
                if let signature = profile.signature, !signature.isEmpty {
                    Text(signature)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
            }
            Rectangle()
                .fill(isDark ? Color.white.opacity(0.09) : Color.black.opacity(0.06))
                .frame(height: 0.6)
            LiquidGlassCapsuleButton("退出登录", role: .secondary, size: .compact, fullWidth: true) {
                onDismiss()
                Task { await account.logout() }
            }
        }
        .padding(16)
        .frame(width: 224)
        .focusEffectDisabled()
    }
}

private struct LiquidGlassLoginPill: View {
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }
    private let pillShape = RoundedRectangle(cornerRadius: 13, style: .continuous)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(isDark ? Color.white.opacity(0.76) : Color.black.opacity(0.56))
                Text("登录网易云音乐")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.42) : Color.black.opacity(0.32))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9.5)
            .background {
                pillShape
                    .fill(
                        isDark
                            ? Color.white.opacity(isHovering ? 0.17 : 0.10)
                            : Color.white.opacity(isHovering ? 0.78 : 0.52)
                    )
                    .overlay(
                        pillShape.strokeBorder(
                            isDark ? Color.white.opacity(0.24) : Color.white.opacity(0.88),
                            lineWidth: 0.75
                        )
                    )
                    .overlay {
                        if !isDark {
                            pillShape.strokeBorder(Color.black.opacity(0.05), lineWidth: 0.5)
                        }
                    }
            }
            .contentShape(pillShape)
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.975, pressedOpacity: 0.85))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}
