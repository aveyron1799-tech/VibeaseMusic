import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

enum SequencerPasteboard {
    static let pattern = NSPasteboard.PasteboardType("com.vibease.sampler.pattern")
}

/// Manages an `NSView.displayLink` without retaining the owning view.
@MainActor
final class DisplayLinkDriver {
    private final class Target: NSObject {
        var onTick: (() -> Void)?
        @objc func step(_ link: CADisplayLink) {
            onTick?()
        }
    }

    private let target = Target()
    private var link: CADisplayLink?
    private weak var hostView: NSView?
    private var wantsRunning = false

    init(onTick: @escaping @MainActor () -> Void) {
        target.onTick = {
            MainActor.assumeIsolated { onTick() }
        }
    }

    deinit {
        link?.invalidate()
    }

    func attach(to view: NSView) {
        hostView = view
        rebuildLink()
    }

    func detach() {
        link?.invalidate()
        link = nil
        hostView = nil
    }

    func setRunning(_ running: Bool) {
        wantsRunning = running
        if running, link == nil, hostView?.window != nil {
            rebuildLink()
        }
        link?.isPaused = !running
    }

    var isRunning: Bool {
        wantsRunning && link != nil && link?.isPaused == false
    }

    private func rebuildLink() {
        link?.invalidate()
        link = nil
        guard let view = hostView, view.window != nil else { return }
        let newLink = view.displayLink(target: target, selector: #selector(Target.step(_:)))
        newLink.isPaused = !wantsRunning
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }
}

enum SequencerFormat {
    static func colorSwatch(_ index: Int, size: CGFloat = 12) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            SK.padNSColor(index).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    static func durationString(bars: Int, bpm: Double) -> String {
        guard bars > 0, bpm > 0 else { return "00:00" }
        let totalSeconds = Int((Double(bars * 4) * 60.0 / bpm).rounded())
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    static func barBeatSixteenth(tick: Double, barOffset: Int = 0) -> String {
        let clamped = max(tick, 0)
        let ticksPerBar = Double(SamplerConstants.ticksPerBar)
        let ppq = Double(SamplerConstants.ppq)
        let sixteenth = Double(SamplerConstants.ppq / 4)
        let bar = barOffset + Int(floor(clamped / ticksPerBar)) + 1
        let inBar = clamped.truncatingRemainder(dividingBy: ticksPerBar)
        let beat = Int(floor(inBar / ppq)) + 1
        let sub = Int(floor(inBar.truncatingRemainder(dividingBy: ppq) / sixteenth)) + 1
        return String(format: "%02d.%d.%d", bar, beat, sub)
    }

    static func songBarOffset(project: SamplerProject, sectionIndex: Int, sectionRepeat: Int) -> Int {
        guard sectionIndex >= 0 else { return 0 }
        var bars = 0
        for index in 0..<min(sectionIndex, project.arrangement.count) {
            let section = project.arrangement[index]
            let patternBars = project.patterns.first { $0.id == section.patternID }?.bars ?? 1
            bars += patternBars * max(section.repeats, 1)
        }
        if sectionIndex < project.arrangement.count {
            let section = project.arrangement[sectionIndex]
            let patternBars = project.patterns.first { $0.id == section.patternID }?.bars ?? 1
            bars += max(sectionRepeat, 0) * patternBars
        }
        return bars
    }

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

extension CGFloat {
    /// Aligns a coordinate to whole pixels on 1x displays and physical pixels on Retina.
    func pixelAligned(scale: CGFloat) -> CGFloat {
        let s = Swift.max(scale, 1)
        return (self * s).rounded() / s
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Hardware-styled button that pops up an AppKit `NSMenu` directly underneath without
/// macOS SwiftUI `Menu`'s borderless chrome quirks or accent focus rings.
struct SKMenuKey<Label: View>: View {
    var isOn = false
    var light: Color = SK.ivory
    var height: CGFloat = SK.keyHeight
    var horizontalPadding: CGFloat = 8
    var isEnabled = true
    var helpText: LocalizedStringKey?
    let makeMenu: () -> NSMenu
    @ViewBuilder var label: () -> Label

    @State private var anchorBox = WeakViewBox()

    var body: some View {
        Button {
            guard isEnabled, let view = anchorBox.view else { return }
            let menu = makeMenu()
            menu.appearance = NSAppearance(named: .darkAqua)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
        } label: {
            label()
                .fixedSize()
        }
        .buttonStyle(.skKey(isOn: isOn, light: light, height: height, padding: horizontalPadding))
        .fixedSize()
        .disabled(!isEnabled)
        .background {
            MenuAnchorReader(box: anchorBox)
        }
        .modifier(OptionalHelpModifier(helpText: helpText))
    }
}

private final class WeakViewBox {
    weak var view: NSView?
}

private struct OptionalHelpModifier: ViewModifier {
    let helpText: LocalizedStringKey?
    func body(content: Content) -> some View {
        if let helpText { content.help(helpText) } else { content }
    }
}

private struct MenuAnchorReader: NSViewRepresentable {
    let box: WeakViewBox

    final class AnchorView: NSView {
        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        box.view = view
        return view
    }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        box.view = nsView
    }
}

/// Helper for building NSMenu items with closures on MainActor.
@MainActor
final class MenuItemAction: NSObject {
    private let handler: () -> Void
    init(_ handler: @escaping () -> Void) { self.handler = handler }
    @objc func invoke(_ sender: Any?) { handler() }
}

@MainActor
extension NSMenu {
    @discardableResult
    func addActionItem(title: String, checked: Bool = false, enabled: Bool = true,
                       image: NSImage? = nil, action: @escaping () -> Void) -> NSMenuItem {
        let target = MenuItemAction(action)
        let item = NSMenuItem(title: title, action: #selector(MenuItemAction.invoke(_:)), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        item.image = image
        addItem(item)
        return item
    }
}

/// Transparent background view that allows dragging the window from empty areas of the title bar
/// and reports whether the host window is currently in full screen.
struct TransportWindowBridge: NSViewRepresentable {
    var onFullScreenChange: (Bool) -> Void

    final class BridgeView: NSView {
        var onFullScreenChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override var mouseDownCanMoveWindow: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeObservers()
            guard let window else { return }
            onFullScreenChange?(window.styleMask.contains(.fullScreen))
            let center = NotificationCenter.default
            observers = [
                center.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreenChange?(true) }
                },
                center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreenChange?(true) }
                },
                center.addObserver(forName: NSWindow.willExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreenChange?(false) }
                },
                center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onFullScreenChange?(false) }
                },
            ]
        }

        private func removeObservers() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onFullScreenChange = onFullScreenChange
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        nsView.onFullScreenChange = onFullScreenChange
    }
}

/// Blocks window dragging on SwiftUI controls sitting in the title bar area.
struct WindowDragBlocker: NSViewRepresentable {
    final class Blocker: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Blocker { Blocker() }
    func updateNSView(_ nsView: Blocker, context: Context) {}
}

/// Places leading flush left, trailing flush right, and center as close to the horizontal
/// midpoint as possible without colliding with either side.
struct CenteredBarLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }
        let height = proposal.height ?? SK.topBarHeight
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let centerSize = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height))
        let trailingSize = subviews[2].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height))
        let maxLeading = max(bounds.width - centerSize.width - trailingSize.width - spacing * 2, 120)
        let leadingNatural = subviews[0].sizeThatFits(ProposedViewSize(width: maxLeading, height: bounds.height))
        let leadingWidth = min(leadingNatural.width, maxLeading)

        let leadingX = bounds.minX
        let trailingX = bounds.maxX - trailingSize.width
        let idealCenterX = bounds.midX - centerSize.width / 2
        let minCenterX = leadingX + leadingWidth + spacing
        let maxCenterX = trailingX - spacing - centerSize.width
        let centerX = min(max(idealCenterX, minCenterX), max(minCenterX, maxCenterX))

        subviews[0].place(
            at: CGPoint(x: leadingX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: leadingWidth, height: bounds.height)
        )
        subviews[1].place(
            at: CGPoint(x: centerX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: centerSize.width, height: bounds.height)
        )
        subviews[2].place(
            at: CGPoint(x: trailingX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: trailingSize.width, height: bounds.height)
        )
    }
}
