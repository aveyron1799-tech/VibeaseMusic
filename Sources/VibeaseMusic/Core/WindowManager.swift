import AppKit
import SwiftUI

// MARK: - Window Manager

@MainActor
public final class WindowManager: NSObject {
    public static let shared = WindowManager()

    public weak var mainWindow: NSWindow?

    /// Brings the main window to front and activates the application.
    public static func showMainWindow() {
        ImmersiveStageController.shared.dismiss()
        NSApp.activate(ignoringOtherApps: true)
        if let window = shared.mainWindow {
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        } else {
            for window in NSApp.windows where !(window is NSPanel) && window.canBecomeMain {
                shared.mainWindow = window
                window.makeKeyAndOrderFront(nil)
                window.orderFrontRegardless()
                break
            }
        }
    }

    /// Hides the main window (music continues in background).
    public static func hideMainWindow() {
        if let window = shared.mainWindow {
            window.orderOut(nil)
        } else {
            for window in NSApp.windows where !(window is NSPanel) && window.canBecomeMain {
                window.orderOut(nil)
            }
        }
    }

    /// Toggles the main window visibility.
    public static func toggleMainWindow() {
        if let window = shared.mainWindow, window.isVisible && window.isKeyWindow {
            hideMainWindow()
        } else {
            showMainWindow()
        }
    }
}

// MARK: - Main Window Delegate

final class MainWindowDelegate: NSObject, NSWindowDelegate {
    static let shared = MainWindowDelegate()

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Intercept close button / Cmd+W and hide instead of deallocating the window
        sender.orderOut(nil)
        return false
    }

    func windowWillClose(_ notification: Notification) {
        // Fallback safety
        if let window = notification.object as? NSWindow, window == WindowManager.shared.mainWindow {
            WindowManager.shared.mainWindow = nil
        }
    }
}

// MARK: - Window Accessor

struct WindowAccessor: NSViewRepresentable {
    var onTitleChange: ((String) -> Void)? = nil
    var onFullScreenChange: ((Bool) -> Void)? = nil
    var onNavOriginXChange: ((CGFloat) -> Void)? = nil
    let onWindow: (NSWindow) -> Void

    final class ObserverView: NSView {
        var onAttach: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onAttach?(window)
            }
        }
    }

    final class Coordinator {
        weak var lastWindow: NSWindow?
        var configuredToolbar = false
        var titleObservation: NSKeyValueObservation?
        var fullScreenObservers: [NSObjectProtocol] = []

        deinit {
            for observer in fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        let coordinator = context.coordinator
        view.onAttach = { [weak view] window in
            guard let view, view.window === window else { return }
            configure(window: window, coordinator: coordinator)
        }
        DispatchQueue.main.async { [weak view] in
            guard let view, let window = view.window else { return }
            configure(window: window, coordinator: coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        let coordinator = context.coordinator
        nsView.onAttach = { [weak nsView] window in
            guard let nsView, nsView.window === window else { return }
            configure(window: window, coordinator: coordinator)
        }
        if let window = nsView.window {
            if coordinator.lastWindow === window {
                onWindow(window)
            } else {
                configure(window: window, coordinator: coordinator)
            }
        }
    }

    private func suppressSidebarFocusRing(in view: NSView) {
        view.focusRingType = .none
        for child in view.subviews {
            suppressSidebarFocusRing(in: child)
        }
    }

    private func configure(window: NSWindow, coordinator: Coordinator) {
        let windowChanged = coordinator.lastWindow !== window
        coordinator.lastWindow = window
        if WindowManager.shared.mainWindow !== window {
            WindowManager.shared.mainWindow = window
            window.delegate = MainWindowDelegate.shared
            window.isReleasedWhenClosed = false
            if window.appearance != nil { window.appearance = nil }
            SettingsManager.shared.applyAppearance()
            // The sidebar is a plain scroll view, so AppKit would hand initial
            // keyboard focus to the first toolbar button and ring it.
            window.initialFirstResponder = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak window] in
                guard let window, !(window.firstResponder is NSText) else { return }
                window.makeFirstResponder(nil)
            }
        }
        if windowChanged || coordinator.titleObservation == nil, let onTitleChange {
            coordinator.titleObservation = window.observe(\.title, options: [.initial, .new]) { win, _ in
                let title = win.title
                DispatchQueue.main.async {
                    onTitleChange(title)
                }
            }
        }
        if windowChanged || coordinator.fullScreenObservers.isEmpty,
           onFullScreenChange != nil || onNavOriginXChange != nil {
            for observer in coordinator.fullScreenObservers {
                NotificationCenter.default.removeObserver(observer)
            }
            coordinator.fullScreenObservers.removeAll()
            let initial = window.styleMask.contains(.fullScreen)
            DispatchQueue.main.async { [weak window] in
                onFullScreenChange?(initial)
                if let window, let onNavOriginXChange {
                    onNavOriginXChange(Self.measureNavOriginX(in: window))
                }
            }
            // Re-measure once after initial toolbar layout settles.
            if let onNavOriginXChange {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak window] in
                    guard let window else { return }
                    onNavOriginXChange(Self.measureNavOriginX(in: window))
                }
            }
            let center = NotificationCenter.default
            coordinator.fullScreenObservers.append(
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { _ in
                    onFullScreenChange?(true)
                }
            )
            coordinator.fullScreenObservers.append(
                center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        onFullScreenChange?(true)
                        if let window, let onNavOriginXChange {
                            onNavOriginXChange(Self.measureNavOriginX(in: window))
                        }
                    }
                }
            )
            coordinator.fullScreenObservers.append(
                center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { _ in
                    onFullScreenChange?(false)
                }
            )
            coordinator.fullScreenObservers.append(
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        onFullScreenChange?(false)
                        if let window, let onNavOriginXChange {
                            onNavOriginXChange(Self.measureNavOriginX(in: window))
                        }
                    }
                }
            )
        }
        // Keep the system sidebar item, including its placement and keyboard action.
        // Suppress only this item's blue focus ring, not focus throughout the window.
        if !coordinator.configuredToolbar {
            for item in window.toolbar?.items ?? [] where
                item.itemIdentifier == .toggleSidebar ||
                item.itemIdentifier.rawValue == "com.apple.SwiftUI.navigationSplitView.toggleSidebar" {
                if let view = item.view {
                    suppressSidebarFocusRing(in: view)
                    coordinator.configuredToolbar = true
                }
            }
        }
        onWindow(window)
    }

    /// Reads the leading X origin of the `.navigation` toolbar cluster from AppKit's
    /// window geometry (traffic lights / toolbar viewer) rather than inside SwiftUI's
    /// toolbar item body, avoiding a layout oscillation feedback loop when toggling
    /// the sidebar width.
    @MainActor
    private static func measureNavOriginX(in window: NSWindow) -> CGFloat {
        let firstViewer = window.toolbar?.items.first(where: { $0.view != nil })?.view?.superview
        if window.styleMask.contains(.fullScreen) {
            if let viewer = firstViewer {
                let x = viewer.convert(viewer.bounds, to: nil).minX
                if x >= 0, x < 64 { return round(x) }
            }
            return 16
        }
        if let zoom = window.standardWindowButton(.zoomButton) {
            let zoomMaxX = zoom.convert(zoom.bounds, to: nil).maxX
            if let viewer = firstViewer {
                let viewerMinX = viewer.convert(viewer.bounds, to: nil).minX
                if viewerMinX >= zoomMaxX, viewerMinX < zoomMaxX + 40 {
                    return round(viewerMinX)
                }
            }
            if zoomMaxX > 40, zoomMaxX < 140 {
                return round(zoomMaxX + 13)
            }
        }
        return 92
    }
}


