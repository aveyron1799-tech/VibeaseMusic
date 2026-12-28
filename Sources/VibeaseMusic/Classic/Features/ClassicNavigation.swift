// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

extension EnvironmentValues {
    /// Leading safe-area inset reserved for the floating Clear Liquid Glass sidebar.
    @Entry var classicSidebarLeadingInset: CGFloat = 0
    /// True while the user is actively dragging the sidebar resize handle (disables spring lag).
    @Entry var classicSidebarResizing: Bool = false
}

/// Preference allowing full-bleed dark-hero pages (e.g. Artist Detail, Personal FM)
/// to suppress the light-mode top fog fade in `ClassicMainWindow`.
struct ClassicSuppressTopFadeKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

struct ClassicPlayerChromeModifier: ViewModifier {
    @Environment(PlayerService.self) private var player

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                ClassicPlayerBar()
            }
            .overlay(alignment: .trailing) {
                rightPanel
            }
            .animation(ClassicAnimation.standard, value: player.activePanel)
    }

    @ViewBuilder
    private var rightPanel: some View {
        if let panel = player.activePanel {
            Group {
                switch panel {
                case .lyrics:
                    ClassicLyricsPanel()
                case .queue:
                    ClassicQueuePanel()
                }
            }
            .padding(.top, 12)
            .padding(.bottom, ClassicTheme.Layout.playerBarHeight + 20)
            .padding(.trailing, 16)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}

struct ClassicSidebarContentInsetModifier: ViewModifier {
    @Environment(\.classicSidebarLeadingInset) private var sidebarLeadingInset
    @Environment(\.classicSidebarResizing) private var isResizing

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.leading, sidebarLeadingInset)
            .animation(isResizing ? nil : .spring(response: 0.26, dampingFraction: 0.90), value: sidebarLeadingInset)
    }
}

/// Registers all shared navigation destinations on a stack.
struct ClassicDestinationsModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: Destination.self) { destination in
            Group {
                switch destination {
                case .playlist(let id):
                    ClassicPlaylistDetailView(playlistID: id)
                case .album(let id):
                    ClassicAlbumDetailView(albumID: id)
                case .artist(let id):
                    ClassicArtistDetailView(artistID: id)
                case .artistAlbums(let id, let name):
                    ClassicArtistAlbumsView(artistID: id, artistName: name)
                case .daily:
                    ClassicDailySongsView()
                case .toplists:
                    ClassicToplistsView()
                case .search(let query):
                    ClassicSearchView(query: query)
                }
            }
            .navigationBarBackButtonHidden(true)
            .classicSidebarContentInset()
            .classicPlayerContentInset()
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

extension View {
    func classicPlayerChrome() -> some View {
        modifier(ClassicPlayerChromeModifier())
    }

    func classicSidebarContentInset() -> some View {
        modifier(ClassicSidebarContentInsetModifier())
    }

    func classicPlayerContentInset() -> some View {
        safeAreaPadding(.bottom, ClassicTheme.Layout.playerBarHeight + 10)
    }

    func classicAppDestinations() -> some View {
        modifier(ClassicDestinationsModifier())
    }
}
