import AppKit
import SwiftUI

/// Mouse handling for continuous controls. SwiftUI gestures stop at the screen edge and
/// report no scroll wheel; a knob needs both.
struct SKDragSurface: NSViewRepresentable {
    struct Delta {
        /// Points since the last callback. Up and right are positive.
        var x: CGFloat
        var y: CGFloat
        /// Shift held: callers move a tenth as fast.
        var isFine: Bool
    }

    /// Hides the pointer and lets the drag run forever. Off for controls that follow the pointer.
    var capturesPointer = true
    var cursor: NSCursor = .arrow
    var onBegin: () -> Void = {}
    var onDrag: (Delta) -> Void
    var onEnd: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    /// Positive scrolls up.
    var onScroll: ((CGFloat, Bool) -> Void)?

    final class Surface: NSView {
        var configuration: SKDragSurface
        private var isDragging = false
        private var tracking: NSTrackingArea?

        init(_ configuration: SKDragSurface) {
            self.configuration = configuration
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // The window is movable by its background; controls must not drag it.
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: configuration.cursor) }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                configuration.onDoubleClick()
                return
            }
            isDragging = true
            configuration.onBegin()
            if configuration.capturesPointer {
                CGAssociateMouseAndMouseCursorPosition(0)
                NSCursor.hide()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard isDragging else { return }
            configuration.onDrag(Delta(x: event.deltaX, y: -event.deltaY,
                                       isFine: event.modifierFlags.contains(.shift)))
        }

        override func mouseUp(with event: NSEvent) { finish() }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            // A control removed mid-drag never gets mouseUp; the pointer must come back.
            if newWindow == nil { finish() }
        }

        private func finish() {
            guard isDragging else { return }
            isDragging = false
            if configuration.capturesPointer {
                CGAssociateMouseAndMouseCursorPosition(1)
                NSCursor.unhide()
            }
            configuration.onEnd()
        }

        override func scrollWheel(with event: NSEvent) {
            guard let onScroll = configuration.onScroll else { return super.scrollWheel(with: event) }
            let step = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 6
            guard step != 0, event.momentumPhase.isEmpty else { return }
            onScroll(step, event.modifierFlags.contains(.shift))
        }
    }

    func makeNSView(context: Context) -> Surface { Surface(self) }
    func updateNSView(_ view: Surface, context: Context) { view.configuration = self }
}
