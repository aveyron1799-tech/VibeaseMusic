// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

struct ClassicAlbumDetailView: View {
    let albumID: Int

    @State private var album: AlbumDetail?
    @State private var tracks: [Track] = []
    @State private var otherAlbums: [AlbumSummary] = []
    @State private var isSubscribed = false
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var showFullDescription = false

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let album {
                    header(album)
                        .padding(.horizontal, ClassicTheme.Layout.contentInset)
                        .padding(.top, 16)

                    ForEach(discs, id: \.self) { disc in
                        if discs.count > 1 {
                            Text("Disc \(disc)")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, ClassicTheme.Layout.contentInset)
                                .padding(.top, 4)
                        }
                        ClassicTrackListView(
                            tracks: tracks.filter { ($0.disc ?? "01") == disc },
                            style: .albumTrack,
                            source: .album(albumID)
                        )
                        .padding(.horizontal, ClassicTheme.Layout.contentInset - 10)
                    }

                    footer(album)
                        .padding(.horizontal, ClassicTheme.Layout.contentInset)

                    if !otherAlbums.isEmpty {
                        ClassicShelf(title: "\(album.artist?.name ?? String(localized: "该歌手"))的其他专辑") {
                            ForEach(otherAlbums) { other in
                                NavigationLink(value: Destination.album(other.id)) {
                                    ClassicCoverCardBody(
                                        coverURL: other.picUrl?.resizedImageURL(384),
                                        title: other.name,
                                        subtitle: other.publishYear
                                    )
                                }
                                .buttonStyle(.classicInteractiveCard)
                            }
                        }
                    }
                } else if isLoading {
                    loadingHeader
                } else if let errorMessage {
                    ClassicErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                    .frame(minHeight: 400)
                }
                Color.clear.frame(height: 8)
            }
        }
        .classicHoverScrollIndicators()
        .navigationTitle(album?.name ?? String(localized: "专辑"))
        .task(id: albumID) {
            await load()
        }
    }

    private var discs: [String] {
        var seen = Set<String>()
        return tracks.map { $0.disc ?? "01" }.filter { seen.insert($0).inserted }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            let response = try await NeteaseAPI.album(id: albumID)
            album = response.album
            tracks = response.songs
            isLoading = false
            async let dynamicTask = try? NeteaseAPI.albumDynamic(id: albumID)
            async let albumsTask: NeteaseAPI.ArtistAlbumsResponse? = {
                guard let artistID = response.album.artist?.id else { return nil }
                return try? await NeteaseAPI.artistAlbums(id: artistID, limit: 12)
            }()
            if let dynamic = await dynamicTask {
                isSubscribed = dynamic.isSub ?? false
            }
            if let albums = await albumsTask {
                otherAlbums = albums.hotAlbums.filter { $0.id != albumID }
            }
        } catch {
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }

    private func header(_ album: AlbumDetail) -> some View {
        let isDark = colorScheme == .dark
        let coverShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return HStack(alignment: .bottom, spacing: 24) {
            CachedAsyncImage(url: album.picUrl?.resizedImageURL(512))
                .frame(width: 200, height: 200)
                .clipShape(coverShape)
                .overlay(
                    coverShape.strokeBorder(
                        LinearGradient(
                            colors: isDark
                                ? [.white.opacity(0.30), .white.opacity(0.08)]
                                : [.white.opacity(0.92), .black.opacity(0.08)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.75
                    )
                )
                .shadow(color: .black.opacity(isDark ? 0.34 : 0.16), radius: 18, y: 8)

            VStack(alignment: .leading, spacing: 8) {
                Text(album.subType?.isEmpty == false ? album.subType! : String(localized: "专辑"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Text(album.name)
                    .font(.title.weight(.bold))
                    .lineLimit(2)

                if let artist = album.artist {
                    NavigationLink(value: Destination.artist(artist.id)) {
                        HStack(spacing: 4) {
                            Text(artist.name)
                                .font(.system(size: 14, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.primary.opacity(0.86))
                    }
                    .buttonStyle(.plain)
                }

                Text("\(tracks.count) 首 · \(totalDuration) · \(Formatters.date(fromMS: album.publishTime))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)

                if let description = album.description, !description.isEmpty {
                    Button {
                        showFullDescription = true
                    } label: {
                        Text(description.replacingOccurrences(of: "\n", with: " "))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showFullDescription, arrowEdge: .bottom) {
                        ScrollView {
                            Text(description)
                                .font(.system(size: 13))
                                .padding(16)
                                .frame(width: 380, alignment: .leading)
                        }
                        .classicHoverScrollIndicators()
                        .frame(maxHeight: 400)
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 10) {
                    LiquidGlassCapsuleButton("播放", systemImage: "play.fill", role: .prominent) {
                        player.play(tracks: tracks, source: .album(albumID))
                    }

                    if account.isLoggedIn {
                        LiquidGlassCapsuleButton(
                            isSubscribed ? "已收藏" : "收藏",
                            systemImage: isSubscribed ? "checkmark" : "plus",
                            role: .secondary
                        ) {
                            toggleSubscribe()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 200)
    }

    private func footer(_ album: AlbumDetail) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("发行于 \(Formatters.date(fromMS: album.publishTime))")
            if let company = album.company, !company.isEmpty {
                Text(company)
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(.tertiary)
    }

    private var totalDuration: String {
        Formatters.longDuration(tracks.reduce(0) { $0 + $1.duration })
    }

    private func toggleSubscribe() {
        Task {
            do {
                try await NeteaseAPI.subscribeAlbum(id: albumID, subscribe: !isSubscribed)
                isSubscribed.toggle()
                ToastCenter.shared.show(isSubscribed ? String(localized: "已收藏专辑") : String(localized: "已取消收藏"))
            } catch {
                ToastCenter.shared.show(error.localizedDescription)
            }
        }
    }

    private var loadingHeader: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .bottom, spacing: 24) {
                ClassicSkeletonView(cornerRadius: ClassicTheme.Radius.large)
                    .frame(width: 200, height: 200)
                VStack(alignment: .leading, spacing: 10) {
                    ClassicSkeletonView(cornerRadius: 4).frame(width: 60, height: 12)
                    ClassicSkeletonView(cornerRadius: 4).frame(width: 260, height: 28)
                    ClassicSkeletonView(cornerRadius: 4).frame(width: 160, height: 12)
                    Spacer()
                    ClassicSkeletonView(cornerRadius: 16).frame(width: 110, height: 34)
                }
                .frame(height: 200)
            }
            ForEach(0..<8, id: \.self) { _ in
                HStack(spacing: 12) {
                    ClassicSkeletonView(cornerRadius: 4).frame(width: 28, height: 12)
                    VStack(alignment: .leading, spacing: 6) {
                        ClassicSkeletonView(cornerRadius: 4).frame(width: 200, height: 12)
                        ClassicSkeletonView(cornerRadius: 4).frame(width: 110, height: 10)
                    }
                    Spacer()
                }
                .padding(.vertical, 4)
            }
        }
        .padding(ClassicTheme.Layout.contentInset)
    }
}
