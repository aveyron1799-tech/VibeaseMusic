// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

struct ClassicArtistDetailView: View {
    let artistID: Int

    @State private var artist: ArtistSummary?
    @State private var hotSongs: [Track] = []
    @State private var albums: [AlbumSummary] = []
    @State private var epsAndSingles: [AlbumSummary] = []
    @State private var similar: [ArtistSummary] = []
    @State private var isFollowed = false
    @State private var showAllSongs = false
    @State private var showArtistInfo = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var heroPalette: ArtworkDiffusedPalette = .fallback

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let artist {
                    hero(artist)

                    featuredContent
                        .padding(.horizontal, ClassicTheme.Layout.contentInset)

                    if !albums.isEmpty {
                        ClassicShelf(title: "专辑", destination: .artistAlbums(artistID, artist.name)) {
                            ForEach(albums) { album in albumCard(album) }
                        }
                    }

                    if !epsAndSingles.isEmpty {
                        ClassicShelf(title: "EP 与单曲", destination: .artistAlbums(artistID, artist.name)) {
                            ForEach(epsAndSingles) { album in albumCard(album) }
                        }
                    }

                    if !similar.isEmpty {
                        ClassicShelf(title: "相似歌手") {
                            ForEach(similar.prefix(10)) { other in
                                NavigationLink(value: Destination.artist(other.id)) {
                                    VStack(spacing: 10) {
                                        CachedAsyncImage(url: other.picUrl?.resizedImageURL(256))
                                            .frame(width: 128, height: 128)
                                            .clipShape(Circle())
                                        Text(other.name)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 140)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.classicInteractiveCard)
                            }
                        }
                    }
                } else if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 400)
                } else if let errorMessage {
                    ClassicErrorStateView(message: errorMessage) { Task { await load() } }
                        .frame(minHeight: 400)
                }
                Color.clear.frame(height: 8)
            }
        }
        .classicHoverScrollIndicators()
        .preference(key: ClassicSuppressTopFadeKey.self, value: true)
        .navigationTitle(artist?.name ?? String(localized: "歌手"))
        .task(id: artistID) { await load() }
        .task(id: artist?.picUrl) { await loadHeroPalette() }
    }

    private func loadHeroPalette() async {
        guard let url = artist?.picUrl?.resizedImageURL(160) else {
            heroPalette = .fallback
            return
        }
        let key = url.absoluteString
        if let cached = ArtworkDiffusedPalette.cached(for: key) {
            withAnimation(.easeInOut(duration: 0.45)) { heroPalette = cached }
            return
        }
        if let image = await ImageCache.shared.image(for: url) {
            let extracted = await ArtworkDiffusedPalette.extractAsync(from: image, cacheKey: key)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.55)) { heroPalette = extracted }
        }
    }

    private var latestRelease: AlbumSummary? {
        (albums + epsAndSingles).max { $0.publishTime < $1.publishTime }
    }

    private var featuredContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            if showAllSongs {
                if let release = latestRelease {
                    latestReleaseBlock(release)
                }
                if !hotSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        hotSongsHeader
                        ClassicTrackListView(
                            tracks: Array(hotSongs.prefix(50)),
                            style: .compact,
                            source: .artist(artistID)
                        )
                        .padding(.horizontal, -10)
                    }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    // Wide layout: Latest Release + 2-column Top Songs (guaranteed >= 220pt per column)
                    HStack(alignment: .top, spacing: 30) {
                        if let release = latestRelease {
                            latestReleaseBlock(release)
                                .frame(width: 264, alignment: .leading)
                        }
                        if !hotSongs.isEmpty {
                            hotSongsPreview(twoColumns: true)
                                .frame(minWidth: 460, maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // Medium layout: Latest Release + spacious single-column Top Songs
                    HStack(alignment: .top, spacing: 26) {
                        if let release = latestRelease {
                            latestReleaseBlock(release)
                                .frame(width: 256, alignment: .leading)
                        }
                        if !hotSongs.isEmpty {
                            hotSongsPreview(twoColumns: false)
                                .frame(minWidth: 260, maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // Compact fallback: stacked cleanly
                    VStack(alignment: .leading, spacing: 24) {
                        if let release = latestRelease {
                            latestReleaseBlock(release)
                        }
                        if !hotSongs.isEmpty {
                            hotSongsPreview(twoColumns: false)
                        }
                    }
                }
            }
        }
    }

    private func latestReleaseBlock(_ release: AlbumSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("最新发行")
                .font(.system(size: 18, weight: .bold))
            NavigationLink(value: Destination.album(release.id)) {
                HStack(alignment: .top, spacing: 12) {
                    CachedAsyncImage(url: release.picUrl?.resizedImageURL(384))
                        .frame(width: 140, height: 140)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 5) {
                        Text(release.publishYear)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(release.name)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(3)
                        Text("\(release.size) 首歌曲")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.classicInteractiveCard)
        }
    }

    private var hotSongsHeader: some View {
        HStack {
            Text("歌曲排行")
                .font(.system(size: 18, weight: .bold))
            Spacer()
            if hotSongs.count > 6 {
                Button(showAllSongs ? "收起" : "查看全部") {
                    withAnimation(ClassicAnimation.standard) { showAllSongs.toggle() }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            }
        }
    }

    private func hotSongsPreview(twoColumns: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            hotSongsHeader
            if twoColumns {
                HStack(alignment: .top, spacing: 18) {
                    VStack(spacing: 4) {
                        ForEach(Array(hotSongs.prefix(3))) { track in topSongRow(track) }
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 4) {
                        ForEach(Array(hotSongs.dropFirst(3).prefix(3))) { track in topSongRow(track) }
                    }
                    .frame(maxWidth: .infinity)
                }
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(hotSongs.prefix(6))) { track in topSongRow(track) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func topSongRow(_ track: Track) -> some View {
        let isCurrent = player.currentTrack?.id == track.id
        let isDark = colorScheme == .dark
        let coverShape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        return HStack(spacing: 6) {
            Button {
                player.play(tracks: hotSongs, source: .artist(artistID), startAt: track)
            } label: {
                HStack(spacing: 10) {
                    CachedAsyncImage(url: track.album.picUrl?.resizedImageURL(96), animated: false)
                        .frame(width: 42, height: 42)
                        .clipShape(coverShape)
                        .overlay(
                            coverShape.strokeBorder(
                                .white.opacity(isDark ? 0.16 : 0.65),
                                lineWidth: 0.5
                            )
                        )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            if isCurrent {
                                ClassicPlayingIndicator(animating: player.isPlaying)
                            }
                            Text(track.name)
                                .font(.system(size: 12.5, weight: isCurrent ? .semibold : .medium))
                                .foregroundStyle(
                                    isCurrent
                                        ? (isDark ? Color.white.opacity(0.98) : Color.black.opacity(0.94))
                                        : .primary
                                )
                                .lineLimit(1)
                        }
                        Text(track.album.name)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                Button("播放") { player.play(tracks: hotSongs, source: .artist(artistID), startAt: track) }
                NavigationLink("查看专辑", value: Destination.album(track.album.id))
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 32)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .accessibilityLabel("更多选项")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(LiquidGlassRowBackdrop(cornerRadius: 9, isActive: isCurrent))
        .overlay(alignment: .bottom) { Rectangle().fill(.primary.opacity(0.06)).frame(height: 0.5) }
    }

    private func hero(_ artist: ArtistSummary) -> some View {
        let isDark = colorScheme == .dark

        return ZStack {
            // 1. Subtle blurred portrait + artwork-driven diffused Liquid Glass aurora
            CachedAsyncImage(url: artist.picUrl?.resizedImageURL(128), animated: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .blur(radius: 36)
                .scaleEffect(1.12)
                .opacity(0.50)
                .drawingGroup()

            DiffusedGlassGradientBackdrop(
                palette: heroPalette,
                cornerRadius: 0,
                meshOpacity: isDark ? 0.64 : 0.44,
                highlightOpacity: isDark ? 0.28 : 0.22,
                accentOpacity: isDark ? 0.34 : 0.26
            )

            LinearGradient(
                stops: [
                    .init(color: Color.black.opacity(0.32), location: 0.0),
                    .init(color: Color.black.opacity(0.22), location: 0.42),
                    .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.76), location: 0.80),
                    .init(color: Color(nsColor: .windowBackgroundColor), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 11) {
                CachedAsyncImage(url: artist.picUrl?.resizedImageURL(512))
                    .frame(width: 164, height: 164)
                    .clipShape(Circle())
                    .overlay(
                        Circle().strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.55), .white.opacity(0.10), .white.opacity(0.28)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.0
                        )
                    )
                    .shadow(color: .black.opacity(0.36), radius: 18, y: 8)
                Text(artist.name)
                    .font(.system(size: 34, weight: .bold))
                    .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                if !artist.alias.isEmpty {
                    Text(artist.alias.joined(separator: " / "))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.74))
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .lineLimit(1)
                }
                HStack(spacing: 16) {
                    LiquidGlassCircleButton(
                        systemName: "info",
                        iconSize: 15,
                        weight: .semibold,
                        diameter: 38,
                        tone: .crystal
                    ) {
                        showArtistInfo.toggle()
                    }
                    .help("简介")
                    .popover(isPresented: $showArtistInfo) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(artist.name).font(.headline)
                                Text("\(artist.musicSize) 首歌曲 · \(artist.albumSize) 张专辑")
                                    .foregroundStyle(.secondary)
                                if let description = artist.briefDesc, !description.isEmpty {
                                    Text(description).font(.subheadline)
                                }
                            }
                            .padding(18)
                            .frame(width: 300, alignment: .leading)
                        }
                        .classicHoverScrollIndicators()
                        .frame(maxHeight: 420)
                        .focusEffectDisabled()
                    }

                    LiquidGlassCircleButton(
                        systemName: "play.fill",
                        iconSize: 21,
                        weight: .bold,
                        diameter: 58,
                        iconOffset: CGSize(width: 2, height: 0),
                        tone: .crystal,
                        prominent: true,
                        disabled: hotSongs.isEmpty
                    ) {
                        player.play(tracks: hotSongs, source: .artist(artistID))
                    }
                    .accessibilityLabel("播放热门")
                    .help("播放热门")

                    if account.isLoggedIn {
                        LiquidGlassCircleButton(
                            systemName: isFollowed ? "checkmark" : "plus",
                            iconSize: 15,
                            weight: .semibold,
                            diameter: 38,
                            tone: .crystal
                        ) {
                            toggleFollow()
                        }
                        .accessibilityLabel(isFollowed ? "已关注" : "关注")
                        .help(isFollowed ? "已关注" : "关注")
                    } else {
                        Color.clear.frame(width: 38, height: 38)
                    }
                }
                .padding(.top, 5)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
        }
        .frame(height: 365)
        .clipped()
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let response = try await NeteaseAPI.artist(id: artistID)
            artist = response.artist
            hotSongs = response.hotSongs
            isFollowed = response.artist.followed
            isLoading = false

            async let albumsTask = try? NeteaseAPI.artistAlbums(id: artistID, limit: 60)
            let isLoggedIn = account.isLoggedIn
            async let similarTask: [ArtistSummary] = {
                guard isLoggedIn else { return [] }
                return (try? await NeteaseAPI.similarArtists(id: artistID)) ?? []
            }()

            if let result = await albumsTask {
                albums = result.hotAlbums.filter { $0.size > 1 }
                epsAndSingles = result.hotAlbums.filter { $0.size <= 1 }
            }
            similar = await similarTask
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func albumCard(_ album: AlbumSummary) -> some View {
        NavigationLink(value: Destination.album(album.id)) {
            ClassicCoverCardBody(coverURL: album.picUrl?.resizedImageURL(384), title: album.name, subtitle: album.publishYear)
        }
        .buttonStyle(.classicInteractiveCard)
    }

    private func toggleFollow() {
        Task {
            do {
                try await NeteaseAPI.subscribeArtist(id: artistID, subscribe: !isFollowed)
                isFollowed.toggle()
                ToastCenter.shared.show(isFollowed ? String(localized: "已关注歌手") : String(localized: "已取消关注"))
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }
}
