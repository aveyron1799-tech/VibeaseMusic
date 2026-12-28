import AppKit
import SwiftUI

struct MainWindow: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings
    @Environment(ToastCenter.self) private var toasts

    @AppStorage("washi.sidebarWidth") private var storedSidebarWidth: Double = Double(Theme.Layout.sidebarWidth)
    @State private var isSidebarVisible = true
    @State private var liveSidebarDragWidth: CGFloat?
    @State private var selection: SidebarItem = .home
    @State private var path = NavigationPath()
    @State private var showLogin = false
    @State private var loginActionID = UUID()
    @State private var searchText = ""
    @State private var searchSuggestions: [SearchSuggestion] = []
    @State private var searchFocused = false
    @State private var selectedSuggestion = -1
    @State private var homeScrollRequest = 0
    @State private var observedWindowTitle = ""
    @State private var isFullScreen = false
    @State private var measuredNavOriginX: CGFloat = 92

    private let minSidebarWidth: CGFloat = 200
    private let maxSidebarWidth: CGFloat = 280
    private let headerHeight: CGFloat = 52

    private var committedSidebarWidth: CGFloat {
        min(max(CGFloat(storedSidebarWidth), minSidebarWidth), maxSidebarWidth)
    }

    private var effectiveSidebarWidth: CGFloat {
        let raw = liveSidebarDragWidth ?? committedSidebarWidth
        return min(max(raw, minSidebarWidth), maxSidebarWidth)
    }

    private var isResizingSidebar: Bool {
        liveSidebarDragWidth != nil
    }

    private var sidebarLeadingInset: CGFloat {
        isSidebarVisible ? effectiveSidebarWidth : 0
    }

    private var displayedHeaderTitle: String {
        if !path.isEmpty, !observedWindowTitle.isEmpty, observedWindowTitle != "VibeaseMusic" {
            return observedWindowTitle
        }
        switch selection {
        case .home: return String(localized: "推荐")
        case .explore: return String(localized: "精选")
        case .fm: return String(localized: "漫游")
        case .likedSongs: return String(localized: "我喜欢的音乐")
        case .daily: return String(localized: "每日推荐")
        case .recents: return String(localized: "最近播放")
        case .collections: return String(localized: "我的收藏")
        case .cloud: return String(localized: "音乐云盘")
        case .playlist(let id):
            if let name = account.userPlaylists.first(where: { $0.id == id })?.name {
                return name
            }
            if !observedWindowTitle.isEmpty, observedWindowTitle != "VibeaseMusic" {
                return observedWindowTitle
            }
            return String(localized: "歌单")
        }
    }

    private var showsToolbarHeaderTitle: Bool {
        if !path.isEmpty { return true }
        switch selection {
        case .home, .explore, .daily, .recents, .collections, .cloud:
            // These root pages already display a large editorial masthead or greeting.
            return false
        case .fm, .likedSongs, .playlist:
            return true
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Full-bleed paper canvas (Equatable-isolated so sidebar toggles never
            // re-evaluate Home shelves / track lists synchronously on Frame 0).
            WashiDetailColumn(
                selection: $selection,
                path: $path,
                showLogin: $showLogin,
                searchFocused: $searchFocused,
                sessionVersion: account.sessionVersion,
                homeScrollRequest: homeScrollRequest,
                likedSongsPlaylistID: account.likedSongsPlaylist?.id
            )
            .equatable()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { PaperBackground().ignoresSafeArea() }
            .playerChrome()
            .environment(\.washiSidebarLeadingInset, sidebarLeadingInset)
            .environment(\.washiSidebarResizing, isResizingSidebar)

            // Subtle top paper wash over scrolled detail content
            if !player.showNowPlaying && selection != .fm {
                LinearGradient(
                    stops: [
                        .init(color: Theme.paper.opacity(0.90), location: 0.0),
                        .init(color: Theme.paper.opacity(0.48), location: 0.68),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: headerHeight)
                .padding(.leading, sidebarLeadingInset)
                .frame(maxWidth: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
                .animation(.spring(response: 0.26, dampingFraction: 0.90), value: isSidebarVisible)
            }

            let showSidebar = isSidebarVisible && !player.showNowPlaying
            sidebarContainer
                .ignoresSafeArea(.container, edges: .top)
                .offset(x: isSidebarVisible ? 0 : -(effectiveSidebarWidth + 2))
                .opacity(player.showNowPlaying ? 0 : 1)
                .allowsHitTesting(showSidebar)
                .accessibilityHidden(!showSidebar)
                .animation(.spring(response: 0.26, dampingFraction: 0.90), value: isSidebarVisible)
                .simultaneousGesture(TapGesture().onEnded {
                    if searchFocused { searchFocused = false }
                })
        }
        .toolbar {
            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .navigation) {
                    toolbarLeadingCluster
                }
                .sharedBackgroundVisibility(.hidden)

                ToolbarSpacer(.flexible)

                ToolbarItem(placement: .primaryAction) {
                    toolbarSearchField
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .navigation) {
                    toolbarLeadingCluster
                }
                ToolbarItem(placement: .automatic) {
                    Spacer()
                }
                ToolbarItem(placement: .primaryAction) {
                    toolbarSearchField
                }
            }
        }
        .toolbar(removing: .title)
        // Immersive now-playing page: hide the whole window toolbar
        // (sidebar toggle, navigation title, search field).
        .toolbar(player.showNowPlaying ? .hidden : .automatic, for: .windowToolbar)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(WindowAccessor(
            onTitleChange: { newTitle in
                if observedWindowTitle != newTitle {
                    observedWindowTitle = newTitle
                }
            },
            onFullScreenChange: { fullScreen in
                if isFullScreen != fullScreen {
                    isFullScreen = fullScreen
                }
            },
            onNavOriginXChange: { originX in
                if abs(measuredNavOriginX - originX) > 0.5 {
                    measuredNavOriginX = originX
                }
            },
            onWindow: { window in
                // Let the paper run up under the title bar instead of a grey strip.
                let background = Theme.windowBackground
                if window.backgroundColor !== background {
                    window.backgroundColor = background
                }
                if !window.titlebarAppearsTransparent {
                    window.titlebarAppearsTransparent = true
                }
                if window.titleVisibility != .hidden {
                    window.titleVisibility = .hidden
                }
                if window.titlebarSeparatorStyle != .none {
                    window.titlebarSeparatorStyle = .none
                }
            }
        ))
        .background {
            Group {
                Button("") { toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                Button("") {
                    if !path.isEmpty { path.removeLast() }
                }
                .keyboardShortcut("[", modifiers: .command)
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .topTrailing) {
            if !searchSuggestions.isEmpty && !player.showNowPlaying {
                searchSuggestionsPanel
                    .padding(.top, 4)
                    .padding(.trailing, 24)
                    .transition(.opacity)
            }
        }
        .task(id: searchText) {
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else {
                searchSuggestions = []
                return
            }
            searchSuggestions = [.query(query)]
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, searchFocused else { return }
            let result = try? await NeteaseAPI.searchSuggest(query)
            guard !Task.isCancelled, searchFocused else { return }
            var loaded = (result?.songs ?? []).prefix(3).map(SearchSuggestion.song)
                + (result?.artists ?? []).prefix(3).map(SearchSuggestion.artist)
                + (result?.albums ?? []).prefix(2).map(SearchSuggestion.album)
            if loaded.isEmpty {
                async let songs = try? NeteaseAPI.search(query, type: .songs, limit: 3)
                async let artists = try? NeteaseAPI.search(query, type: .artists, limit: 3)
                async let albums = try? NeteaseAPI.search(query, type: .albums, limit: 2)
                loaded = (await songs?.songs ?? []).map(SearchSuggestion.song)
                    + (await artists?.artists ?? []).map(SearchSuggestion.artist)
                    + (await albums?.albums ?? []).map(SearchSuggestion.album)
            }
            guard !Task.isCancelled, searchFocused else { return }
            searchSuggestions = [.query(query)] + loaded
            selectedSuggestion = -1
        }
        .onChange(of: searchFocused) {
            if !searchFocused { searchSuggestions = [] }
        }
        .onChange(of: selection) {
            searchSuggestions = []
        }
        .task {
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
            await account.bootstrap()
        }
        .onChange(of: settings.showDesktopLyrics) {
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
        }
        .sheet(isPresented: $showLogin) {
            LoginSheet()
        }
        .overlay {
            if player.showNowPlaying {
                NowPlayingView(isFullScreen: isFullScreen) { destination in
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        player.showNowPlaying = false
                        path.append(destination)
                    }
                }
                .ignoresSafeArea()
                .transition(.asymmetric(
                    insertion: .move(edge: .bottom).combined(with: .opacity),
                    removal: .opacity.combined(with: .scale(scale: 0.98))
                ))
            }
        }
        .overlay(alignment: .top) {
            if let toast = toasts.current {
                ToastView(toast: toast)
                    .transition(.asymmetric(
                        insertion: .offset(y: -14).combined(with: .opacity),
                        removal: .opacity.combined(with: .scale(scale: 0.96))
                    ))
                    .padding(.top, 12)
            }
        }
        .environment(\.openLogin, OpenLoginAction(id: loginActionID) { showLogin = true })
        .animation(AppAnimation.smooth, value: player.showNowPlaying)
        .animation(.spring(duration: 0.3), value: toasts.current)
    }

    // MARK: - Sidebar & Resize Handle

    private var sidebarContainer: some View {
        ZStack(alignment: .trailing) {
            SidebarView(selection: $selection, showLogin: $showLogin) {
                selection = .home
                path = NavigationPath()
                homeScrollRequest += 1
            }
            .equatable()
            .frame(width: effectiveSidebarWidth)

            WashiSidebarResizeHandle(
                currentWidth: effectiveSidebarWidth,
                minWidth: minSidebarWidth,
                maxWidth: maxSidebarWidth,
                onChange: { width in
                    if liveSidebarDragWidth != width {
                        liveSidebarDragWidth = width
                    }
                },
                onEnd: { finalWidth in
                    storedSidebarWidth = Double(finalWidth)
                    liveSidebarDragWidth = nil
                }
            )
            .offset(x: 3)
        }
    }

    private func toggleSidebar() {
        isSidebarVisible.toggle()
    }

    // MARK: - Toolbar Controls

    private var toolbarLeadingCluster: some View {
        let fallbackOriginX: CGFloat = isFullScreen ? 16 : 92
        let navOriginX = measuredNavOriginX > 0 ? measuredNavOriginX : fallbackOriginX
        let toggleWidth: CGFloat = 30
        let rightInnerMargin: CGFloat = 10
        let expandedLeadingPad = max(
            0,
            committedSidebarWidth - rightInnerMargin - toggleWidth - navOriginX
        )
        let dragDelta = isSidebarVisible ? (effectiveSidebarWidth - committedSidebarWidth) : 0

        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                if isSidebarVisible {
                    Color.clear
                        .frame(width: expandedLeadingPad, height: 1)

                    SidebarToggleButton(isCollapsed: false, action: toggleSidebar)

                    Color.clear
                        .frame(width: rightInnerMargin + 22, height: 1)
                } else {
                    SidebarToggleButton(isCollapsed: true, action: toggleSidebar)
                        .padding(.trailing, 8)
                }

                if !path.isEmpty {
                    WashiBackButton {
                        path.removeLast()
                    }
                    .padding(.trailing, 8)
                }

                if showsToolbarHeaderTitle {
                    Text(displayedHeaderTitle)
                        .font(.serif(15, .semibold))
                        .foregroundStyle(Theme.ink.opacity(0.85))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .offset(x: dragDelta)

            if isSidebarVisible {
                Color.clear
                    .frame(width: max(0, maxSidebarWidth - committedSidebarWidth), height: 1)
            }
        }
        .transaction { $0.animation = nil }
    }

    private var toolbarSearchField: some View {
        SearchFieldView(
            text: $searchText,
            isFocused: $searchFocused,
            selectedSuggestion: $selectedSuggestion,
            suggestions: searchSuggestions,
            onSubmit: {
                searchSuggestions = []
                searchFocused = false
                path.append(Destination.search($0))
            },
            onSelect: selectSearchSuggestion
        )
    }

    // MARK: - Search suggestions panel

    private var searchSuggestionsPanel: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(searchSuggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    selectSearchSuggestion(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: suggestion.icon)
                            .font(.system(size: 11))
                            .frame(width: 18)
                            .foregroundStyle(index == selectedSuggestion ? Theme.accent : Theme.ink.opacity(0.45))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.title).lineLimit(1)
                            Text(suggestion.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(index == selectedSuggestion ? Theme.wash : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .frame(width: 240)
        .compatGlass(in: RoundedRectangle(cornerRadius: Theme.Radius.large, style: .continuous))
    }

    private func selectSearchSuggestion(_ suggestion: SearchSuggestion) {
        searchFocused = false
        searchSuggestions = []
        switch suggestion {
        case .query(let query): path.append(Destination.search(query))
        case .song(let track): player.playTrack(track)
        case .artist(let artist): path.append(Destination.artist(artist.id))
        case .album(let album): path.append(Destination.album(album.id))
        }
    }
}

// MARK: - Equatable Detail Column (Prevents Sidebar Toggle Re-evaluation Hitch)

private struct WashiDetailColumn: View, Equatable {
    nonisolated static func == (lhs: WashiDetailColumn, rhs: WashiDetailColumn) -> Bool {
        MainActor.assumeIsolated {
            lhs.selection == rhs.selection
                && lhs.path == rhs.path
                && lhs.showLogin == rhs.showLogin
                && lhs.searchFocused == rhs.searchFocused
                && lhs.sessionVersion == rhs.sessionVersion
                && lhs.homeScrollRequest == rhs.homeScrollRequest
                && lhs.likedSongsPlaylistID == rhs.likedSongsPlaylistID
        }
    }

    @Binding var selection: SidebarItem
    @Binding var path: NavigationPath
    @Binding var showLogin: Bool
    @Binding var searchFocused: Bool
    let sessionVersion: Int
    let homeScrollRequest: Int
    let likedSongsPlaylistID: Int?

    var body: some View {
        NavigationStack(path: $path) {
            rootView
                .id(sessionVersion)
                .navigationBarBackButtonHidden(true)
                .washiSidebarContentInset()
                .playerContentInset()
                .appDestinations()
        }
        .onChange(of: selection) {
            path = NavigationPath()
        }
        .onChange(of: sessionVersion) {
            path = NavigationPath()
            selection = .home
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded {
            if searchFocused { searchFocused = false }
        })
    }

    @ViewBuilder
    private var rootView: some View {
        switch selection {
        case .home:
            HomeView(scrollToTopRequest: homeScrollRequest)
        case .explore:
            ExploreView()
        case .fm:
            FMView()
        case .likedSongs:
            if let id = likedSongsPlaylistID {
                PlaylistDetailView(playlistID: id, isLikedList: true)
                    .id(id)
            } else {
                loginPrompt
            }
        case .daily:
            DailySongsView()
        case .recents:
            RecentsView()
        case .collections:
            CollectionsView()
        case .cloud:
            CloudView()
        case .playlist(let id):
            PlaylistDetailView(playlistID: id)
                .id(id)
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: 18) {
            ZStack {
                Enso(lineWidth: 5, color: Theme.ink.opacity(0.6))
                    .frame(width: 92, height: 92)
                SealStamp(text: "心", size: 30)
                    .rotationEffect(.degrees(-5))
            }
            Text("登录后查看你喜欢的音乐")
                .font(.serif(17, .bold))
                .foregroundStyle(Theme.ink)
            Button("登录") { showLogin = true }
                .buttonStyle(.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Search field

enum SearchSuggestion: Identifiable {
    case query(String), song(Track), artist(ArtistSummary), album(AlbumSummary)

    var id: String {
        switch self {
        case .query(let query): return "query-\(query)"
        case .song(let track): return "song-\(track.id)"
        case .artist(let artist): return "artist-\(artist.id)"
        case .album(let album): return "album-\(album.id)"
        }
    }
    var title: String {
        switch self {
        case .query(let query): return "搜索“\(query)”"
        case .song(let track): return track.name
        case .artist(let artist): return artist.name
        case .album(let album): return album.name
        }
    }
    var subtitle: String {
        switch self {
        case .query: return "查看全部结果"
        case .song(let track): return "歌曲 · \(track.artistNames)"
        case .artist: return "歌手"
        case .album(let album): return "专辑 · \(album.artistName)"
        }
    }
    var icon: String {
        switch self {
        case .query: return "magnifyingglass"
        case .song: return "music.note"
        case .artist: return "person.fill"
        case .album: return "square.stack.fill"
        }
    }
}

struct SearchFieldView: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var selectedSuggestion: Int
    let suggestions: [SearchSuggestion]
    let onSubmit: (String) -> Void
    let onSelect: (SearchSuggestion) -> Void

    @State private var placeholder = "搜索音乐、歌手、专辑"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
                .frame(width: 190)
                .onKeyPress(.downArrow) {
                    guard isFocused, !suggestions.isEmpty else { return .ignored }
                    selectedSuggestion = min(selectedSuggestion + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    guard isFocused, !suggestions.isEmpty else { return .ignored }
                    selectedSuggestion = max(selectedSuggestion - 1, 0)
                    return .handled
                }
                .onKeyPress(.escape) {
                    isFocused = false
                    return .handled
                }
                .onSubmit {
                    if isFocused, suggestions.indices.contains(selectedSuggestion) {
                        onSelect(suggestions[selectedSuggestion])
                        return
                    }
                    let query = text.trimmingCharacters(in: .whitespaces)
                    let effective = query.isEmpty ? placeholderQuery : query
                    guard !effective.isEmpty else { return }
                    onSubmit(effective)
                    isFocused = false
                    focused = false
                }
                .onChange(of: focused) { isFocused = focused }
                .onChange(of: text) { if focused { isFocused = true } }
                .onChange(of: isFocused) { if !isFocused { focused = false } }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.ink.opacity(0.38))
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(Theme.sheet.opacity(focused ? 1 : 0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(focused ? Theme.ink.opacity(0.35) : Theme.hairline, lineWidth: 0.75))
        .overlay(alignment: .bottom) {
            // A thin vermilion brush line paints under the field while typing.
            PaintedBrush(painted: focused, color: Theme.accent.opacity(0.7))
                .frame(height: 2.5)
                .padding(.horizontal, 16)
                .offset(y: 1)
        }
        .animation(AppAnimation.quick, value: focused)
        .padding(.trailing, 16)
        .task {
            if let keyword = try? await NeteaseAPI.searchDefaultKeyword(), !keyword.isEmpty {
                placeholder = keyword
                placeholderQuery = keyword
            }
        }
    }

    @State private var placeholderQuery = ""
}

// MARK: - Sidebar toggle & back button (pure ink on paper)

/// A bare ink glyph on the paper, with a faint wash on hover.
private struct SidebarToggleButton: View {
    let isCollapsed: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "sidebar.leading")
                .font(.system(size: 14, weight: .light))
                .foregroundStyle(Theme.ink.opacity(isHovering ? 0.9 : 0.6))
                .frame(width: 30, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                        .fill(isHovering ? Theme.wash : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
        .help(isCollapsed ? "显示边栏" : "隐藏边栏")
        .accessibilityLabel(isCollapsed ? "显示边栏" : "隐藏边栏")
    }
}

private struct WashiBackButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.ink.opacity(isHovering ? 0.95 : 0.65))
                .frame(width: 28, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.standard, style: .continuous)
                        .fill(isHovering ? Theme.wash : .clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .focusEffectDisabled()
        .onHover { isHovering = $0 }
        .animation(AppAnimation.quick, value: isHovering)
        .help("返回")
        .accessibilityLabel("返回")
    }
}

private struct WashiSidebarResizeHandle: View {
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    @State private var dragStartWidth: CGFloat?
    @State private var cursorPushed = false

    var body: some View {
        Color.clear
            .frame(width: 7)
            .contentShape(Rectangle())
            .onHover { hovering in
                if hovering, !cursorPushed {
                    NSCursor.resizeLeftRight.push()
                    cursorPushed = true
                } else if !hovering, cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .onDisappear {
                if cursorPushed {
                    NSCursor.pop()
                    cursorPushed = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = dragStartWidth ?? currentWidth
                        if dragStartWidth == nil { dragStartWidth = base }
                        let clamped = round(min(max(base + value.translation.width, minWidth), maxWidth))
                        onChange(clamped)
                    }
                    .onEnded { value in
                        let base = dragStartWidth ?? currentWidth
                        let clamped = round(min(max(base + value.translation.width, minWidth), maxWidth))
                        dragStartWidth = nil
                        onEnd(clamped)
                    }
            )
    }
}

// MARK: - Toast

struct ToastView: View {
    let toast: Toast

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Theme.accent)
                .frame(width: 7, height: 7)
                .rotationEffect(.degrees(45))
            Text(toast.message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Theme.ink)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .compatGlass(in: RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous))
    }
}
