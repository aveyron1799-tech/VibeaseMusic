import SwiftUI

struct OpenLoginAction: Equatable {
    static let empty = OpenLoginAction(id: UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) {}

    let id: UUID
    private let handler: () -> Void

    init(id: UUID, _ handler: @escaping () -> Void) {
        self.id = id
        self.handler = handler
    }

    func callAsFunction() {
        handler()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }
}

enum SidebarItem: Hashable {
    case home
    case explore
    case fm
    case likedSongs
    case daily
    case recents
    case collections
    case cloud
    case playlist(Int)
}

enum Destination: Hashable {
    case playlist(Int)
    case album(Int)
    case artist(Int)
    case artistAlbums(Int, String)
    case daily
    case toplists
    case search(String)
}

extension EnvironmentValues {
    @Entry var openLogin = OpenLoginAction.empty
    /// Leading safe-area inset reserved for the floating Clear Liquid Glass sidebar.
    @Entry var classicSidebarLeadingInset: CGFloat = 0
    /// Top safe-area inset reserved for the in-window full-screen top bar when the system toolbar is hidden.
    @Entry var classicTopBarInset: CGFloat = 0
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
    @Environment(\.classicTopBarInset) private var topBarInset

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
            .padding(.top, topBarInset + 12)
            .padding(.bottom, ClassicTheme.Layout.playerBarHeight + 20)
            .padding(.trailing, 16)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}

struct ClassicSidebarContentInsetModifier: ViewModifier {
    @Environment(\.classicSidebarLeadingInset) private var sidebarLeadingInset
    @Environment(\.classicTopBarInset) private var topBarInset
    @Environment(\.classicSidebarResizing) private var isResizing

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.leading, sidebarLeadingInset)
            .safeAreaPadding(.top, topBarInset)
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
