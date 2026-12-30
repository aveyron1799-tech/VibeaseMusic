import SwiftUI

@MainActor
@Observable
final class HomeViewModel {
    /// Shared so the loaded page survives sidebar switches (no skeleton flash).
    static let shared = HomeViewModel()

    enum State {
        case idle, loading, loaded
        case error(String)
    }

    /// The personalized radar family — global playlist IDs whose content is
    /// generated per logged-in account (same list YesPlayMusic special-cases).
    static let radarPlaylistIDs = [
        3_136_952_023, // 私人雷达
        2_829_883_282, // 华语私人雷达
        2_829_816_518, // 欧美私人雷达
        2_829_896_389, // 日系私人雷达
    ]

    struct RadarPlaylist: Identifiable, Hashable {
        let id: Int
        let title: String
        let subtitle: String?
        let coverURL: String?
    }

    var state: State = .idle
    var recommendPlaylists: [PlaylistSummary] = []
    var radarPlaylists: [RadarPlaylist] = []
    var toplists: [ToplistItem] = []
    var newAlbums: [AlbumSummary] = []
    var topArtists: [ArtistSummary] = []
    var dailyFirstCover: String?
    private var loadedContext: String?
    private var loadGeneration = 0

    func load(loggedIn: Bool, userID: Int?) async {
        let context = loggedIn ? "user:\(userID ?? 0)" : "guest"
        if case .loaded = state, loadedContext == context { return }
        loadGeneration += 1
        let generation = loadGeneration
        if loadedContext != context {
            clearContent()
        }
        state = .loading

        async let playlistsTask = fetchRecommendPlaylists(loggedIn: loggedIn)
        async let toplistsTask = try? NeteaseAPI.toplists()
        async let albumsTask = try? NeteaseAPI.newAlbums(limit: 20)
        async let artistsTask = try? NeteaseAPI.topArtists()

        let playlists = await playlistsTask
        guard generation == loadGeneration else { return }
        let loadedToplists = (await toplistsTask ?? []).filter {
            [19_723_756, 3_779_629, 2_884_035, 3_778_678, 60198].contains($0.id)
        }
        let loadedAlbums = await albumsTask ?? []
        let artists = await artistsTask ?? []
        guard generation == loadGeneration else { return }
        recommendPlaylists = playlists
        toplists = loadedToplists
        newAlbums = loadedAlbums
        topArtists = Array(artists.shuffled().prefix(6))

        if loggedIn {
            async let dailyTask = try? NeteaseAPI.dailyRecommendSongs()
            async let radarTask: Void = loadRadarPlaylists(generation: generation)
            let daily = await dailyTask
            await radarTask
            guard generation == loadGeneration else { return }
            if let daily {
                dailyFirstCover = daily.first?.album.picUrl
            }
        }

        loadedContext = context
        state = playlists.isEmpty && newAlbums.isEmpty ? .error(String(localized: "网络连接失败")) : .loaded
    }

    func reload(loggedIn: Bool, userID: Int?) async {
        state = .idle
        await load(loggedIn: loggedIn, userID: userID)
    }

    private func loadRadarPlaylists(generation: Int) async {
        let briefs = await withTaskGroup(of: (Int, NeteaseAPI.PlaylistBrief.Body?).self) { group in
            for id in Self.radarPlaylistIDs {
                group.addTask {
                    (id, try? await NeteaseAPI.playlistBrief(id: id))
                }
            }
            var byID: [Int: NeteaseAPI.PlaylistBrief.Body] = [:]
            for await (id, brief) in group {
                if let brief { byID[id] = brief }
            }
            return byID
        }
        guard generation == loadGeneration else { return }
        radarPlaylists = Self.radarPlaylistIDs.compactMap { id in
            guard let brief = briefs[id] else { return nil }
            // Names arrive as "今天从《…》听起|私人雷达" — split into title/subtitle.
            let parts = (brief.name ?? "").components(separatedBy: "|")
            let title = parts.count > 1 ? parts.last! : (brief.name ?? String(localized: "雷达歌单"))
            let subtitle = parts.count > 1 ? parts.dropLast().joined(separator: "|") : nil
            return RadarPlaylist(id: id, title: title, subtitle: subtitle, coverURL: brief.coverImgUrl)
        }
    }

    private func clearContent() {
        recommendPlaylists = []
        radarPlaylists = []
        toplists = []
        newAlbums = []
        topArtists = []
        dailyFirstCover = nil
    }

    private func fetchRecommendPlaylists(loggedIn: Bool) async -> [PlaylistSummary] {
        if loggedIn {
            async let recommend = try? NeteaseAPI.recommendResource()
            async let personalized = try? NeteaseAPI.personalizedPlaylists(limit: 30)
            let head = await recommend ?? []
            let tail = await personalized ?? []
            var seen = Set<Int>()
            return (head + tail).filter { seen.insert($0.id).inserted }
        }
        return (try? await NeteaseAPI.personalizedPlaylists(limit: 30)) ?? []
    }
}

struct ClassicHomeView: View {
    let scrollToTopRequest: Int
    @Environment(AccountStore.self) private var account
    @Environment(PlayerService.self) private var player
    @Environment(\.openLogin) private var openLogin
    @State private var model = HomeViewModel.shared

    var body: some View {
        ScrollViewReader { scrollProxy in
            ScrollView {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 1).id("home-top")
                    switch model.state {
                    case .idle, .loading:
                        loadingBody
                    case .error(let message):
                        ClassicErrorStateView(message: message) {
                            Task {
                                await model.reload(
                                    loggedIn: account.isLoggedIn, userID: account.profile?.userId
                                )
                            }
                        }
                        .frame(minHeight: 400)
                    case .loaded:
                        loadedBody
                    }
                }
            }
            .classicHoverScrollIndicators()
            .onChange(of: scrollToTopRequest) {
                withAnimation(ClassicAnimation.smooth) {
                    scrollProxy.scrollTo("home-top", anchor: .top)
                }
            }
        }
        .navigationTitle("推荐")
        .task(id: "\(account.sessionVersion)-\(account.profile?.userId ?? 0)-\(account.isLoggedIn)") {
            await model.load(loggedIn: account.isLoggedIn, userID: account.profile?.userId)
        }
    }

    private var loadingBody: some View {
        VStack(alignment: .leading, spacing: 32) {
            HStack(spacing: 16) {
                ForEach(0..<3, id: \.self) { _ in
                    ClassicSkeletonView(cornerRadius: ClassicTheme.Radius.large)
                        .frame(maxWidth: .infinity)
                        .frame(height: 166)
                }
            }
            ClassicSkeletonShelf()
            ClassicSkeletonShelf()
        }
        .padding(ClassicTheme.Layout.contentInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var loadedBody: some View {
        // Not lazy: there are only a handful of shelves, and a lazy stack rebuilds
        // each one (an NSScrollView hosting a dozen cards) every time it scrolls
        // back in, which costs several frames.
        VStack(alignment: .leading, spacing: 34) {
            featureCards
                .padding(.top, 8)

            if !model.recommendPlaylists.isEmpty {
                ClassicShelf(title: "推荐歌单") {
                    ForEach(Array(model.recommendPlaylists.prefix(12).enumerated()), id: \.element.id) { index, playlist in
                        playlistCard(playlist)
                            .classicStaggeredAppearance(index: index, id: "home-rec-\(playlist.id)")
                    }
                }
            }

            if !model.radarPlaylists.isEmpty {
                ClassicShelf(title: "雷达歌单") {
                    ForEach(model.radarPlaylists) { radar in
                        ClassicNavigationCoverCard(
                            destination: .playlist(radar.id),
                            coverURL: radar.coverURL?.resizedImageURL(384),
                            title: radar.title,
                            subtitle: radar.subtitle,
                            onPlay: { playPlaylist(radar.id) }
                        )
                    }
                }
            }

            if !model.toplists.isEmpty {
                ClassicShelf(title: "排行榜", destination: .toplists) {
                    ForEach(model.toplists) { toplist in
                        NavigationLink(value: Destination.playlist(toplist.id)) {
                            toplistCard(toplist)
                        }
                        .buttonStyle(.classicInteractiveCard)
                    }
                }
            }

            if !model.newAlbums.isEmpty {
                ClassicShelf(title: "新碟上架") {
                    ForEach(model.newAlbums) { album in
                        albumCard(album)
                    }
                }
            }

            if !model.topArtists.isEmpty {
                ClassicShelf(title: "推荐歌手") {
                    ForEach(model.topArtists) { artist in
                        artistCard(artist)
                    }
                }
            }

            Color.clear.frame(height: 8)
        }
        .padding(.vertical, ClassicTheme.Layout.contentInset - 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Feature cards

    private var featureCards: some View {
        featureCardRow
    }

    private var featureCardRow: some View {
            HStack(spacing: 16) {
                if account.isLoggedIn {
                    NavigationLink(value: Destination.daily) {
                        ClassicFeatureCard(
                            title: "每日推荐",
                            subtitle: "根据你的口味生成",
                            icon: "calendar",
                            coverURL: model.dailyFirstCover?.resizedImageURL(512),
                            showsDate: true
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.startFM()
                    } label: {
                        ClassicFeatureCard(
                            title: "私人漫游",
                            subtitle: "从喜欢的歌开始漫游",
                            icon: "wave.3.right.circle.fill",
                            gradient: [Color(red: 0.16, green: 0.20, blue: 0.42),
                                       Color(red: 0.36, green: 0.24, blue: 0.62)]
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        startHeartbeatMode()
                    } label: {
                        ClassicFeatureCard(
                            title: "心动模式",
                            subtitle: "你的红心歌曲和相似推荐",
                            icon: "heart.circle.fill",
                            gradient: [Color(red: 0.85, green: 0.19, blue: 0.41),
                                       Color(red: 0.98, green: 0.42, blue: 0.34)]
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        openLogin()
                    } label: {
                        ClassicFeatureCard(
                            title: "登录网易云音乐",
                            subtitle: "解锁每日推荐、私人漫游与心动模式",
                            icon: "person.crop.circle.badge.checkmark",
                            gradient: [Color(red: 0.32, green: 0.36, blue: 0.44),
                                       Color(red: 0.50, green: 0.55, blue: 0.64)]
                        )
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 460)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, ClassicTheme.Layout.contentInset)
            .padding(.vertical, 10)
    }

    private func startHeartbeatMode() {
        guard let likedList = account.likedSongsPlaylist else { return }
        Task {
            guard let seed = account.likedTrackIDs.randomElement() else {
                ToastCenter.shared.show(String(localized: "先收藏一些喜欢的歌曲吧"))
                return
            }
            do {
                let tracks = try await NeteaseAPI.intelligenceList(songID: seed, playlistID: likedList.id)
                guard !tracks.isEmpty else {
                    ToastCenter.shared.show(String(localized: "心动模式暂时不可用"))
                    return
                }
                player.play(tracks: tracks, source: .playlist(likedList.id))
                ToastCenter.shared.show(String(localized: "已开启心动模式"))
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    // MARK: - Cards

    private func playlistCard(_ playlist: PlaylistSummary) -> some View {
        ClassicNavigationCoverCard(
            destination: .playlist(playlist.id),
            coverURL: playlist.coverURL?.resizedImageURL(384),
            title: playlist.name,
            subtitle: playlist.copywriter,
            playCount: playlist.playCount,
            onPlay: { playPlaylist(playlist.id) }
        )
    }

    private func albumCard(_ album: AlbumSummary) -> some View {
        ClassicNavigationCoverCard(
            destination: .album(album.id),
            coverURL: album.picUrl?.resizedImageURL(384),
            title: album.name,
            subtitle: album.artistName,
            onPlay: {
                Task {
                    if let detail = try? await NeteaseAPI.album(id: album.id) {
                        player.play(tracks: detail.songs, source: .album(album.id))
                    }
                }
            }
        )
    }

    private func artistCard(_ artist: ArtistSummary) -> some View {
        NavigationLink(value: Destination.artist(artist.id)) {
            VStack(spacing: 10) {
                CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                    .frame(width: 128, height: 128)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                Text(artist.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(width: 140)
            .contentShape(Rectangle())
        }
        .buttonStyle(.classicInteractiveCard)
    }

    private func toplistCard(_ toplist: ToplistItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CachedAsyncImage(url: toplist.coverImgUrl?.resizedImageURL(384))
                    .frame(width: ClassicTheme.Layout.cardSize, height: ClassicTheme.Layout.cardSize)
                    .clipShape(RoundedRectangle(cornerRadius: ClassicTheme.Radius.standard, style: .continuous))
                LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: ClassicTheme.Radius.standard, style: .continuous))
                Text(toplist.updateFrequency ?? "")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(8)
            }
            .frame(width: ClassicTheme.Layout.cardSize, height: ClassicTheme.Layout.cardSize)
            Text(toplist.name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(width: ClassicTheme.Layout.cardSize, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func playPlaylist(_ id: Int) {
        Task {
            guard let detail = try? await NeteaseAPI.playlistDetail(id: id) else { return }
            var tracks = detail.playlist.tracks
            if tracks.count < detail.playlist.trackCount {
                let ids = detail.playlist.trackIds.map(\.id)
                if let full = try? await NeteaseAPI.songDetails(ids: Array(ids.prefix(1000))),
                   !full.songs.isEmpty {
                    tracks = full.songs
                }
            }
            guard !tracks.isEmpty else { return }
            player.play(tracks: tracks, source: .playlist(id))
        }
    }
}

// MARK: - Feature card

struct ClassicFeatureCard: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let icon: String
    var coverURL: URL?
    var gradient: [Color] = [Color(red: 0.75, green: 0.16, blue: 0.22),
                             Color(red: 0.95, green: 0.35, blue: 0.28)]
    var showsDate = false

    @State private var isHovering = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let radius: CGFloat = 22
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let isDark = colorScheme == .dark

        ZStack {
            // 1. Deterministic crystalline surface (avoids macOS 26/27 CABackdropLayer /
            // vibrantColorMatrix active-vs-inactive & multi-display compositing shifts
            // while keeping the exact clean translucent look of the secondary display).
            shape
                .fill(
                    LinearGradient(
                        stops: isDark
                            ? [
                                .init(color: Color(white: 0.165), location: 0.0),
                                .init(color: Color(white: 0.125), location: 1.0),
                            ]
                            : [
                                .init(color: Color.white, location: 0.0),
                                .init(color: Color(white: 0.99), location: 1.0),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .allowsHitTesting(false)

            // 2. Soft tinted card gradient
            LinearGradient(
                colors: [
                    gradient[0].opacity(isDark ? 0.24 : 0.12),
                    gradient[1].opacity(isHovering ? (isDark ? 0.36 : 0.22) : (isDark ? 0.28 : 0.16)),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
            .allowsHitTesting(false)

            // 3. Subtle diagonal specular catch-light (zero backdrop dependency)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.055 : 0.36), location: 0.0),
                    .init(color: .white.opacity(isDark ? 0.015 : 0.10), location: 0.28),
                    .init(color: .clear, location: 0.56),
                    .init(color: .white.opacity(isDark ? 0.025 : 0.14), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .clipShape(shape)
            .allowsHitTesting(false)

            // 4. Razor-sharp foreground content
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Group {
                        if showsDate {
                            VStack(spacing: 1) {
                                Text("今日").font(.system(size: 9, weight: .medium))
                                Text("\(Calendar.current.component(.day, from: .now))")
                                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                            }
                        } else {
                            Image(systemName: icon)
                                .font(.system(size: 25, weight: .medium))
                        }
                    }
                    .foregroundStyle(gradient[0])
                    .frame(width: 46, height: 46)
                    .background(
                        isDark ? Color(white: 0.18).opacity(0.68) : Color.white.opacity(0.76),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
                    Spacer()
                    if let coverURL {
                        CachedAsyncImage(url: coverURL)
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .rotationEffect(.degrees(isHovering && !reduceMotion ? 0 : 7))
                            .shadow(color: .black.opacity(0.14), radius: 6, y: 3)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: showsDate ? "calendar" : icon)
                            .font(.system(size: 64, weight: .ultraLight))
                            .foregroundStyle(gradient[1].opacity(isHovering ? 0.24 : 0.14))
                            .rotationEffect(.degrees(isHovering && !reduceMotion ? -8 : 0))
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: 12)
                HStack(alignment: .bottom, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary.opacity(isHovering ? 0.85 : 0.4))
                        .offset(x: isHovering && !reduceMotion ? 2 : 0,
                                y: isHovering && !reduceMotion ? -2 : 0)
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 166)
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .overlay(
            shape.strokeBorder(gradient[0].opacity(isHovering ? 0.26 : 0.12), lineWidth: 0.75)
        )
        .shadow(color: gradient[0].opacity(isHovering ? 0.14 : 0.04), radius: isHovering ? 12 : 4, y: 4)
        .offset(y: isHovering && !reduceMotion ? -3 : 0)
        .contentShape(shape)
        .onUnoccludedHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: isHovering)
    }
}

/// Card body without its own Button wrapper (for use inside NavigationLink).
struct ClassicCoverCardBody: View {
    let coverURL: URL?
    let title: String
    var subtitle: String?
    var playCount: Int = 0
    var size: CGFloat = ClassicTheme.Layout.cardSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                CachedAsyncImage(url: coverURL)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: ClassicTheme.Radius.standard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: ClassicTheme.Radius.standard, style: .continuous)
                            .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
                    )
                if playCount > 0 {
                    ClassicPlayCountBadge(count: playCount)
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: size, height: size)

            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.primary)
                .frame(maxWidth: size, alignment: .leading)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: size, alignment: .leading)
            }
        }
        .frame(width: size, alignment: .leading)
        .contentShape(Rectangle())
    }
}
