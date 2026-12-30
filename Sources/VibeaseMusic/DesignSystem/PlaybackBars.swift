import AppKit
import SwiftUI

/// "Now playing" level bars driven by repeating Core Animation.
///
/// SwiftUI's repeating `symbolEffect` and `TimelineView` re-render the whole
/// hosting view on the main thread for every frame. Inside a status item that is
/// far worse: with a second display attached AppKit lays out and re-snapshots the
/// item for the other menu bar on every change, which alone can saturate the main
/// thread and starve scrolling. Animations committed to the render server cost
/// the app nothing once they are running.
struct PlaybackBars: NSViewRepresentable {
    enum Motion {
        /// Bars keep the `waveform` glyph's silhouette while brightness sweeps across.
        case sweep
        /// Bars rise and fall like a level meter.
        case level
    }

    var motion: Motion
    var color: Color
    var barWidth: CGFloat
    var spacing: CGFloat
    /// Resting height of each bar in points.
    var heights: [CGFloat]
    var animating = true

    func makeNSView(context: Context) -> PlaybackBarsView {
        let view = PlaybackBarsView()
        update(view, context: context)
        return view
    }

    func updateNSView(_ view: PlaybackBarsView, context: Context) {
        update(view, context: context)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlaybackBarsView, context: Context) -> CGSize? {
        CGSize(
            width: barWidth * CGFloat(heights.count) + spacing * CGFloat(max(heights.count - 1, 0)),
            height: heights.max() ?? 0
        )
    }

    private func update(_ view: PlaybackBarsView, context: Context) {
        view.configure(
            motion: motion,
            color: color.resolve(in: context.environment).cgColor,
            barWidth: barWidth,
            spacing: spacing,
            heights: heights,
            animating: animating && !context.environment.accessibilityReduceMotion
        )
    }
}

extension PlaybackBars {
    /// Stand-in for the animated `waveform` symbol.
    static func waveform(color: Color, height: CGFloat = 12, animating: Bool = true) -> PlaybackBars {
        PlaybackBars(
            motion: .sweep,
            color: color,
            barWidth: max(1.2, height * 0.115),
            spacing: max(1.0, height * 0.105),
            heights: [0.26, 0.58, 1.0, 0.46, 0.80, 0.34].map { $0 * height },
            animating: animating
        )
    }
}

final class PlaybackBarsView: NSView {
    private struct Configuration: Equatable {
        var motion: PlaybackBars.Motion
        var color: CGColor
        var barWidth: CGFloat
        var spacing: CGFloat
        var heights: [CGFloat]
        var animating: Bool
    }

    private var configuration: Configuration?
    private var bars: [CALayer] = []
    private var windowObservers: [NSObjectProtocol] = []
    private var isWindowVisible = true

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(motion: PlaybackBars.Motion, color: CGColor, barWidth: CGFloat,
                   spacing: CGFloat, heights: [CGFloat], animating: Bool) {
        let next = Configuration(motion: motion, color: color, barWidth: barWidth,
                                 spacing: spacing, heights: heights, animating: animating)
        guard next != configuration else { return }
        configuration = next
        rebuild()
    }

    override func layout() {
        super.layout()
        positionBars()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if let window {
            // Status bar windows stay visible in the system menu bar; regular windows
            // should suspend repeating Core Animation when hidden, miniaturized, or occluded.
            let isStatusBar = window.level == .statusBar
            isWindowVisible = isStatusBar || (!NSApp.isHidden && window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible))
            if !isStatusBar {
                installWindowObservers(for: window)
            }
            startAnimations()
        } else {
            isWindowVisible = false
            for bar in bars { bar.removeAnimation(forKey: "playback") }
        }
    }

    private func installWindowObservers(for window: NSWindow) {
        let nc = NotificationCenter.default
        windowObservers = [
            nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            },
            nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            },
            nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            },
            nc.addObserver(forName: NSApplication.didHideNotification, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            },
            nc.addObserver(forName: NSApplication.didUnhideNotification, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisibility() }
            },
        ]
    }

    private func removeWindowObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }

    private func refreshVisibility() {
        guard let window else { return }
        let next = !NSApp.isHidden && window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        guard next != isWindowVisible else { return }
        isWindowVisible = next
        startAnimations()
    }

    private func rebuild() {
        guard let layer, let configuration else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if bars.count != configuration.heights.count {
            bars.forEach { $0.removeFromSuperlayer() }
            bars = configuration.heights.map { _ in CALayer() }
            bars.forEach(layer.addSublayer)
        }
        for bar in bars {
            bar.backgroundColor = configuration.color
            bar.cornerRadius = configuration.barWidth / 2
        }
        positionBars()
        CATransaction.commit()
        startAnimations()
    }

    private func positionBars() {
        guard let configuration else { return }
        let step = configuration.barWidth + configuration.spacing
        let total = step * CGFloat(bars.count) - configuration.spacing
        let originX = (bounds.width - total) / 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            let height = restingHeight(index, configuration)
            bar.bounds = CGRect(x: 0, y: 0, width: configuration.barWidth, height: height)
            bar.position = CGPoint(
                x: originX + step * CGFloat(index) + configuration.barWidth / 2,
                y: bounds.midY
            )
        }
        CATransaction.commit()
    }

    private func restingHeight(_ index: Int, _ configuration: Configuration) -> CGFloat {
        switch configuration.motion {
        case .sweep: return configuration.heights[index]
        case .level: return configuration.heights[index] * (configuration.animating ? 0.6 : 0.33)
        }
    }

    private func startAnimations() {
        guard let configuration else { return }
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "playback")
            guard configuration.animating, isWindowVisible, window != nil else { continue }
            bar.add(animation(for: index, configuration), forKey: "playback")
        }
    }

    private func animation(for index: Int, _ configuration: Configuration) -> CAAnimation {
        let animation: CAKeyframeAnimation
        switch configuration.motion {
        case .sweep:
            animation = CAKeyframeAnimation(keyPath: "opacity")
            animation.values = [0.36, 1.0, 0.36, 0.36]
            animation.keyTimes = [0, 0.18, 0.46, 1]
            animation.duration = 1.5
            animation.timeOffset = animation.duration * (1 - Double(index) / Double(max(bars.count, 1)) * 0.62)
        case .level:
            let height = configuration.heights[index]
            animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
            animation.values = [0.33, 0.92, 0.5, 1.0, 0.42, 0.78, 0.33].map { $0 * height }
            animation.duration = 1.25 + Double(index % 3) * 0.17
            animation.timeOffset = Double(index) * 0.37
        }
        animation.calculationMode = .cubic
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        // Cap render-server cadence to 15 fps so menu-bar & indicator animations
        // never force WindowServer / ProMotion displays into 60–120 Hz compositing.
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
        return animation
    }
}
