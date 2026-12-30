import AppKit
import SamplerCore
import SwiftUI

public enum SamplerWindow {
    /// The device window. The transport bar occupies the title bar, beside the traffic lights.
    @MainActor
    public static func make(session: SamplerSession, size: CGSize = SK.defaultWindow) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = String(localized: "采样台")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(hex: 0x211F1D)
        window.isReleasedWhenClosed = false
        window.contentMinSize = SK.minWindow
        window.collectionBehavior.insert(.fullScreenPrimary)
        // An empty toolbar gives the title bar the height of the transport bar, which centres
        // the traffic lights on it. In full screen, TransportWindowBridge hides the empty
        // toolbar so AppKit's full-screen toolbar overlay never obscures the transport bar.
        window.toolbar = NSToolbar(identifier: "sampler")
        window.toolbarStyle = .unified
        let host = NSHostingView(rootView: SamplerRootView(session: session))
        host.sizingOptions = []
        window.contentView = host
        place(window, size: size)
        return window
    }

    /// Prefers the screen in use, but moves to a larger one when the device would be cramped.
    @MainActor
    private static func place(_ window: NSWindow, size: CGSize) {
        let candidates = [NSApp.keyWindow?.screen, NSScreen.main].compactMap { $0 } + NSScreen.screens
        func first(fitting needed: CGSize) -> NSScreen? {
            candidates.first { $0.visibleFrame.width >= needed.width && $0.visibleFrame.height >= needed.height }
        }
        let screen = first(fitting: size) ?? first(fitting: SK.minWindow) ?? candidates.first
        guard let area = screen?.visibleFrame else { return window.setContentSize(size) }
        let frame = NSRect(x: 0, y: 0, width: min(size.width, area.width), height: min(size.height, area.height))
        window.setFrame(frame.offsetBy(dx: area.midX - frame.width / 2, dy: area.midY - frame.height / 2), display: false)
    }
}
