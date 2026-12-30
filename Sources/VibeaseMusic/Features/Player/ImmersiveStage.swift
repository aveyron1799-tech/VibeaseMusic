import AppKit
import SwiftUI

// MARK: - Controller

/// Full-screen immersive playback across every connected display.
///
/// Native full screen owns a single Space on a single display, so the stage uses
/// one borderless window per screen instead and hides the menu bar and Dock
/// while the app is active. Switching to another app brings both back and lets
/// that app's windows come forward as usual.
@MainActor
@Observable
final class ImmersiveStageController {
    static let shared = ImmersiveStageController()

    private(set) var isPresented = false
    /// When off, only the display the stage was opened from is covered.
    var coversAllDisplays: Bool {
        didSet {
            UserDefaults.standard.set(coversAllDisplays, forKey: Self.allDisplaysKey)
            if isPresented { syncWindows(animated: true) }
        }
    }

    @ObservationIgnored private var windows: [CGDirectDisplayID: ImmersiveStageWindow] = [:]
    @ObservationIgnored private var hostDisplay: CGDirectDisplayID?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var savedPresentation: NSApplication.PresentationOptions = []
    @ObservationIgnored private var displayAwakeActivity: NSObjectProtocol?
    /// While the main window owns a native full-screen Space, hiding the menu bar
    /// and Dock has no effect on the other displays; the stage has to sit above them.
    @ObservationIgnored private var coversSystemChrome = false

    private static let allDisplaysKey = "immersive.coversAllDisplays"

    private init() {
        coversAllDisplays = UserDefaults.standard.object(forKey: Self.allDisplaysKey) as? Bool ?? true
    }

    func toggle() {
        isPresented ? dismiss() : present()
    }

    func present() {
        guard !isPresented, PlayerService.shared.hasCurrentTrack else { return }
        let host = WindowManager.shared.mainWindow.flatMap { $0.isVisible ? $0.screen : nil }
            ?? NSScreen.main ?? NSScreen.screens.first
        guard let host else { return }

        isPresented = true
        hostDisplay = host.displayID
        coversSystemChrome = WindowManager.shared.mainWindow?.styleMask.contains(.fullScreen) ?? false
        savedPresentation = NSApp.presentationOptions
        NSApp.activate(ignoringOtherApps: true)
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        // The stage already shows the lyrics; the floating copy would sit on top of it.
        DesktopLyricsController.shared.sync(with: false)
        syncWindows(animated: true)
        windows[host.displayID]?.makeKeyAndOrderFront(nil)

        observers = [
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncWindows(animated: false) }
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.bringForward() }
            },
            NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.yieldToOtherApps() }
            },
        ]
        trackPlaybackForDisplaySleep()
    }

    func dismiss() {
        guard isPresented else { return }
        isPresented = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        keepDisplaysAwake(false)
        NSApp.presentationOptions = savedPresentation
        NSCursor.setHiddenUntilMouseMoves(false)

        let closing = Array(windows.values)
        windows.removeAll()
        closing.forEach { $0.fadeOut() }
        DesktopLyricsController.shared.sync(with: SettingsManager.shared.showDesktopLyrics)
        if let main = WindowManager.shared.mainWindow, main.isVisible { main.makeKey() }
    }

    /// Reactivating the app raises its main window, which would cover the stage.
    func bringForward() {
        guard isPresented else { return }
        for window in windows.values {
            window.setCoversSystemChrome(coversSystemChrome)
            window.orderFrontRegardless()
        }
        if let hostDisplay { windows[hostDisplay]?.makeKey() }
    }

    /// A raised stage would otherwise stay on top of the app being switched to.
    private func yieldToOtherApps() {
        guard isPresented, coversSystemChrome else { return }
        for window in windows.values {
            window.setCoversSystemChrome(false)
            window.orderBack(nil)
        }
    }

    /// Makes `display` the one that stays covered when the others are released.
    func setCoversAllDisplays(_ covers: Bool, keeping display: CGDirectDisplayID) {
        if !covers { hostDisplay = display }
        coversAllDisplays = covers
    }

    private func syncWindows(animated: Bool) {
        let screens = NSScreen.screens
        // The host display may have been unplugged.
        if !screens.contains(where: { $0.displayID == hostDisplay }) {
            hostDisplay = (NSScreen.main ?? screens.first)?.displayID
        }
        let covered = screens.filter { coversAllDisplays || $0.displayID == hostDisplay }
        let coveredIDs = Set(covered.map(\.displayID))

        for (id, window) in windows where !coveredIDs.contains(id) {
            windows[id] = nil
            window.fadeOut()
        }
        for screen in covered {
            if let window = windows[screen.displayID] {
                if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
            } else {
                let window = ImmersiveStageWindow(screen: screen)
                window.setCoversSystemChrome(coversSystemChrome && NSApp.isActive)
                windows[screen.displayID] = window
                window.fadeIn(animated: animated)
            }
        }
        if let hostDisplay, NSApp.isActive, !(NSApp.keyWindow is ImmersiveStageWindow) {
            windows[hostDisplay]?.makeKey()
        }
    }

    // MARK: Display sleep

    /// Lyrics are meant to be watched hands-off, so displays stay awake while music plays.
    private func trackPlaybackForDisplaySleep() {
        guard isPresented else { return }
        withObservationTracking {
            keepDisplaysAwake(PlayerService.shared.isPlaying)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackPlaybackForDisplaySleep() }
        }
    }

    private func keepDisplaysAwake(_ awake: Bool) {
        if awake, displayAwakeActivity == nil {
            displayAwakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Immersive playback"
            )
        } else if !awake, let activity = displayAwakeActivity {
            ProcessInfo.processInfo.endActivity(activity)
            displayAwakeActivity = nil
        }
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

// MARK: - Window

private final class ImmersiveStageWindow: NSWindow {
    private let pointer = StagePointer()

    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        // Opaque so the window server can skip everything underneath.
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)

        let root = ImmersiveStageView(displayID: screen.displayID, pointer: pointer)
            .environment(PlayerService.shared)
            .environment(AccountStore.shared)
            .environment(SettingsManager.shared)
            .environment(ToastCenter.shared)
            .environment(\.colorScheme, .dark)
            .tint(.white)
            .focusEffectDisabled()
        let content = StageContentView(rootView: AnyView(root))
        content.sizingOptions = []
        content.onPointerMove = { [weak self] in
            guard let self else { return }
            // Hover feedback and keyboard focus follow the display being used.
            if NSApp.isActive, !self.isKeyWindow { self.makeKey() }
            self.pointer.moved()
        }
        contentView = content
        setFrame(screen.frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // Borderless windows are otherwise pushed below the menu bar area.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    func setCoversSystemChrome(_ covers: Bool) {
        level = covers ? NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1) : .normal
    }

    func fadeIn(animated: Bool) {
        alphaValue = animated ? 0 : 1
        orderFrontRegardless()
        guard animated else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.5
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = 1
        }
    }

    func fadeOut() {
        pointer.stop()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.35
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            animator().alphaValue = 0
        } completionHandler: { [self] in
            MainActor.assumeIsolated {
                orderOut(nil)
                contentView = nil
            }
        }
    }
}

private final class StageContentView: NSHostingView<AnyView> {
    var onPointerMove: (() -> Void)?
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerArea { removeTrackingArea(pointerArea) }
        // `.activeAlways`: stages on other displays are not the key window.
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onPointerMove?()
        super.mouseMoved(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Pointer presence

/// Shows the controls while the pointer is in use, then hides both.
@MainActor
@Observable
final class StagePointer {
    private(set) var controlsVisible = false
    @ObservationIgnored var isOverControls = false {
        didSet { if !isOverControls { moved() } }
    }

    @ObservationIgnored private var lastMove = Date.distantPast
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    private let idleDelay: TimeInterval = 2.6

    func moved() {
        lastMove = .now
        if !controlsVisible { controlsVisible = true }
        guard hideTask == nil else { return }
        hideTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let remaining = self.idleDelay - Date.now.timeIntervalSince(self.lastMove)
                if remaining <= 0 {
                    if self.isOverControls {
                        try? await Task.sleep(for: .seconds(self.idleDelay))
                        continue
                    }
                    self.controlsVisible = false
                    NSCursor.setHiddenUntilMouseMoves(true)
                    break
                }
                try? await Task.sleep(for: .seconds(remaining))
            }
            self?.hideTask = nil
        }
    }

    func stop() {
        hideTask?.cancel()
        hideTask = nil
    }
}

// MARK: - Stage

private struct ImmersiveStageView: View {
    let displayID: CGDirectDisplayID
    let pointer: StagePointer

    @Environment(PlayerService.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @State private var hasEntered = false

    var body: some View {
        GeometryReader { geometry in
            let metrics = StageMetrics(size: geometry.size)
            ZStack {
                ImmersiveBackdrop(
                    artworkURL: player.currentTrack?.album.picUrl,
                    isDrifting: player.isPlaying
                )
                composition(metrics)
                    .opacity(hasEntered ? 1 : 0)
                    .scaleEffect(hasEntered ? 1 : 0.985)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .bottom) {
                StageControls(displayID: displayID, pointer: pointer)
                    .padding(.bottom, max(geometry.size.height * 0.035, 24))
                    .opacity(pointer.controlsVisible ? 1 : 0)
                    .offset(y: pointer.controlsVisible ? 0 : 10)
                    .allowsHitTesting(pointer.controlsVisible)
                    .animation(.easeInOut(duration: 0.32), value: pointer.controlsVisible)
            }
            .overlay(alignment: .top) {
                if let toast = toasts.current {
                    ClassicToastView(toast: toast)
                        .padding(.top, 28)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(duration: 0.3), value: toasts.current)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeOut(duration: 0.9).delay(0.12)) { hasEntered = true }
        }
    }

    @ViewBuilder
    private func composition(_ metrics: StageMetrics) -> some View {
        if metrics.isPortrait {
            VStack(alignment: .leading, spacing: metrics.gap) {
                cover(metrics)
                ImmersiveLyrics(style: metrics.lyrics)
            }
            .padding(.horizontal, metrics.margin)
            .padding(.top, metrics.margin)
        } else {
            HStack(spacing: metrics.gap) {
                cover(metrics)
                ImmersiveLyrics(style: metrics.lyrics)
            }
            .padding(.leading, metrics.margin)
            .padding(.trailing, metrics.margin * 0.7)
        }
    }

    private func cover(_ metrics: StageMetrics) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ImmersiveArtwork(
                artworkURL: player.currentTrack?.album.picUrl,
                side: metrics.coverSide,
                cornerRadius: metrics.coverSide * 0.036
            )
            VStack(alignment: .leading, spacing: metrics.titleSize * 0.26) {
                Text(player.currentTrack?.name ?? "")
                    .font(.system(size: metrics.titleSize, weight: .bold))
                    .foregroundStyle(.white.opacity(0.96))
                    .lineLimit(2)
                Text(player.currentTrack?.artistNames ?? "")
                    .font(.system(size: metrics.titleSize * 0.62, weight: .medium))
                    .foregroundStyle(.white.opacity(0.58))
                    .lineLimit(1)
            }
            .contentTransition(.opacity)
            .animation(.easeInOut(duration: 0.5), value: player.currentTrack?.id)
            .padding(.top, metrics.titleSize * 1.05)
        }
        .frame(width: metrics.coverSide, alignment: .leading)
    }
}

/// Everything scales from the display's size, so a rotated or 5K screen keeps
/// the same proportions as a 1080p one.
private struct StageMetrics {
    let isPortrait: Bool
    let coverSide: CGFloat
    let margin: CGFloat
    let gap: CGFloat
    let titleSize: CGFloat
    let lyrics: LyricsStyle

    init(size: CGSize) {
        isPortrait = size.height > size.width
        let font: CGFloat
        if isPortrait {
            margin = (size.width * 0.085).rounded()
            coverSide = min(size.width * 0.66, size.height * 0.38).rounded()
            gap = (size.height * 0.04).rounded()
            titleSize = (size.width * 0.036).rounded()
            font = (size.width * 0.062).rounded()
        } else {
            margin = (size.width * 0.07).rounded()
            coverSide = min(size.height * 0.60, size.width * 0.36).rounded()
            gap = (size.width * 0.06).rounded()
            titleSize = (size.height * 0.032).rounded()
            let lyricsWidth = size.width - margin * 1.7 - coverSide - gap
            font = min(size.height * 0.060, lyricsWidth * 0.072).rounded()
        }
        lyrics = LyricsStyle(
            fontSize: font,
            translationSize: (font * 0.50).rounded(),
            lineSpacing: (font * 0.86).rounded(),
            upcomingOpacity: 0.40,
            distantOpacity: 0.16,
            anchor: isPortrait ? 0.36 : 0.44,
            edgeFade: 0.20
        )
    }
}

// MARK: - Controls

private struct StageControls: View {
    let displayID: CGDirectDisplayID
    let pointer: StagePointer

    @Environment(PlayerService.self) private var player
    @State private var stage = ImmersiveStageController.shared

    var body: some View {
        HStack(spacing: 18) {
            if let track = player.currentTrack {
                LiquidGlassHeartButton(trackID: track.id, size: 15, hitSize: 34)
            }
            ImmersiveTransport(spacing: 14, glyphScale: 0.92)
            ClassicScrubberLane(isActive: pointer.controlsVisible)
                .frame(width: 380)
            HStack(spacing: 4) {
                if NSScreen.screens.count > 1 {
                    LiquidGlassBareGlyphButton(
                        systemName: stage.coversAllDisplays ? "display.2" : "display",
                        size: 14, hitSize: 34, prominent: true
                    ) { stage.setCoversAllDisplays(!stage.coversAllDisplays, keeping: displayID) }
                        .help(stage.coversAllDisplays ? "仅在此显示器显示" : "在所有显示器上显示")
                }
                LiquidGlassBareGlyphButton(
                    systemName: "arrow.down.right.and.arrow.up.left", size: 12.5, weight: .semibold,
                    hitSize: 34, prominent: true
                ) { stage.dismiss() }
                    .help("退出全屏（Esc）")
                    .accessibilityLabel("退出全屏")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
        .immersiveGlass(cornerRadius: 32)
        .onHover { pointer.isOverControls = $0 }
    }
}
