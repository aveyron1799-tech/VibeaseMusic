import AppKit
import SwiftUI

/// A vertical line that follows a position polled once per display frame. SwiftUI never sees
/// the changing value.
struct SKPlayhead: NSViewRepresentable {
    var color: NSColor = NSColor(hex: 0xEC4949)
    /// 0...1 across the view, or `nil` to hide.
    let position: () -> Double?

    final class Line: NSView {
        var position: () -> Double? = { nil }
        private let line = CALayer()
        private var driver: DisplayLinkDriver?
        private var lastX: CGFloat = .nan

        init(color: NSColor) {
            super.init(frame: .zero)
            wantsLayer = true
            line.backgroundColor = color.cgColor
            line.isHidden = true
            layer?.addSublayer(line)
            driver = DisplayLinkDriver(preferredFPS: 60) { [weak self] in
                self?.step()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                driver?.attach(to: self)
                driver?.setRunning(true)
            } else {
                driver?.detach()
            }
        }

        private func step() {
            let next = position()
            if let next {
                let x = (next * bounds.width).rounded()
                guard line.isHidden || x != lastX || line.bounds.height != bounds.height else { return }
                lastX = x
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                line.isHidden = false
                line.frame = CGRect(x: x, y: 0, width: 1, height: bounds.height)
                CATransaction.commit()
            } else if !line.isHidden {
                lastX = .nan
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                line.isHidden = true
                CATransaction.commit()
            }
        }
    }

    func makeNSView(context: Context) -> Line {
        let view = Line(color: color)
        view.position = position
        return view
    }

    func updateNSView(_ view: Line, context: Context) { view.position = position }

    static func dismantleNSView(_ view: Line, coordinator: ()) { view.position = { nil } }
}
