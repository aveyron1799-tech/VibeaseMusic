import AppKit
import QuartzCore
import SwiftUI

/// Whether any page is being scrolled right now.
///
/// Deliberately not observable: it changes with every scroll tick, and is only
/// read from pointer callbacks.
@MainActor
enum ScrollActivity {
    private static var lastTick: CFTimeInterval = 0

    static func tick() { lastTick = CACurrentMediaTime() }
    static var isScrolling: Bool { CACurrentMediaTime() - lastTick < 0.12 }
}

extension EnvironmentValues {
    /// Set to `true` on floating side panels (lyrics / queue) so interactive
    /// rows inside the panel keep normal hover while underlying content is blocked.
    @Entry var isInsideOverlayPanel: Bool = false
}

/// Tracks floating overlay panels (lyrics / queue) in window coordinates so
/// views underneath — including AppKit-hosted shelves whose `NSTrackingArea`s
/// ignore sibling z-order — never react to pointer hover while the pointer is
/// over a panel.
///
/// Deliberately not observable so pointer movement never triggers SwiftUI
/// invalidations on the underlying detail pages.
@MainActor
enum OverlayPointerGuard {
    private final class WeakViewBox {
        weak var view: NSView?
        init(_ view: NSView) { self.view = view }
    }

    private static var panels: [WeakViewBox] = []
    private static var activeHovers: [UUID: () -> Void] = [:]

    static func register(_ view: NSView) {
        prune()
        if !panels.contains(where: { $0.view === view }) {
            panels.append(WeakViewBox(view))
        }
        clearOccludedHovers()
    }

    static func unregister(_ view: NSView) {
        panels.removeAll { $0.view == nil || $0.view === view }
    }

    static func isOccludingPointer(in window: NSWindow? = nil) -> Bool {
        prune()
        guard !panels.isEmpty else { return false }
        let screenPoint = NSEvent.mouseLocation
        for box in panels {
            guard let view = box.view,
                  let viewWindow = view.window,
                  viewWindow.isVisible,
                  !view.isHiddenOrHasHiddenAncestor,
                  view.alphaValue > 0.01 else { continue }
            if let window, viewWindow !== window { continue }
            let windowPoint = viewWindow.convertPoint(fromScreen: screenPoint)
            let localPoint = view.convert(windowPoint, from: nil)
            if view.bounds.contains(localPoint) {
                return true
            }
        }
        return false
    }

    static func trackActiveHover(id: UUID, clear: @escaping () -> Void) {
        activeHovers[id] = clear
    }

    static func untrackActiveHover(id: UUID) {
        activeHovers.removeValue(forKey: id)
    }

    static func clearOccludedHovers(in window: NSWindow? = nil) {
        guard isOccludingPointer(in: window), !activeHovers.isEmpty else { return }
        let handlers = Array(activeHovers.values)
        activeHovers.removeAll()
        for clear in handlers {
            clear()
        }
    }

    private static func prune() {
        panels.removeAll { $0.view == nil }
    }
}

/// Passive AppKit tracker placed inside floating overlay panels so
/// `OverlayPointerGuard` knows their exact window-space bounds and immediately
/// clears any underlying hover the instant the cursor enters the panel.
struct OverlayPointerBarrier: NSViewRepresentable {
    func makeNSView(context: Context) -> BarrierNSView {
        BarrierNSView()
    }

    func updateNSView(_ nsView: BarrierNSView, context: Context) {}

    static func dismantleNSView(_ nsView: BarrierNSView, coordinator: ()) {
        OverlayPointerGuard.unregister(nsView)
    }

    final class BarrierNSView: NSView {
        private var trackingArea: NSTrackingArea?
        private var didClearOnFirstLayout = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                didClearOnFirstLayout = false
                OverlayPointerGuard.register(self)
            } else {
                OverlayPointerGuard.unregister(self)
            }
        }

        override func layout() {
            super.layout()
            if !didClearOnFirstLayout, !bounds.isEmpty, window != nil {
                didClearOnFirstLayout = true
                OverlayPointerGuard.clearOccludedHovers(in: window)
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            OverlayPointerGuard.clearOccludedHovers(in: window)
        }

        override func mouseMoved(with event: NSEvent) {
            OverlayPointerGuard.clearOccludedHovers(in: window)
        }
    }
}

private struct SettledHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.isInsideOverlayPanel) private var isInsideOverlayPanel
    @State private var isInside = false
    @State private var hoverID = UUID()

    private func setHovering(_ hovering: Bool) {
        guard isInside != hovering else { return }
        isInside = hovering
        if !isInsideOverlayPanel {
            if hovering {
                OverlayPointerGuard.trackActiveHover(id: hoverID) { [self] in
                    isInside = false
                    action(false)
                }
            } else {
                OverlayPointerGuard.untrackActiveHover(id: hoverID)
            }
        }
        action(hovering)
    }

    func body(content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    if !isInsideOverlayPanel && OverlayPointerGuard.isOccludingPointer() {
                        setHovering(false)
                        return
                    }
                    guard !isInside, !ScrollActivity.isScrolling else { return }
                    setHovering(true)
                case .ended:
                    setHovering(false)
                }
            }
            .onDisappear {
                setHovering(false)
            }
    }
}

private struct UnoccludedHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.isInsideOverlayPanel) private var isInsideOverlayPanel
    @State private var isInside = false
    @State private var hoverID = UUID()

    private func setHovering(_ hovering: Bool) {
        guard isInside != hovering else { return }
        isInside = hovering
        if !isInsideOverlayPanel {
            if hovering {
                OverlayPointerGuard.trackActiveHover(id: hoverID) { [self] in
                    isInside = false
                    action(false)
                }
            } else {
                OverlayPointerGuard.untrackActiveHover(id: hoverID)
            }
        }
        action(hovering)
    }

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering && !isInsideOverlayPanel && OverlayPointerGuard.isOccludingPointer() {
                    setHovering(false)
                    return
                }
                setHovering(hovering)
            }
            .onDisappear {
                setHovering(false)
            }
    }
}

extension View {
    /// `onHover` that ignores rows and cards merely passing under a resting
    /// pointer, as well as views occluded by a floating side panel.
    func onSettledHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(SettledHoverModifier(action: action))
    }

    /// `onHover` that stays silent when the pointer is over a floating side panel.
    func onUnoccludedHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(UnoccludedHoverModifier(action: action))
    }
}
