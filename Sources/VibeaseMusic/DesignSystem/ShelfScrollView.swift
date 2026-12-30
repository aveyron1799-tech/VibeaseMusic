import AppKit
import SwiftUI

// MARK: - Horizontal shelf scroll controller

@MainActor
@Observable
final class ShelfScrollController {
    var canScrollLeft = false
    var canScrollRight = false
    weak var scrollView: ShelfNSScrollView?

    func scrollByPage(direction: Int) {
        scrollView?.scrollByPage(direction: direction)
    }

    func updateBounds(offset: CGFloat, maxOffset: CGFloat) {
        let left = offset > 2
        let right = maxOffset > 2 && offset < maxOffset - 2
        if canScrollLeft != left { canScrollLeft = left }
        if canScrollRight != right { canScrollRight = right }
    }
}

// MARK: - AppKit horizontal shelf scroll view

/// A horizontal shelf backed by `NSScrollView` so vertical wheel events
/// pass naturally to the outer page while horizontal paging stays buttery smooth.
struct ShelfScrollView<Content: View>: NSViewRepresentable {
    let contentHeight: CGFloat
    var controller: ShelfScrollController?
    let content: Content

    init(contentHeight: CGFloat, controller: ShelfScrollController? = nil, @ViewBuilder content: () -> Content) {
        self.contentHeight = contentHeight
        self.controller = controller
        self.content = content()
    }

    func makeNSView(context: Context) -> ShelfNSScrollView {
        let view = ShelfNSScrollView(contentHeight: contentHeight)
        view.controller = controller
        controller?.scrollView = view
        view.setContent(AnyView(content.frame(minHeight: contentHeight, alignment: .top).focusEffectDisabled()))
        return view
    }

    /// The shelf always fills the offered width at a fixed height. Answering
    /// directly keeps SwiftUI from measuring the hosted AppKit view (and the
    /// whole row of cards inside it) on every frame of a window or sidebar resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ShelfNSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: contentHeight)
    }

    func updateNSView(_ nsView: ShelfNSScrollView, context: Context) {
        nsView.contentHeight = contentHeight
        nsView.controller = controller
        controller?.scrollView = nsView
        // Hosted in its own NSHostingView, so it does not inherit the app-wide setting.
        nsView.setContent(AnyView(content.frame(minHeight: contentHeight, alignment: .top)
            .focusEffectDisabled()))
    }
}

final class ShelfNSScrollView: NSScrollView {
    var contentHeight: CGFloat
    weak var controller: ShelfScrollController?

    private var hostingView: ShelfHostingView?
    private var boundsObserver: NSObjectProtocol?

    init(contentHeight: CGFloat) {
        self.contentHeight = contentHeight
        super.init(frame: .zero)

        drawsBackground = false
        backgroundColor = .clear
        hasVerticalScroller = false
        hasHorizontalScroller = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none

        contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: contentView, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.notifyBounds()
            }
        }
    }

    deinit {
        if let boundsObserver {
            NotificationCenter.default.removeObserver(boundsObserver)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setContent(_ content: AnyView) {
        if let hostingView {
            hostingView.rootView = content
        } else {
            let hostingView = ShelfHostingView(rootView: content)
            // Frame-based: the document is sized from the cards' ideal width in
            // `updateDocumentSize`, so it needs no Auto Layout constraints.
            hostingView.sizingOptions = [.intrinsicContentSize]
            hostingView.translatesAutoresizingMaskIntoConstraints = true
            hostingView.onIntrinsicSizeChange = { [weak self] in self?.needsLayout = true }
            self.hostingView = hostingView
            documentView = hostingView
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        updateDocumentSize()
        notifyBounds()
    }

    var horizontalOffset: CGFloat {
        contentView.bounds.origin.x
    }

    var maxHorizontalOffset: CGFloat {
        max(0, (documentView?.frame.width ?? 0) - contentView.bounds.width)
    }

    func setHorizontalOffset(_ value: CGFloat) {
        let target = min(max(value, 0), maxHorizontalOffset)
        var origin = contentView.bounds.origin
        origin.x = target
        contentView.scroll(to: origin)
        reflectScrolledClipView(contentView)
        notifyBounds()
    }

    func scrollByPage(direction: Int) {
        guard direction != 0, maxHorizontalOffset > 0 else { return }
        let page = max(contentView.bounds.width * 0.85, 240)
        let target = min(max(horizontalOffset + CGFloat(direction) * page, 0),
                         maxHorizontalOffset)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.32
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            contentView.animator().setBoundsOrigin(
                NSPoint(x: target, y: contentView.bounds.origin.y)
            )
        }
    }

    private func notifyBounds() {
        controller?.updateBounds(offset: horizontalOffset, maxOffset: maxHorizontalOffset)
    }

    private func updateDocumentSize() {
        guard let hostingView else { return }
        // `intrinsicContentSize` is cached by SwiftUI until the cards change;
        // `fittingSize` would run a full Auto Layout pass on every layout.
        let width = max(contentView.bounds.width, hostingView.intrinsicContentSize.width)
        let height = max(contentHeight, contentView.bounds.height)
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        if hostingView.frame != frame {
            hostingView.frame = frame
        }
    }
}

final class ShelfHostingView: NSHostingView<AnyView> {
    var onIntrinsicSizeChange: (() -> Void)?
    private var pointerInside = false

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIntrinsicSizeChange?()
    }

    /// AppKit delivers `NSTrackingArea` events to embedded hosting views even
    /// when a sibling overlay (such as the lyrics or queue panel) sits on top.
    /// Gate pointer events against both window hit-testing and overlay panels
    /// so covered shelf cards never pop up their hover controls.
    private func isOccluded(at windowPoint: NSPoint) -> Bool {
        if OverlayPointerGuard.isOccludingPointer(in: window) {
            return true
        }
        guard let root = window?.contentView else { return false }
        // `NSView.hitTest(_:)` expects a point in the receiver's superview
        // (`NSThemeFrame`), not its own bounds. `root` is a flipped SwiftUI
        // hosting view, so converting into `root` inverted the Y axis and
        // falsely marked lower card regions (such as the play button) occluded.
        let pointInRootSuperview = root.superview?.convert(windowPoint, from: nil) ?? windowPoint
        guard let hit = root.hitTest(pointInRootSuperview) else { return false }
        return hit !== self && !hit.isDescendant(of: self)
    }

    override func mouseEntered(with event: NSEvent) {
        if isOccluded(at: event.locationInWindow) {
            if pointerInside {
                pointerInside = false
                super.mouseExited(with: event)
            }
            return
        }
        pointerInside = true
        super.mouseEntered(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        if isOccluded(at: event.locationInWindow) {
            if pointerInside {
                pointerInside = false
                super.mouseExited(with: event)
            }
            return
        }
        if !pointerInside {
            pointerInside = true
            super.mouseEntered(with: event)
        }
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        guard pointerInside else { return }
        pointerInside = false
        super.mouseExited(with: event)
    }
}
