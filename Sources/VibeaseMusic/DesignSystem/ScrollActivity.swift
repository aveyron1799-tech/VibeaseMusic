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

private struct SettledHoverModifier: ViewModifier {
    let action: (Bool) -> Void
    @State private var isInside = false

    func body(content: Content) -> some View {
        content.onContinuousHover { phase in
            switch phase {
            case .active:
                guard !isInside, !ScrollActivity.isScrolling else { return }
                isInside = true
                action(true)
            case .ended:
                guard isInside else { return }
                isInside = false
                action(false)
            }
        }
    }
}

extension View {
    /// `onHover` that ignores rows and cards merely passing under a resting
    /// pointer. Each would otherwise start and cancel its hover animation, which
    /// adds work to exactly the frames that are busiest.
    func onSettledHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(SettledHoverModifier(action: action))
    }
}
