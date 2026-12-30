import SwiftUI

/// Design tokens: radius, spacing, layout metrics.
enum ClassicTheme {
    enum Radius {
        static let badge: CGFloat = 4
        static let small: CGFloat = 6
        static let standard: CGFloat = 8
        static let large: CGFloat = 12
        static let panel: CGFloat = 20
        static let playerBar: CGFloat = 22
    }

    enum Layout {
        static let contentInset: CGFloat = 24
        static let cardSize: CGFloat = 160
        static let sidebarWidth: CGFloat = 220
        static let playerBarHeight: CGFloat = 62
        static let minWindowWidth: CGFloat = 1020
        static let minWindowHeight: CGFloat = 640
        static let defaultWindowWidth: CGFloat = 1200
        static let defaultWindowHeight: CGFloat = 780
    }
}

/// Motion tokens (mirrors kaset's `ClassicAnimation`).
enum ClassicAnimation {
    static let quick = Animation.easeOut(duration: 0.15)
    static let standard = Animation.easeInOut(duration: 0.25)
    static let smooth = Animation.easeInOut(duration: 0.35)
    static let spring = Animation.spring(response: 0.35, dampingFraction: 0.7)
    static let bouncy = Animation.spring(response: 0.4, dampingFraction: 0.6)
    static let snappy = Animation.spring(response: 0.25, dampingFraction: 0.8)

    static let staggerDelay = 0.04
    static let maxStaggerDelay = 0.4

    static func stagger(for index: Int) -> Double {
        min(Double(index) * staggerDelay, maxStaggerDelay)
    }
}

extension View {
    /// Match the sidebar: show the vertical indicator while scrolling or
    /// hovering over its track, rather than while hovering anywhere in the page.
    func classicHoverScrollIndicators() -> some View {
        thinAutoScrollIndicators(.vertical)
    }
}
