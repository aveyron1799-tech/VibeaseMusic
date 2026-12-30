// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

/// 我的收藏 — liked albums and followed artists.
struct ClassicCollectionsView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case albums = "专辑"
        case artists = "歌手"

        var id: String { rawValue }
    }

    @State private var tab: Tab = .albums
    @State private var isLoading = true

    @Environment(AccountStore.self) private var account

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                LiquidGlassSegmentedPicker(
                    selection: $tab,
                    options: Tab.allCases,
                    density: .standard,
                    useGlassTrack: true
                ) { tab in
                    String(localized: String.LocalizationValue(tab.rawValue))
                }
                .padding(.horizontal, ClassicTheme.Layout.contentInset)
                .padding(.top, 12)

                if isLoading, account.likedAlbums.isEmpty, account.likedArtists.isEmpty {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    switch tab {
                    case .albums:
                        if account.likedAlbums.isEmpty {
                            ClassicEmptyStateView(icon: "square.stack", title: "还没有收藏专辑")
                                .frame(minHeight: 300)
                        } else {
                            ClassicCardGrid {
                                ForEach(account.likedAlbums) { album in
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
                            .padding(.horizontal, ClassicTheme.Layout.contentInset)
                        }
                    case .artists:
                        if account.likedArtists.isEmpty {
                            ClassicEmptyStateView(icon: "music.microphone", title: "还没有关注歌手")
                                .frame(minHeight: 300)
                        } else {
                            ClassicCardGrid(minWidth: 140) {
                                ForEach(account.likedArtists) { artist in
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
                            .padding(.horizontal, ClassicTheme.Layout.contentInset)
                        }
                    }
                }
                Color.clear.frame(height: 8)
            }
        }
        .classicHoverScrollIndicators()
        .navigationTitle("我的收藏")
        .task(id: account.sessionVersion) {
            let version = account.sessionVersion
            isLoading = true
            guard account.isLoggedIn else { isLoading = false; return }
            await account.refreshSublists()
            guard !Task.isCancelled, version == account.sessionVersion else { return }
            isLoading = false
        }
    }
}
