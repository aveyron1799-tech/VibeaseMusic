import AppKit
import SwiftUI

/// Hosts the menu bar player inside a borderless transparent `NSPanel` backed by
/// native macOS 26+ `NSGlassEffectView(style: .clear)` so the panel achieves true
/// high-clarity optical Liquid Glass refraction without `MenuBarExtra`'s frosted
/// backdrop or system hairline window border.
@MainActor
final class MenuBarPanelController: NSObject {
    static let shared = MenuBarPanelController()

    static let panelCornerRadius: CGFloat = 28

    private var statusItem: NSStatusItem?
    private var statusWidthConstraint: NSLayoutConstraint?
    private var labelHostingView: ClickThroughHostingView?
    private var panel: MenuBarGlassPanel?
    private var hostingView: NSHostingView<AnyView>?
    private var glassEffectView: NSView? // NSGlassEffectView on macOS 26+
    private var globalClickMonitor: Any?
    private var localEventMonitor: Any?
    private var effectiveAppearanceObservation: NSKeyValueObservation?
    private let appearanceState = MenuBarAppearanceState()
    private var lastObservedHasTrack = false
    private var observing = false

    private lazy var idleTemplateImage: NSImage = MenuBarBeamedNotesIcon.makeTemplateImage()
    // Setting a 1×1 transparent non-template image signals AppKit's menu bar replicants
    // to dim the live SwiftUI playing pill on inactive displays instead of keeping it at full brightness.
    private lazy var playingSentinelImage: NSImage = {
        let image = NSImage(size: NSSize(width: 1, height: 1))
        image.isTemplate = false
        return image
    }()

    private override init() {
        super.init()
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    var activePanelWindow: NSWindow? {
        panel
    }

    func install() {
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.imagePosition = .imageOnly
            button.setAccessibilityTitle("VibeaseMusic")

            let initialWidth = statusItemWidth
            let labelView = ClickThroughHostingView(
                rootView: AnyView(
                    MenuBarStatusLabel()
                        .environment(PlayerService.shared)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                )
            )
            labelView.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(labelView)
            self.labelHostingView = labelView
            let widthConstraint = labelView.widthAnchor.constraint(equalToConstant: initialWidth)
            self.statusWidthConstraint = widthConstraint
            NSLayoutConstraint.activate([
                labelView.leadingAnchor.constraint(equalTo: button.leadingAnchor),
                labelView.trailingAnchor.constraint(equalTo: button.trailingAnchor),
                labelView.topAnchor.constraint(equalTo: button.topAnchor),
                labelView.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                widthConstraint,
                labelView.heightAnchor.constraint(equalToConstant: 22),
            ])
        }
        statusItem = item
        updateStatusItemPresentation()
        lastObservedHasTrack = PlayerService.shared.hasCurrentTrack
        startObserving()
    }

    private var isShowingPlayingPill: Bool {
        PlayerService.shared.isPlaying && PlayerService.shared.hasCurrentTrack
    }

    private var statusItemWidth: CGFloat {
        // Playing: comfortable 52pt black capsule; Idle: tight 18pt matching neighboring native icons.
        isShowingPlayingPill ? 52 : 18
    }

    private func updateStatusItemPresentation() {
        let targetWidth = statusItemWidth
        if statusWidthConstraint?.constant != targetWidth {
            statusWidthConstraint?.constant = targetWidth
        }
        if statusItem?.length != targetWidth {
            statusItem?.length = targetWidth
        }
        guard let button = statusItem?.button else { return }
        if isShowingPlayingPill {
            if button.image !== playingSentinelImage {
                button.image = playingSentinelImage
            }
            if labelHostingView?.isHidden != false {
                labelHostingView?.isHidden = false
            }
        } else {
            if labelHostingView?.isHidden != true {
                labelHostingView?.isHidden = true
            }
            if button.image !== idleTemplateImage {
                button.image = idleTemplateImage
            }
        }
    }

    @objc func togglePanel(_ sender: Any?) {
        if isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        let panel = ensurePanel()
        syncAppearance()
        resizeAndPosition(panel: panel)

        panel.alphaValue = 0
        appearanceState.isVisible = true
        panel.orderFrontRegardless()
        panel.makeKey()
        statusItem?.button?.highlight(true)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
        }

        installDismissMonitors()
    }

    func hide() {
        removeDismissMonitors()
        statusItem?.button?.highlight(false)
        appearanceState.isVisible = false
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func syncAppearance() {
        let appearance = SettingsManager.shared.appearance
        let isDark: Bool
        switch appearance {
        case .light:
            isDark = false
        case .dark:
            isDark = true
        case .auto:
            let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
            isDark = match == .darkAqua
        }
        appearanceState.colorScheme = isDark ? .dark : .light

        guard let panel else { return }
        // Keep aqua appearance on the glass panel itself so NSGlassEffectView renders a pure
        // luminous crystal specular rim without darkAqua's 1px dark outer outline.
        panel.appearance = NSAppearance(named: .aqua)

        if #available(macOS 26.0, *), let glass = glassEffectView as? NSGlassEffectView {
            glass.style = .clear
            if SettingsManager.shared.menuBarDiffusedGradient {
                // Balanced neutral clear tint so diffused gradient + refraction stay vibrant
                // while keeping pure-white controls legible over bright white windows.
                glass.tintColor = isDark
                    ? NSColor(white: 0.06, alpha: 0.26)
                    : NSColor(white: 0.08, alpha: 0.22)
            } else {
                // Smoked-crystal clear tint keeps pure-white typography crisp even directly over white pages.
                glass.tintColor = isDark
                    ? NSColor(white: 0.06, alpha: 0.34)
                    : NSColor(white: 0.08, alpha: 0.34)
            }
        }
    }

    // MARK: - Panel Construction

    private func ensurePanel() -> MenuBarGlassPanel {
        if let panel { return panel }

        let root = AnyView(
            MenuBarPanelRootView(appearanceState: appearanceState)
        )

        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.autoresizingMask = [.width, .height]

        let initialSize = hosting.fittingSize
        let contentRect = NSRect(origin: .zero, size: initialSize)

        let panel = MenuBarGlassPanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: contentRect)
            glass.style = .clear
            glass.cornerRadius = Self.panelCornerRadius
            glass.autoresizingMask = [.width, .height]
            hosting.frame = glass.bounds
            glass.contentView = hosting
            panel.contentView = glass
            self.glassEffectView = glass
        } else {
            let vfx = NSVisualEffectView(frame: contentRect)
            vfx.material = .hudWindow
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            vfx.wantsLayer = true
            vfx.layer?.cornerRadius = Self.panelCornerRadius
            vfx.layer?.cornerCurve = .continuous
            vfx.layer?.masksToBounds = true
            vfx.autoresizingMask = [.width, .height]
            hosting.frame = vfx.bounds
            vfx.addSubview(hosting)
            panel.contentView = vfx
        }

        self.panel = panel
        self.hostingView = hosting
        return panel
    }

    private func startObserving() {
        guard !observing else { return }
        observing = true
        effectiveAppearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncAppearance()
            }
        }
        syncAppearance()
        trackStateChanges()
    }

    private func trackStateChanges() {
        withObservationTracking {
            _ = PlayerService.shared.isPlaying
            _ = PlayerService.shared.hasCurrentTrack
            _ = SettingsManager.shared.appearance
            _ = SettingsManager.shared.menuBarDiffusedGradient
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.updateStatusItemPresentation()
                self.syncAppearance()
                let curHasTrack = PlayerService.shared.hasCurrentTrack
                if curHasTrack != self.lastObservedHasTrack {
                    self.lastObservedHasTrack = curHasTrack
                    if let panel = self.panel, panel.isVisible {
                        self.resizeAndPosition(panel: panel)
                    }
                }
                self.trackStateChanges()
            }
        }
    }

    private func resizeAndPosition(panel: NSWindow) {
        guard let hostingView else { return }
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard size.width > 10, size.height > 10 else { return }

        let anchorScreen: NSScreen
        let targetOrigin: NSPoint

        if let button = statusItem?.button,
           let buttonWindow = button.window,
           let screen = buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first {
            anchorScreen = screen
            let buttonFrame = buttonWindow.frame
            let visible = screen.visibleFrame
            let desiredX = buttonFrame.midX - size.width / 2
            let clampedX = min(
                max(visible.minX + 8, desiredX),
                visible.maxX - size.width - 8
            )
            let topY = min(buttonFrame.minY, screen.frame.maxY - 28) - 8
            let y = topY - size.height
            targetOrigin = NSPoint(x: round(clampedX), y: round(y))
        } else {
            anchorScreen = NSScreen.main ?? NSScreen.screens.first!
            let visible = anchorScreen.visibleFrame
            targetOrigin = NSPoint(
                x: round(visible.maxX - size.width - 16),
                y: round(visible.maxY - size.height - 8)
            )
        }

        panel.setFrame(NSRect(origin: targetOrigin, size: size), display: true)
    }

    // MARK: - Dismiss Monitors

    private func installDismissMonitors() {
        removeDismissMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let mouseLocation = NSEvent.mouseLocation
                // Let the status bar button's own togglePanel action handle clicks on the icon.
                if let buttonFrame = self.statusItem?.button?.window?.frame,
                   buttonFrame.contains(mouseLocation) {
                    return
                }
                if let panelFrame = self.panel?.frame,
                   panelFrame.contains(mouseLocation) {
                    return
                }
                self.hide()
            }
        }

        localEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.type == .keyDown, event.keyCode == 53 {
                self.hide()
                return nil
            }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                let win = event.window
                if win !== panel && win !== self.statusItem?.button?.window {
                    self.hide()
                }
            }
            return event
        }
    }

    private func removeDismissMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }
}

// MARK: - Borderless Non-Activating Glass Panel

private final class MenuBarGlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Click-Through Hosting View for Status Bar Button

private final class ClickThroughHostingView: NSHostingView<AnyView> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Reactive Appearance Bridge for Menu Bar Panel

@MainActor
@Observable
private final class MenuBarAppearanceState {
    var colorScheme: ColorScheme = .light
    var isVisible: Bool = false
}

private struct MenuBarPanelRootView: View {
    let appearanceState: MenuBarAppearanceState

    var body: some View {
        MenuBarPlayerView(isPanelVisible: appearanceState.isVisible)
            .environment(PlayerService.shared)
            .environment(AccountStore.shared)
            .environment(SettingsManager.shared)
            .focusEffectDisabled()
            .environment(\.colorScheme, appearanceState.colorScheme)
    }
}
