import SwiftUI

@MainActor
@Observable
final class SearchViewModel {
    enum Tab: String, CaseIterable, Identifiable {
        case all = "综合"
        case songs = "单曲"
        case artists = "歌手"
        case albums = "专辑"
        case playlists = "歌单"

        var id: String { rawValue }
    }

    let query: String
    var tab: Tab = .all
    var songs: [Track] = []
    var artists: [ArtistSummary] = []
    var albums: [AlbumSummary] = []
    var playlists: [PlaylistSummary] = []
    var isLoading = false
    var loadedTabs: Set<Tab> = []
    var errorMessage: String?

    init(query: String) {
        self.query = query
    }

    func load(tab: Tab) async {
        guard !loadedTabs.contains(tab) else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            switch tab {
            case .all:
                async let songsTask = fetchSearch(type: .songs, limit: 12)
                async let artistsTask = fetchSearch(type: .artists, limit: 10)
                async let albumsTask = fetchSearch(type: .albums, limit: 10)
                async let playlistsTask = fetchSearch(type: .playlists, limit: 10)

                let results = await (songsTask, artistsTask, albumsTask, playlistsTask)
                var hasSuccessfulRequest = false
                var firstError: Error?

                switch results.0 {
                case .success(let result):
                    songs = result.songs ?? []
                    hasSuccessfulRequest = true
                case .failure(let error):
                    firstError = error
                }
                switch results.1 {
                case .success(let result):
                    artists = result.artists ?? []
                    hasSuccessfulRequest = true
                case .failure(let error):
                    firstError = firstError ?? error
                }
                switch results.2 {
                case .success(let result):
                    albums = result.albums ?? []
                    hasSuccessfulRequest = true
                case .failure(let error):
                    firstError = firstError ?? error
                }
                switch results.3 {
                case .success(let result):
                    playlists = result.playlists ?? []
                    hasSuccessfulRequest = true
                case .failure(let error):
                    firstError = firstError ?? error
                }

                if !hasSuccessfulRequest {
                    throw firstError ?? NeteaseAPIError.decoding("search")
                }
            case .songs:
                songs = try await NeteaseAPI.search(query, type: .songs, limit: 100).songs ?? []
            case .artists:
                artists = try await NeteaseAPI.search(query, type: .artists, limit: 50).artists ?? []
            case .albums:
                albums = try await NeteaseAPI.search(query, type: .albums, limit: 50).albums ?? []
            case .playlists:
                playlists = try await NeteaseAPI.search(query, type: .playlists, limit: 50).playlists ?? []
            }
            guard !Task.isCancelled else { return }
            loadedTabs.insert(tab)
        } catch {
            if !Task.isCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }

    func reloadCurrentTab() async {
        loadedTabs.remove(tab)
        await load(tab: tab)
    }

    private func fetchSearch(
        type: NeteaseAPI.SearchType, limit: Int
    ) async -> Result<NeteaseAPI.SearchResult, Error> {
        do {
            return .success(try await NeteaseAPI.search(query, type: type, limit: limit))
        } catch {
            return .failure(error)
        }
    }
}

struct ClassicSearchView: View {
    let query: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var model: SearchViewModel
    @Environment(PlayerService.self) private var player

    init(query: String) {
        self.query = query
        _model = State(initialValue: SearchViewModel(query: query))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 4) {
                    ForEach(SearchViewModel.Tab.allCases) { tab in
                        tabButton(tab)
                    }
                }
                .padding(5)
                .classicCompatGlass(interactive: true, in: Capsule())
                .accessibilityElement(children: .contain)
                .accessibilityLabel("搜索分类")
                .padding(.horizontal, ClassicTheme.Layout.contentInset)
                .padding(.top, 16)

                if model.isLoading, currentEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let errorMessage = model.errorMessage, currentEmpty {
                    ClassicErrorStateView(message: errorMessage) {
                        Task { await model.reloadCurrentTab() }
                    }
                    .frame(minHeight: 300)
                } else {
                    tabContent
                }
                Color.clear.frame(height: 8)
            }
        }
        .classicHoverScrollIndicators()
        .navigationTitle(String(localized: "搜索：\(query)"))
        .task(id: model.tab) {
            await model.load(tab: model.tab)
        }
    }

    @ViewBuilder
    private func tabButton(_ tab: SearchViewModel.Tab) -> some View {
        let isSelected = model.tab == tab
        let selectedColor: Color = colorScheme == .dark ? ClassicTheme.accent : ClassicTheme.accentDeep
        Button {
            model.tab = tab
        } label: {
            Text(LocalizedStringKey(tab.rawValue))
                .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? selectedColor : Color.primary)
                .padding(.horizontal, 14)
                .frame(minWidth: 60)
                .frame(height: 32)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(ClassicTheme.accent.opacity(0.13))
                            .overlay(Capsule().strokeBorder(ClassicTheme.accent.opacity(0.2), lineWidth: 0.5))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var currentEmpty: Bool {
        switch model.tab {
        case .all:
            return model.songs.isEmpty && model.artists.isEmpty
                && model.albums.isEmpty && model.playlists.isEmpty
        case .songs: return model.songs.isEmpty
        case .artists: return model.artists.isEmpty
        case .albums: return model.albums.isEmpty
        case .playlists: return model.playlists.isEmpty
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.tab {
        case .all:
            if !model.songs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ClassicSectionHeader(title: "单曲") {
                        model.tab = .songs
                    }
                    .padding(.horizontal, ClassicTheme.Layout.contentInset)
                    ClassicTrackListView(tracks: Array(model.songs.prefix(6)))
                        .padding(.horizontal, ClassicTheme.Layout.contentInset - 10)
                }
            }
            if !model.artists.isEmpty {
                ClassicShelf(title: "歌手", seeAll: { model.tab = .artists }) {
                    artistCards(model.artists.prefix(8))
                }
            }
            if !model.albums.isEmpty {
                ClassicShelf(title: "专辑", seeAll: { model.tab = .albums }) {
                    albumCards(model.albums.prefix(8))
                }
            }
            if !model.playlists.isEmpty {
                ClassicShelf(title: "歌单", seeAll: { model.tab = .playlists }) {
                    playlistCards(model.playlists.prefix(8))
                }
            }
            if currentEmpty, !model.isLoading, model.loadedTabs.contains(.all) {
                ClassicEmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            }
        case .songs:
            if model.songs.isEmpty, !model.isLoading, model.loadedTabs.contains(.songs) {
                ClassicEmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            } else {
                ClassicTrackListView(tracks: model.songs)
                    .padding(.horizontal, ClassicTheme.Layout.contentInset - 10)
            }
        case .artists:
            if model.artists.isEmpty, !model.isLoading, model.loadedTabs.contains(.artists) {
                ClassicEmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            } else {
                ClassicCardGrid(minWidth: 140) {
                    artistCards(model.artists)
                }
                .padding(.horizontal, ClassicTheme.Layout.contentInset)
            }
        case .albums:
            if model.albums.isEmpty, !model.isLoading, model.loadedTabs.contains(.albums) {
                ClassicEmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            } else {
                ClassicCardGrid {
                    albumCards(model.albums)
                }
                .padding(.horizontal, ClassicTheme.Layout.contentInset)
            }
        case .playlists:
            if model.playlists.isEmpty, !model.isLoading, model.loadedTabs.contains(.playlists) {
                ClassicEmptyStateView(icon: "magnifyingglass", title: "没有找到相关结果")
                    .frame(minHeight: 300)
            } else {
                ClassicCardGrid {
                    playlistCards(model.playlists)
                }
                .padding(.horizontal, ClassicTheme.Layout.contentInset)
            }
        }
    }

    private func artistCards(_ items: some Collection<ArtistSummary>) -> some View {
        ForEach(Array(items)) { artist in
            NavigationLink(value: Destination.artist(artist.id)) {
                VStack(spacing: 10) {
                    CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                        .frame(width: 128, height: 128)
                        .clipShape(Circle())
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
    }

    private func albumCards(_ items: some Collection<AlbumSummary>) -> some View {
        ForEach(Array(items)) { album in
            NavigationLink(value: Destination.album(album.id)) {
                ClassicCoverCardBody(
                    coverURL: album.picUrl?.resizedImageURL(384),
                    title: album.name,
                    subtitle: album.artistName
                )
            }
            .buttonStyle(.classicInteractiveCard)
        }
    }

    private func playlistCards(_ items: some Collection<PlaylistSummary>) -> some View {
        ForEach(Array(items)) { playlist in
            NavigationLink(value: Destination.playlist(playlist.id)) {
                ClassicCoverCardBody(
                    coverURL: playlist.coverURL?.resizedImageURL(384),
                    title: playlist.name,
                    playCount: playlist.playCount
                )
            }
            .buttonStyle(.classicInteractiveCard)
        }
    }
}
