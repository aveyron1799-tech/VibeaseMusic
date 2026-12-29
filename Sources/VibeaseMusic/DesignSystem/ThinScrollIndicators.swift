import AppKit
import SwiftUI

/// Keep AppKit's scroll interaction and automatic fade while drawing a
/// constant-width vertical knob, even when AppKit expands its hover target.
private final class ThinOverlayScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { self == ThinOverlayScroller.self }

    private var pointerOnTrack = false
    private var isScrolling = false
    private var isTrackingKnob = false
    private var trackingArea: NSTrackingArea?
    private var scrollObserver: NSObjectProtocol?
    private var hideWork: DispatchWorkItem?
    private var lastOrigin: NSPoint = .zero
    private var lastScroll: CFTimeInterval = 0
    private static let hideDelay: CFTimeInterval = 0.8

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        hideWork?.cancel()
    }

    func observeScrolling(in scrollView: NSScrollView) {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        let clipView = scrollView.contentView
        lastOrigin = clipView.bounds.origin
        clipView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
        ) { [weak self, weak clipView] _ in
            guard let self, let clipView else { return }
            let origin = clipView.bounds.origin
            guard origin != self.lastOrigin else { return }
            self.lastOrigin = origin
            MainActor.assumeIsolated { ScrollActivity.tick() }
            self.showWhileScrolling()
        }
    }

    private func showWhileScrolling() {
        lastScroll = CACurrentMediaTime()
        guard !isScrolling else { return }
        isScrolling = true
        needsDisplay = true
        scheduleHide(after: Self.hideDelay)
    }

    /// One pending check that re-arms itself, rather than a new timer per scroll tick.
    private func scheduleHide(after delay: CFTimeInterval) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let remaining = Self.hideDelay - (CACurrentMediaTime() - self.lastScroll)
            if remaining > 0.02 {
                self.scheduleHide(after: remaining)
            } else {
                self.isScrolling = false
                self.needsDisplay = true
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func updateTrackingAreas() {
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        pointerOnTrack = true
        needsDisplay = true
        super.mouseEntered(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        pointerOnTrack = false
        needsDisplay = true
        super.mouseExited(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        isTrackingKnob = true
        needsDisplay = true
        defer {
            isTrackingKnob = false
            needsDisplay = true
        }
        super.mouseDown(with: event)
    }

    override func drawKnob() {
        guard pointerOnTrack || isScrolling || isTrackingKnob else { return }
        let knob = rect(for: .knob)
        guard !knob.isEmpty else { return }
        let vertical = bounds.height > bounds.width
        let verticalWidth: CGFloat = 6.5
        let visibleKnob: NSRect
        if vertical {
            let insetX = max(0, (knob.width - verticalWidth) / 2)
            visibleKnob = knob.insetBy(dx: insetX, dy: 0)
        } else {
            visibleKnob = knob.insetBy(dx: 0, dy: knob.height * 0.25)
        }
        let radius = min(visibleKnob.width, visibleKnob.height) / 2
        NSColor.labelColor.withAlphaComponent(pointerOnTrack || isTrackingKnob ? 0.55 : 0.42).setFill()
        NSBezierPath(roundedRect: visibleKnob, xRadius: radius, yRadius: radius).fill()
    }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        // Keep the track transparent; AppKit still owns the hit target and fade.
    }
}

enum ThinScrollAxis { case vertical, horizontal }

private struct ThinScrollIndicatorInstaller: NSViewRepresentable {
    let axis: ThinScrollAxis

    func makeNSView(context: Context) -> InstallerView {
        let view = InstallerView()
        view.axis = axis
        return view
    }

    func updateNSView(_ view: InstallerView, context: Context) {
        view.axis = axis
        if !view.isInstalled {
            view.scheduleInstall()
        } else {
            view.enforceOverlayStyle()
        }
    }

    final class InstallerView: NSView {
        var axis: ThinScrollAxis = .vertical
        private weak var configuredScrollView: NSScrollView?
        private var styleObserver: NSObjectProtocol?
        private var scrollerStyleKVO: NSKeyValueObservation?
        private var scrollerInstanceKVO: NSKeyValueObservation?
        private var pendingRetries: [DispatchWorkItem] = []

        deinit {
            if let styleObserver { NotificationCenter.default.removeObserver(styleObserver) }
            scrollerStyleKVO?.invalidate()
            scrollerInstanceKVO?.invalidate()
            cancelPendingRetries()
        }

        var isInstalled: Bool {
            guard let window, let configuredScrollView, configuredScrollView.window === window else {
                return false
            }
            let scroller = axis == .vertical ? configuredScrollView.verticalScroller
                                             : configuredScrollView.horizontalScroller
            return scroller is ThinOverlayScroller && configuredScrollView.scrollerStyle == .overlay
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            installStyleObserverIfNeeded()
            if window != nil {
                install()
                scheduleInstall()
            } else {
                cancelPendingRetries()
            }
        }

        override func layout() {
            super.layout()
            if window != nil {
                if !isInstalled {
                    install()
                } else {
                    enforceOverlayStyle()
                }
            }
        }

        private func cancelPendingRetries() {
            for item in pendingRetries { item.cancel() }
            pendingRetries.removeAll()
        }

        func scheduleInstall() {
            cancelPendingRetries()
            // HostingScrollView is sometimes inserted into the AppKit tree a tick
            // after its `.background(...)` installer view; retry briefly until bound.
            for delay in [0.0, 0.05, 0.2] {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.window != nil else { return }
                    if !self.isInstalled {
                        self.install()
                    } else {
                        self.enforceOverlayStyle()
                    }
                }
                pendingRetries.append(work)
                if delay == 0 {
                    DispatchQueue.main.async(execute: work)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
            }
        }

        func enforceOverlayStyle() {
            guard let scrollView = configuredScrollView, scrollView.window != nil else { return }
            if scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
            }
            let scroller = axis == .vertical ? scrollView.verticalScroller
                                             : scrollView.horizontalScroller
            if !(scroller is ThinOverlayScroller) {
                attachThinScroller(to: scrollView)
            } else if scroller?.scrollerStyle != .overlay {
                scroller?.scrollerStyle = .overlay
            }
        }

        private func installStyleObserverIfNeeded() {
            guard styleObserver == nil else { return }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                // Dispatch async so this runs *after* AppKit's own
                // +[NSScrollerImpPair _updateAllScrollerImpPairsForNewRecommendedScrollerStyle:].
                DispatchQueue.main.async { [weak self] in
                    self?.enforceOverlayStyle()
                }
            }
        }

        private func observeScrollView(_ scrollView: NSScrollView) {
            scrollerStyleKVO?.invalidate()
            scrollerInstanceKVO?.invalidate()

            // Catch AppKit flipping scrollerStyle back to .legacy when a mouse is detected
            // after launch or during HID/system preference updates.
            scrollerStyleKVO = scrollView.observe(\.scrollerStyle, options: []) { [weak self] sv, _ in
                guard sv.scrollerStyle != .overlay else { return }
                DispatchQueue.main.async { [weak self, weak sv] in
                    guard let self, let sv, self.configuredScrollView === sv else { return }
                    self.enforceOverlayStyle()
                }
            }

            switch axis {
            case .vertical:
                scrollerInstanceKVO = scrollView.observe(\.verticalScroller, options: []) { [weak self] sv, _ in
                    guard !(sv.verticalScroller is ThinOverlayScroller) else { return }
                    DispatchQueue.main.async { [weak self, weak sv] in
                        guard let self, let sv, self.configuredScrollView === sv else { return }
                        self.enforceOverlayStyle()
                    }
                }
            case .horizontal:
                scrollerInstanceKVO = scrollView.observe(\.horizontalScroller, options: []) { [weak self] sv, _ in
                    guard !(sv.horizontalScroller is ThinOverlayScroller) else { return }
                    DispatchQueue.main.async { [weak self, weak sv] in
                        guard let self, let sv, self.configuredScrollView === sv else { return }
                        self.enforceOverlayStyle()
                    }
                }
            }
        }

        private func frameMatches(_ scrollViewFrame: NSRect, _ targetFrame: NSRect) -> Bool {
            let tolerance: CGFloat = 6
            return abs(scrollViewFrame.minX - targetFrame.minX) <= tolerance
                && abs(scrollViewFrame.minY - targetFrame.minY) <= tolerance
                && abs(scrollViewFrame.width - targetFrame.width) <= tolerance
                && abs(scrollViewFrame.height - targetFrame.height) <= tolerance
        }

        private func frameDiff(_ lhs: NSRect, _ rhs: NSRect) -> CGFloat {
            abs(lhs.minX - rhs.minX) + abs(lhs.minY - rhs.minY)
                + abs(lhs.width - rhs.width) + abs(lhs.height - rhs.height)
        }

        private func supportsAxis(_ scrollView: NSScrollView) -> Bool {
            switch axis {
            case .vertical: return scrollView.hasVerticalScroller || scrollView.verticalScroller != nil
            case .horizontal: return scrollView.hasHorizontalScroller || scrollView.horizontalScroller != nil
            }
        }

        private func findTargetScrollView() -> NSScrollView? {
            if let enclosing = enclosingScrollView {
                return enclosing
            }
            guard let window, let root = window.contentView else { return nil }
            let selfFrame = convert(bounds, to: nil)
            // Never guess a target before this installer view has been laid out;
            // otherwise a zero-rect probe can latch onto a full-bleed background ScrollView.
            guard selfFrame.width >= 1, selfFrame.height >= 1 else { return nil }

            // Fast path: SwiftUI places `.background(...)` immediately before the
            // ScrollView's PlatformContainer in the same parent view.
            if let host = superview, let container = host.superview,
               let hostIdx = container.subviews.firstIndex(of: host) {
                let nextIdx = hostIdx + 1
                if nextIdx < container.subviews.count {
                    let siblingMatches = allScrollViews(in: container.subviews[nextIdx]).filter { sv in
                        let frame = sv.convert(sv.bounds, to: nil)
                        return !frame.isEmpty && supportsAxis(sv) && frameMatches(frame, selfFrame)
                    }
                    if let best = siblingMatches.min(by: {
                        frameDiff($0.convert($0.bounds, to: nil), selfFrame)
                            < frameDiff($1.convert($1.bounds, to: nil), selfFrame)
                    }) {
                        return best
                    }
                }
            }

            // Walk upward from nearest enclosing container so nested/masked ScrollViews
            // match locally and never steal an unrelated background ScrollView.
            var cursor = superview?.superview
            while let ancestor = cursor {
                let matches = allScrollViews(in: ancestor).filter { sv in
                    let frame = sv.convert(sv.bounds, to: nil)
                    return !frame.isEmpty && supportsAxis(sv) && frameMatches(frame, selfFrame)
                }
                if let best = matches.min(by: {
                    frameDiff($0.convert($0.bounds, to: nil), selfFrame)
                        < frameDiff($1.convert($1.bounds, to: nil), selfFrame)
                }) {
                    return best
                }
                if ancestor === root { break }
                cursor = ancestor.superview
            }
            return nil
        }

        private func attachThinScroller(to scrollView: NSScrollView) {
            scrollView.scrollerStyle = .overlay
            switch axis {
            case .vertical:
                if !(scrollView.verticalScroller is ThinOverlayScroller) {
                    let scroller = ThinOverlayScroller()
                    scroller.scrollerStyle = .overlay
                    scrollView.verticalScroller = scroller
                    scrollView.hasVerticalScroller = true
                    scroller.observeScrolling(in: scrollView)
                } else {
                    scrollView.verticalScroller?.scrollerStyle = .overlay
                }
            case .horizontal:
                if !(scrollView.horizontalScroller is ThinOverlayScroller) {
                    let scroller = ThinOverlayScroller()
                    scroller.scrollerStyle = .overlay
                    scrollView.horizontalScroller = scroller
                    scrollView.hasHorizontalScroller = true
                    scroller.observeScrolling(in: scrollView)
                } else {
                    scrollView.horizontalScroller?.scrollerStyle = .overlay
                }
            }
        }

        private func install() {
            guard let window else { return }
            if let configuredScrollView, configuredScrollView.window === window {
                enforceOverlayStyle()
                if isInstalled {
                    cancelPendingRetries()
                    return
                }
            }
            guard let scrollView = findTargetScrollView() else { return }
            // Always force overlay style so legacy scrollbar gutters never shift row layout
            // (e.g. when a mouse is attached or after collapsing/expanding the sidebar).
            attachThinScroller(to: scrollView)
            if configuredScrollView !== scrollView {
                configuredScrollView = scrollView
                observeScrollView(scrollView)
            }
            cancelPendingRetries()
        }

        private func allScrollViews(in view: NSView) -> [NSScrollView] {
            var result: [NSScrollView] = []
            if let scrollView = view as? NSScrollView { result.append(scrollView) }
            for child in view.subviews { result += allScrollViews(in: child) }
            return result
        }
    }
}

extension View {
    func thinAutoScrollIndicators(_ axis: ThinScrollAxis) -> some View {
        background(ThinScrollIndicatorInstaller(axis: axis).ignoresSafeArea())
    }
}
