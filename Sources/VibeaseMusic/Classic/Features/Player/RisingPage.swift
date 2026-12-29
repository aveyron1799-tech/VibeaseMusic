import AppKit
import SwiftUI

/// Slides a full-window page up over the content beneath it, and back down.
///
/// A SwiftUI `.move` transition repositions every platform view inside the page
/// from the main thread on each frame, so whenever a frame is late the cover,
/// title and lyrics visibly drift apart. Here the page is laid out once at its
/// final position and moves as a single layer in the render server.
///
/// The page lives in its own hosting view, so `content` has to inject whatever
/// environment it reads. Forwarding `EnvironmentValues` wholesale is not an option:
/// each refresh would overwrite the color scheme the page sets for itself.
struct RisingPage<Content: View>: NSViewRepresentable {
    let isPresented: Bool
    /// Rounds the page's leading edge while it travels.
    var cornerRadius: CGFloat = 0
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> RisingPageView {
        RisingPageView()
    }

    func updateNSView(_ view: RisingPageView, context: Context) {
        let animated = !context.transaction.disablesAnimations
        if isPresented {
            view.present(AnyView(content()), cornerRadius: cornerRadius, animated: animated)
        } else {
            view.dismiss(cornerRadius: cornerRadius, animated: animated)
        }
    }
}

final class RisingPageView: NSView {
    private var page: NSHostingView<AnyView>?
    /// Carries the motion, so the hosting view's own layer is never touched.
    private let carrier = NSView()
    private var isPresented = false
    private var generation = 0
    /// Page color continued below the page, for the spring's slight overshoot.
    private let overscan: CGFloat = 16

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        carrier.wantsLayer = true
        carrier.layer?.cornerCurve = .continuous
        carrier.layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        carrier.layer?.backgroundColor = CGColor(gray: 0.07, alpha: 1)
        carrier.isHidden = true
        addSubview(carrier)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present(_ content: AnyView, cornerRadius: CGFloat, animated: Bool) {
        if let page {
            page.rootView = content
        } else {
            let page = NSHostingView(rootView: content)
            page.safeAreaRegions = []
            page.sizingOptions = []
            page.autoresizingMask = [.width, .height]
            carrier.frame = restingFrame
            page.frame = NSRect(x: 0, y: overscan, width: bounds.width, height: bounds.height)
            carrier.addSubview(page)
            self.page = page
        }
        guard !isPresented else { return }
        isPresented = true
        carrier.isHidden = false
        move(cornerRadius: cornerRadius, response: 0.32, animated: animated)
    }

    func dismiss(cornerRadius: CGFloat, animated: Bool) {
        guard isPresented else { return }
        isPresented = false
        move(cornerRadius: cornerRadius, response: 0.28, animated: animated)
    }

    private var restingFrame: NSRect { frame(raised: isPresented) }

    private func frame(raised: Bool) -> NSRect {
        NSRect(x: 0, y: (raised ? 0 : -bounds.height) - overscan,
               width: bounds.width, height: bounds.height + overscan)
    }

    /// Jumps the real geometry to its destination and lets an additive spring cover
    /// the distance. Reversing midway blends the two springs instead of restarting.
    private func move(cornerRadius: CGFloat, response: TimeInterval, animated: Bool) {
        generation += 1
        let current = generation
        guard animated, window != nil, bounds.height > 1, let layer = carrier.layer else {
            carrier.layer?.removeAllAnimations()
            carrier.frame = restingFrame
            settle()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == current else { return }
                self.settle()
            }
        }
        layer.masksToBounds = cornerRadius > 0
        layer.cornerRadius = cornerRadius
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            carrier.frame = frame(raised: true)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? (isPresented ? 0 : 1)
            fade.toValue = isPresented ? 1 : 0
            fade.duration = 0.2
            layer.opacity = isPresented ? 1 : 0
            layer.add(fade, forKey: "fade")
        } else {
            let origin = frame(raised: !isPresented)
            carrier.frame = restingFrame
            // The touch of bounce trims the long tail of a critically damped spring,
            // which reads as the page hesitating just short of the edge.
            let spring = CASpringAnimation(perceptualDuration: response, bounce: 0.12)
            spring.keyPath = "position.y"
            spring.isAdditive = true
            spring.fromValue = origin.minY - restingFrame.minY
            spring.toValue = 0
            spring.duration = spring.settlingDuration
            spring.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            layer.add(spring, forKey: nil)
        }
        CATransaction.commit()
    }

    private func settle() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        carrier.layer?.masksToBounds = false
        carrier.layer?.cornerRadius = 0
        carrier.layer?.opacity = 1
        if !isPresented {
            page?.removeFromSuperview()
            page = nil
            carrier.isHidden = true
        }
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        guard carrier.frame != restingFrame else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        carrier.frame = restingFrame
        CATransaction.commit()
    }

    // MARK: Events

    /// Nothing under the page may react while it is up, and everything may as soon
    /// as it starts leaving.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isPresented else { return nil }
        return super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
}
