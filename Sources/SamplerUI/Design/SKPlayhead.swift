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
        private var link: CADisplayLink?

        init(color: NSColor) {
            super.init(frame: .zero)
            wantsLayer = true
            line.backgroundColor = color.cgColor
            line.isHidden = true
            layer?.addSublayer(line)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            link?.invalidate()
            link = nil
            guard window != nil else { return }
            let link = displayLink(target: self, selector: #selector(step))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        @objc private func step() {
            let next = position()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let next {
                line.isHidden = false
                line.frame = CGRect(x: (next * bounds.width).rounded(), y: 0, width: 1, height: bounds.height)
            } else if !line.isHidden {
                line.isHidden = true
            }
            CATransaction.commit()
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
