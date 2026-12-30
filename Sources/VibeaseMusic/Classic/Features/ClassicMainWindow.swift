// Classic theme: full-bleed detail canvas with a floating Clear Liquid Glass
// sidebar matching the menu bar player's optical design standard.
import AppKit
import SwiftUI

struct ClassicMainWindow: View {
    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(SettingsManager.self) private var settings
    @Environment(ToastCenter.self) private var toasts
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow

    @AppStorage("classic.sidebarWidth") private var storedSidebarWidth: Double = 224
    @State private var isSidebarVisible = true
    @State private var liveSidebarDragWidth: CGFloat?
    @State private var selection: SidebarItem = .home
    @State private var path = NavigationPath()
    @State private var showLogin = false
    @State private var loginActionID = UUID()
    @State private var searchText = ""
    @State private var searchSuggestions: [ClassicSearchSuggestion] = []
    @State private var searchFocused = false
    @State private var selectedSuggestion = -1
    @State private var homeScrollRequest = 0
    @State private var observedWindowTitle = ""
    @State private var isFullScreen = false
    @State private var measuredNavOriginX: CGFloat = 92
    @State private var suppressTopFade = false
    @State private var pageCoversToolbar = false

    private let sidebarOuterMargin: CGFloat = 10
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
        isSidebarVisible ? effectiveSidebarWidth + sidebarOuterMargin : 0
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

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Explicit canvas fill for the main window background.
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()

            // 1. Full-bleed detail canvas (Equatable-isolated so sidebar toggles never
            // re-evaluate Home shelves / track lists synchronously on Frame 0).
            ClassicDetailColumn(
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
            .classicPlayerChrome()
            .environment(\.classicSidebarLeadingInset, sidebarLeadingInset)
            .environment(\.classicTopBarInset, isFullScreen ? headerHeight : 0)
            .environment(\.classicSidebarResizing, isResizingSidebar)
            .onPreferenceChange(ClassicSuppressTopFadeKey.self) { suppressTopFade = $0 }

            // 2. Subtle top fade over scrolling detail content (non-interactive;
            // interactive header controls live in the window toolbar so AppKit
            // never intercepts clicks for titlebar dragging).
            if selection != .fm && !suppressTopFade {
                LinearGradient(
                    stops: [
                        .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.94), location: 0.0),
                        .init(color: Color(nsColor: .windowBackgroundColor).opacity(0.68), location: 0.62),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: headerHeight + 6)
                .padding(.leading, sidebarLeadingInset)
                .frame(maxWidth: .infinity, alignment: .top)
                .ignoresSafeArea(.container, edges: .top)
                .allowsHitTesting(false)
                .animation(.spring(response: 0.26, dampingFraction: 0.90), value: isSidebarVisible)
            }

            // 3. Floating Clear Liquid Glass sidebar:
            // Keep opacity at 1 while collapsed off-screen (x = -width-margin-2, shadow 0)
            // so CoreAnimation never evicts the ClearLiquidGlassBacking SDFLayer or mask
            // GPU textures, eliminating the Frame-1 expand pause and off-screen dead travel.
            let showSidebar = isSidebarVisible && !player.showNowPlaying
            floatingSidebarContainer
                .ignoresSafeArea(.container, edges: .top)
                .offset(x: isSidebarVisible ? 0 : -(effectiveSidebarWidth + sidebarOuterMargin + 2))
                .allowsHitTesting(showSidebar)
                .accessibilityHidden(!showSidebar)
                .animation(.spring(response: 0.26, dampingFraction: 0.90), value: isSidebarVisible)
                .simultaneousGesture(TapGesture().onEnded {
                    if searchFocused { searchFocused = false }
                })

            // 4. In-window top bar in full screen: macOS auto-hides NSToolbar in full screen
            // unless hosted inside the window's own view hierarchy. Rendering the exact same
            // controls in-window keeps sidebar toggle, back, title, and search always visible.
            if isFullScreen && !player.showNowPlaying {
                fullScreenTopBar
            }
        }
        // Host all top-bar interactive controls inside the real window toolbar so
        // they sit above NSTitlebarView and receive 100% of clicks, hovers & focus,
        // while empty space between items remains natively draggable.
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
        .toolbar((player.showNowPlaying && pageCoversToolbar) || isFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .task(id: player.showNowPlaying) {
            pageCoversToolbar = false
            guard player.showNowPlaying else { return }
            // The toolbar floats above the page, so it steps aside just as the
            // page's leading edge reaches it.
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { pageCoversToolbar = true }
        }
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
                if window.backgroundColor !== NSColor.windowBackgroundColor {
                    window.backgroundColor = .windowBackgroundColor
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
            // Keyboard shortcuts for sidebar toggle (⌃⌘S) and back navigation (⌘[)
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
                    .padding(.top, isFullScreen ? headerHeight + 4 : 4)
                    .padding(.trailing, 20)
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
            var loaded = (result?.songs ?? []).prefix(3).map(ClassicSearchSuggestion.song)
                + (result?.artists ?? []).prefix(3).map(ClassicSearchSuggestion.artist)
                + (result?.albums ?? []).prefix(2).map(ClassicSearchSuggestion.album)
            if loaded.isEmpty {
                async let songs = try? NeteaseAPI.search(query, type: .songs, limit: 3)
                async let artists = try? NeteaseAPI.search(query, type: .artists, limit: 3)
                async let albums = try? NeteaseAPI.search(query, type: .albums, limit: 2)
                loaded = (await songs?.songs ?? []).map(ClassicSearchSuggestion.song)
                    + (await artists?.artists ?? []).map(ClassicSearchSuggestion.artist)
                    + (await albums?.albums ?? []).map(ClassicSearchSuggestion.album)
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
            WindowManager.shared.openMainWindowAction = { openWindow(id: "main") }
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
            await account.bootstrap()
        }
        .onChange(of: settings.showDesktopLyrics) {
            DesktopLyricsController.shared.sync(with: settings.showDesktopLyrics)
        }
        .sheet(isPresented: $showLogin) {
            ClassicLoginSheet()
        }
        .overlay {
            RisingPage(isPresented: player.showNowPlaying, cornerRadius: isFullScreen ? 0 : 16) {
                ClassicNowPlayingView(isFullScreen: isFullScreen) { destination in
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        player.showNowPlaying = false
                        path.append(destination)
                    }
                }
                .environment(player)
                .environment(account)
                .environment(settings)
                .environment(toasts)
                .environment(\.openLogin, OpenLoginAction(id: loginActionID) { showLogin = true })
                .tint(.primary)
                .focusEffectDisabled()
            }
            .ignoresSafeArea()
        }
        .overlay(alignment: .top) {
            if let toast = toasts.current {
                ClassicToastView(toast: toast)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, isFullScreen && !player.showNowPlaying ? headerHeight + 12 : 12)
            }
        }
        .environment(\.openLogin, OpenLoginAction(id: loginActionID) { showLogin = true })
        .animation(.spring(duration: 0.3), value: toasts.current)
    }

    // MARK: - Floating Sidebar & Edge Resize Handle

    private var floatingSidebarContainer: some View {
        let isDark = colorScheme == .dark
        return ZStack(alignment: .trailing) {
            ClassicSidebarView(
                selection: $selection,
                showLogin: $showLogin
            ) {
                selection = .home
                path = NavigationPath()
                homeScrollRequest += 1
            }
            .equatable()
            .background {
                GlassPanelShadow(
                    cornerRadius: ClassicSidebarView.cornerRadius,
                    isVisible: isSidebarVisible,
                    isDark: isDark,
                    radius: isDark ? 20 : 18,
                    yOffset: 7
                )
            }
            .frame(width: effectiveSidebarWidth)

            SidebarResizeHandle(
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
            .offset(x: 4)
        }
        .padding(.leading, sidebarOuterMargin)
        .padding(.top, sidebarOuterMargin)
        .padding(.bottom, sidebarOuterMargin)
    }

    private func toggleSidebar() {
        // Targeted animations live directly on the sidebar offset, content inset,
        // and player bar padding so toggling never triggers a full-window animated
        // transaction over the toolbar or detail shelves.
        isSidebarVisible.toggle()
    }

    // MARK: - Full-Screen In-Window Top Bar

    private var fullScreenTopBar: some View {
        let toggleSize: CGFloat = 28
        let rightInnerMargin: CGFloat = 12
        let expandedLeadingPad = max(
            12,
            sidebarOuterMargin + effectiveSidebarWidth - rightInnerMargin - toggleSize
        )

        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                if isSidebarVisible {
                    Color.clear
                        .frame(width: expandedLeadingPad, height: 1)

                    SidebarGlassIconButton(
                        systemName: "sidebar.leading",
                        size: 13.5,
                        weight: .medium,
                        hitSize: toggleSize,
                        action: toggleSidebar
                    )
                    .help("隐藏边栏")
                    .accessibilityLabel("隐藏边栏")

                    Color.clear
                        .frame(width: rightInnerMargin + 24, height: 1)
                } else {
                    FloatingChromeGlassButton(systemName: "sidebar.leading", size: 13.5) {
                        toggleSidebar()
                    }
                    .help("显示边栏")
                    .accessibilityLabel("显示边栏")
                    .padding(.leading, 18)
                    .padding(.trailing, 10)
                }

                if !path.isEmpty {
                    FloatingChromeGlassButton(systemName: "chevron.left", size: 12.5, weight: .semibold) {
                        path.removeLast()
                    }
                    .help("返回")
                    .accessibilityLabel("返回")
                    .padding(.trailing, 10)
                }

                Text(displayedHeaderTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .animation(isResizingSidebar ? nil : .spring(response: 0.26, dampingFraction: 0.90), value: isSidebarVisible)

            Spacer(minLength: 16)

            toolbarSearchField
                .padding(.trailing, 12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: headerHeight - sidebarOuterMargin)
        .padding(.top, sidebarOuterMargin)
    }

    // MARK: - Native Toolbar Interactive Controls

    /// Leading toolbar cluster positioned in AppKit's real toolbar layer so the
    /// sidebar collapse/expand button and back button are always clickable above
    /// the titlebar drag region.
    private var toolbarLeadingCluster: some View {
        let fallbackOriginX: CGFloat = isFullScreen ? 16 : 92
        let navOriginX = measuredNavOriginX > 0 ? measuredNavOriginX : fallbackOriginX
        let toggleSize: CGFloat = 28
        let rightInnerMargin: CGFloat = 12
        // Keep NSToolbarItem layout width fixed at `committedSidebarWidth` while dragging
        // and translate visually with GPU `.offset(x: dragDelta)` so AppKit never runs
        // synchronous NSToolbar Auto Layout constraint passes at 120Hz.
        let expandedLeadingPad = max(
            0,
            sidebarOuterMargin + committedSidebarWidth - rightInnerMargin - toggleSize - navOriginX
        )
        let dragDelta = isSidebarVisible ? (effectiveSidebarWidth - committedSidebarWidth) : 0

        return HStack(spacing: 0) {
            HStack(spacing: 0) {
                if isSidebarVisible {
                    Color.clear
                        .frame(width: expandedLeadingPad, height: 1)

                    SidebarGlassIconButton(
                        systemName: "sidebar.leading",
                        size: 13.5,
                        weight: .medium,
                        hitSize: toggleSize,
                        action: toggleSidebar
                    )
                    .help("隐藏边栏")
                    .accessibilityLabel("隐藏边栏")

                    // Cross the remaining sidebar right edge + detail column leading margin
                    Color.clear
                        .frame(width: rightInnerMargin + 24, height: 1)
                } else {
                    FloatingChromeGlassButton(systemName: "sidebar.leading", size: 13.5) {
                        toggleSidebar()
                    }
                    .help("显示边栏")
                    .accessibilityLabel("显示边栏")
                    .padding(.trailing, 10)
                }

                if !path.isEmpty {
                    FloatingChromeGlassButton(systemName: "chevron.left", size: 12.5, weight: .semibold) {
                        path.removeLast()
                    }
                    .help("返回")
                    .accessibilityLabel("返回")
                    .padding(.trailing, 10)
                }

                Text(displayedHeaderTitle)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .offset(x: dragDelta)

            if isSidebarVisible {
                // Invisible runway so GPU `.offset(x: dragDelta)` never clips inside NSToolbarItem
                // when widening the sidebar up to `maxSidebarWidth`.
                Color.clear
                    .frame(width: max(0, maxSidebarWidth - committedSidebarWidth), height: 1)
            }
        }
        // Keep NSToolbarItem layout deterministic without spring width animation
        // so AppKit never drifts the toolbar button horizontally after collapse/expand.
        .transaction { $0.animation = nil }
    }

    private var toolbarSearchField: some View {
        ClassicSearchFieldView(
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
        .padding(.trailing, 8)
    }

    // MARK: - Search suggestions panel

    private var searchSuggestionsPanel: some View {
        let panelRadius: CGFloat = 14
        let shape = RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
        let isDark = colorScheme == .dark

        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(searchSuggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    selectSearchSuggestion(suggestion)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: suggestion.icon)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)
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
                    .background(
                        index == selectedSuggestion
                            ? (isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.085))
                            : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                index == selectedSuggestion
                                    ? (isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.08))
                                    : .clear,
                                lineWidth: 0.5
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(8)
        .frame(width: 244)
        .background {
            // Strictly neutral achromatic tint matching ClassicSidebarView (zero blue cast).
            ClearLiquidGlassBacking(
                cornerRadius: panelRadius,
                tint: isDark
                    ? Color(white: 0.08).opacity(0.56)
                    : Color.white.opacity(0.62)
            )
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: panelRadius, tone: .adaptive(colorScheme)))
        .shadow(color: .black.opacity(isDark ? 0.34 : 0.12), radius: 16, y: 6)
    }

    private func selectSearchSuggestion(_ suggestion: ClassicSearchSuggestion) {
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

private struct ClassicDetailColumn: View, Equatable {
    nonisolated static func == (lhs: ClassicDetailColumn, rhs: ClassicDetailColumn) -> Bool {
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
                .classicSidebarContentInset()
                .classicPlayerContentInset()
                .classicAppDestinations()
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
            ClassicHomeView(scrollToTopRequest: homeScrollRequest)
        case .explore:
            ClassicExploreView()
        case .fm:
            ClassicFMView()
        case .likedSongs:
            if let id = likedSongsPlaylistID {
                ClassicPlaylistDetailView(playlistID: id, isLikedList: true)
                    .id(id)
            } else {
                loginPrompt
            }
        case .daily:
            ClassicDailySongsView()
        case .recents:
            ClassicRecentsView()
        case .collections:
            ClassicCollectionsView()
        case .cloud:
            ClassicCloudView()
        case .playlist(let id):
            ClassicPlaylistDetailView(playlistID: id)
                .id(id)
        }
    }

    private var loginPrompt: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(.primary.opacity(0.08))
                    .overlay(Circle().strokeBorder(.primary.opacity(0.12), lineWidth: 0.7))
                    .frame(width: 60, height: 60)
                Image(systemName: "heart")
                    .font(.system(size: 24, weight: .light))
                    .foregroundStyle(.primary.opacity(0.84))
            }
            Text("登录后查看你喜欢的音乐")
                .font(.system(size: 16, weight: .semibold))
            LiquidGlassCapsuleButton("登录", role: .prominent) {
                showLogin = true
            }
        }
        .padding(.horizontal, 36)
        .padding(.vertical, 32)
        .background { LiquidGlassCardSurface(cornerRadius: 22) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.16), radius: 18, y: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Floating Chrome Circular Glass Button

private struct FloatingChromeGlassButton: View {
    let systemName: String
    var size: CGFloat = 13
    var weight: Font.Weight = .medium
    let action: () -> Void

    var body: some View {
        LiquidGlassCircleButton(
            systemName: systemName,
            iconSize: size,
            weight: weight,
            diameter: 30,
            tone: .adaptive,
            action: action
        )
    }
}

// MARK: - Sidebar Edge Resize Handle

private struct SidebarResizeHandle: View {
    let currentWidth: CGFloat
    let minWidth: CGFloat
    let maxWidth: CGFloat
    let onChange: (CGFloat) -> Void
    let onEnd: (CGFloat) -> Void

    @State private var dragStartWidth: CGFloat?
    @State private var cursorPushed = false

    var body: some View {
        Color.clear
            .frame(width: 8)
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

// MARK: - Search field

enum ClassicSearchSuggestion: Identifiable {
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

struct ClassicSearchFieldView: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @Binding var selectedSuggestion: Int
    let suggestions: [ClassicSearchSuggestion]
    let onSubmit: (String) -> Void
    let onSelect: (ClassicSearchSuggestion) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var placeholder = "搜索音乐、歌手、专辑"
    @State private var placeholderQuery = ""
    @FocusState private var focused: Bool

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .focused($focused)
                .frame(width: 186)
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
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background {
            LiquidGlassInputCapsule(isFocused: focused, useLiveGlass: true)
        }
        .animation(ClassicAnimation.quick, value: focused)
        .task {
            if let keyword = try? await NeteaseAPI.searchDefaultKeyword(), !keyword.isEmpty {
                placeholder = keyword
                placeholderQuery = keyword
            }
        }
    }
}

// MARK: - Toast

struct ClassicToastView: View {
    let toast: Toast
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let radius: CGFloat = 12
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Text(toast.message)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.88))
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background {
                ClearLiquidGlassBacking(
                    cornerRadius: radius,
                    tint: isDark ? Color(white: 0.08).opacity(0.58) : Color.white.opacity(0.68)
                )
            }
            .clipShape(shape)
            .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
            .shadow(color: .black.opacity(isDark ? 0.32 : 0.10), radius: 12, y: 4)
    }
}
