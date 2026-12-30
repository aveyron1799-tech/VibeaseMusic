import AppKit
import SamplerCore
import SwiftUI

/// The rubber face of one pad. Plain AppKit layers: a hit must light on the next frame
/// without SwiftUI diffing the grid, and must sound on mouse down rather than up.
struct SKPadSurface: NSViewRepresentable {
    let session: SamplerSession
    let pad: Int
    var color: NSColor
    var isSelected: Bool
    var isLoaded: Bool
    var isMuted: Bool

    final class Surface: NSView, NSDraggingSource {
        private let base = CAGradientLayer()
        private let rim = CAShapeLayer()
        private let glow = CAGradientLayer()
        private let stripe = CALayer()
        private let selection = CAShapeLayer()
        private var token: UUID?
        private var configuration: SKPadSurface?
        private var isHeld = false
        private var didStartDrag = false
        private var isLongPressArmed = false
        private var mouseDownPoint: CGPoint = .zero
        private var longPressTimer: Timer?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            shadow = nil
            base.colors = [NSColor(hex: 0x3B3733).cgColor, NSColor(hex: 0x2D2A27).cgColor]
            base.cornerRadius = 9
            base.cornerCurve = .continuous
            base.borderWidth = 1
            base.borderColor = NSColor.black.withAlphaComponent(0.7).cgColor
            base.shadowColor = NSColor.black.cgColor
            base.shadowOpacity = 0.5
            base.shadowRadius = 3
            base.shadowOffset = CGSize(width: 0, height: 2.5)
            glow.type = .radial
            glow.startPoint = CGPoint(x: 0.5, y: 0.5)
            glow.endPoint = CGPoint(x: 1.1, y: 1.1)
            glow.cornerRadius = 9
            glow.cornerCurve = .continuous
            glow.masksToBounds = true
            glow.opacity = 0
            rim.fillColor = nil
            rim.strokeColor = NSColor.white.withAlphaComponent(0.1).cgColor
            rim.lineWidth = 1
            selection.fillColor = nil
            selection.lineWidth = 1.5
            selection.strokeColor = NSColor(hex: 0xF3EBDC).cgColor
            stripe.cornerRadius = 1.5
            for layer in [base, glow, rim, stripe, selection] { self.layer?.addSublayer(layer) }
            registerForDraggedTypes([SamplerPasteboard.sample, SamplerPasteboard.pad, .fileURL])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func apply(_ next: SKPadSurface) {
            let previous = configuration
            configuration = next
            if previous?.session !== next.session || previous?.pad != next.pad { subscribe() }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glow.colors = [next.color.withAlphaComponent(0.95).cgColor, next.color.withAlphaComponent(0.25).cgColor]
            stripe.backgroundColor = next.color.withAlphaComponent(next.isLoaded ? (next.isMuted ? 0.3 : 1) : 0.0).cgColor
            stripe.shadowColor = next.color.cgColor
            stripe.shadowOpacity = next.isLoaded && !next.isMuted ? 0.7 : 0
            stripe.shadowRadius = 4
            stripe.shadowOffset = .zero
            selection.isHidden = !next.isSelected
            CATransaction.commit()
        }

        private func subscribe() {
            unsubscribe()
            guard let configuration else { return }
            let pad = configuration.pad
            token = configuration.session.onHit { [weak self] hit in
                guard hit.pad == pad, !hit.isRelease else { return }
                self?.flash(hit.velocity)
            }
        }

        private func unsubscribe() {
            if let token { configuration?.session.removeHitHandler(token) }
            token = nil
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                cancelLongPress()
                letGo()
                unsubscribe()
            } else if token == nil {
                subscribe()
            }
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            base.frame = bounds
            base.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 9, cornerHeight: 9, transform: nil)
            glow.frame = bounds
            rim.frame = bounds
            rim.path = CGPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 8, cornerHeight: 8, transform: nil)
            selection.frame = bounds
            selection.path = CGPath(roundedRect: bounds.insetBy(dx: -2, dy: -2), cornerWidth: 11, cornerHeight: 11, transform: nil)
            stripe.frame = CGRect(x: 9, y: bounds.height - 8, width: bounds.width - 18, height: 3)
            CATransaction.commit()
        }

        private func flash(_ velocity: Double) {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.35 + 0.65 * velocity
            fade.toValue = 0
            fade.duration = 0.32
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            glow.add(fade, forKey: "flash")
        }

        // MARK: Mouse (Click to play & focus deck, Long-press or ⌘+drag to swap pads)

        override func mouseDown(with event: NSEvent) {
            guard let configuration else { return }
            cancelLongPress()
            didStartDrag = false
            mouseDownPoint = convert(event.locationInWindow, from: nil)
            configuration.session.selectPad(configuration.pad)
            // Command starts an instant silent drag to swap/copy the pad.
            guard !event.modifierFlags.contains(.command) else { return }

            let velocity = 1 - Double(min(max(mouseDownPoint.y / max(bounds.height, 1), 0), 1)) * 0.65
            isHeld = true
            configuration.session.hitPad(configuration.pad, velocity: velocity)
            configuration.session.focusDeck(forPad: configuration.pad)
            press(true)

            if configuration.isLoaded {
                let timer = Timer(timeInterval: 0.30, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.armLongPressDrag() }
                }
                RunLoop.main.add(timer, forMode: .common)
                longPressTimer = timer
            }
        }

        private func armLongPressDrag() {
            longPressTimer = nil
            guard isHeld, !didStartDrag, configuration?.isLoaded == true else { return }
            isLongPressArmed = true
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            liftForDrag(true)
            NSCursor.openHand.set()
        }

        private func cancelLongPress() {
            longPressTimer?.invalidate()
            longPressTimer = nil
            if isLongPressArmed {
                isLongPressArmed = false
                liftForDrag(false)
                NSCursor.arrow.set()
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let configuration, configuration.isLoaded, !didStartDrag else { return }
            let pt = convert(event.locationInWindow, from: nil)
            let distance = hypot(pt.x - mouseDownPoint.x, pt.y - mouseDownPoint.y)

            if event.modifierFlags.contains(.command) {
                guard distance >= 3 else { return }
                beginPadDrag(with: event, configuration: configuration)
                return
            }

            if isLongPressArmed {
                guard distance >= 4 else { return }
                cancelLongPress()
                letGo()
                beginPadDrag(with: event, configuration: configuration)
                return
            }

            // Moving far away before the long-press threshold cancels drag arming.
            if distance > 14 {
                cancelLongPress()
            }
        }

        private func beginPadDrag(with event: NSEvent, configuration: SKPadSurface) {
            didStartDrag = true
            let item = NSPasteboardItem()
            item.setString("\(configuration.pad)", forType: SamplerPasteboard.pad)
            let dragging = NSDraggingItem(pasteboardWriter: item)
            dragging.setDraggingFrame(bounds, contents: snapshot())
            beginDraggingSession(with: [dragging], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            cancelLongPress()
            letGo()
        }

        private func letGo() {
            guard isHeld, let configuration else { return }
            isHeld = false
            configuration.session.releasePad(configuration.pad)
            press(false)
        }

        private func press(_ down: Bool) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(down ? 0 : 0.14)
            base.shadowOpacity = down ? 0.15 : 0.5
            layer?.sublayerTransform = down ? CATransform3DMakeScale(0.982, 0.982, 1) : CATransform3DIdentity
            CATransaction.commit()
        }

        private func liftForDrag(_ lifted: Bool) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            base.shadowOpacity = lifted ? 0.72 : (isHeld ? 0.15 : 0.5)
            base.shadowRadius = lifted ? 7 : 3
            selection.strokeColor = lifted ? NSColor(hex: 0xF2A65A).cgColor : NSColor(hex: 0xF3EBDC).cgColor
            selection.lineWidth = lifted ? 2.2 : 1.5
            layer?.sublayerTransform = lifted
                ? CATransform3DMakeScale(1.03, 1.03, 1)
                : (isHeld ? CATransform3DMakeScale(0.982, 0.982, 1) : CATransform3DIdentity)
            CATransaction.commit()
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            didStartDrag = false
            cancelLongPress()
            NSCursor.arrow.set()
        }

        private func snapshot() -> NSImage? {
            guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
            cacheDisplay(in: bounds, to: bitmap)
            let image = NSImage(size: bounds.size)
            image.addRepresentation(bitmap)
            return image
        }

        // MARK: Drop

        private enum Drop { case sample(UUID), pad(Int), files([URL]) }

        private func drop(from info: NSDraggingInfo) -> Drop? {
            let board = info.draggingPasteboard
            // Samples dragged from the crate also carry a file for other apps; the identity wins here.
            if let text = board.string(forType: SamplerPasteboard.sample), let id = UUID(uuidString: text) { return .sample(id) }
            if let text = board.string(forType: SamplerPasteboard.pad), let source = Int(text) {
                return source == configuration?.pad ? nil : .pad(source)
            }
            let urls = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
                .filter(AudioFiles.canImport)
            return urls.isEmpty ? nil : .files(urls)
        }

        private func setDropTarget(_ active: Bool) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            glow.removeAnimation(forKey: "flash")
            glow.opacity = active ? 0.55 : 0
            CATransaction.commit()
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard drop(from: sender) != nil else { return [] }
            setDropTarget(true)
            return operation(sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            drop(from: sender) == nil ? [] : operation(sender)
        }

        private func operation(_ sender: NSDraggingInfo) -> NSDragOperation {
            if case .pad = drop(from: sender), !NSEvent.modifierFlags.contains(.option) { return .move }
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { setDropTarget(false) }
        override func draggingEnded(_ sender: NSDraggingInfo) { setDropTarget(false) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let configuration, let drop = drop(from: sender) else { return false }
            let session = configuration.session, pad = configuration.pad
            switch drop {
            case .sample(let id):
                guard let asset = session.library.asset(id) else { return false }
                // A sliced loop fills pads from here on; Option drops it whole.
                if asset.slices.isEmpty || NSEvent.modifierFlags.contains(.option) {
                    session.assign(asset, to: pad)
                } else {
                    session.assignSlices(of: asset, startingAt: pad)
                }
            case .pad(let source):
                if NSEvent.modifierFlags.contains(.option) { session.copyPad(source, to: pad) }
                else { session.swapPads(source, pad) }
            case .files(let urls):
                Task { await session.importFiles(urls, toPad: pad) }
            }
            session.selectPad(pad)
            return true
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? [.move, .copy] : []
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) { view.apply(self) }
}

/// Pasteboard types used for drags that stay inside the sampler.
enum SamplerPasteboard {
    static let pad = NSPasteboard.PasteboardType("com.vibease.sampler.pad")
    static let sample = NSPasteboard.PasteboardType("com.vibease.sampler.sample")
}
