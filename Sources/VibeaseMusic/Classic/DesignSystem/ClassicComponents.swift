// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

// MARK: - Skeletons

struct ClassicSkeletonView: View {
    var cornerRadius: CGFloat = ClassicTheme.Radius.standard
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.quaternary.opacity(0.55))
            .opacity(reduceMotion ? 0.85 : (pulse ? 0.45 : 1.0))
            .onAppear {
                guard !reduceMotion, !pulse else { return }
                withAnimation(.easeInOut(duration: 1.0).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            }
            .onDisappear {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { pulse = false }
            }
    }
}

struct ClassicSkeletonCardView: View {
    var size: CGFloat = ClassicTheme.Layout.cardSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ClassicSkeletonView().frame(width: size, height: size)
            ClassicSkeletonView(cornerRadius: 4).frame(width: size * 0.8, height: 12)
            ClassicSkeletonView(cornerRadius: 4).frame(width: size * 0.5, height: 10)
        }
    }
}

struct ClassicSkeletonShelf: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ClassicSkeletonView(cornerRadius: 4).frame(width: 120, height: 20)
            HStack(spacing: 16) {
                ForEach(0..<6, id: \.self) { _ in
                    ClassicSkeletonCardView()
                }
            }
        }
    }
}

// MARK: - Staggered entrance

private enum ClassicAnimationCache {
    nonisolated(unsafe) static var animated = Set<String>()

    static func hasAnimated(_ key: String) -> Bool { animated.contains(key) }

    static func markAnimated(_ key: String) {
        if animated.count > 600 { animated.removeAll() }
        animated.insert(key)
    }
}

struct ClassicStaggeredAppearanceModifier: ViewModifier {
    let index: Int
    var itemID: String

    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .opacity(isVisible ? 1 : 0)
            .offset(y: isVisible ? 0 : 16)
            .onAppear {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    || ClassicAnimationCache.hasAnimated(itemID) {
                    isVisible = true
                    return
                }
                withAnimation(ClassicAnimation.snappy.delay(ClassicAnimation.stagger(for: index))) {
                    isVisible = true
                }
                ClassicAnimationCache.markAnimated(itemID)
            }
    }
}

extension View {
    func classicStaggeredAppearance(index: Int, id: String) -> some View {
        modifier(ClassicStaggeredAppearanceModifier(index: index, itemID: id))
    }
}

// MARK: - Section header

struct ClassicSectionHeader: View {
    let title: LocalizedStringKey
    var subtitle: String?
    var destination: Destination?
    var action: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            if let destination {
                NavigationLink(value: destination) {
                    headerTitleContent
                }
                .buttonStyle(.plain)
                .onUnoccludedHover { hovering in
                    withAnimation(ClassicAnimation.quick) { isHovering = hovering }
                }
            } else if let action {
                Button(action: action) {
                    headerTitleContent
                }
                .buttonStyle(.plain)
                .onUnoccludedHover { hovering in
                    withAnimation(ClassicAnimation.quick) { isHovering = hovering }
                }
            } else {
                Text(title)
                    .font(.title2.weight(.semibold))
            }
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var headerTitleContent: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.tertiary)
                .offset(x: isHovering ? 2 : 0)
        }
    }
}

// MARK: - Badges

struct ClassicPlayCountBadge: View {
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "play.fill")
                .font(.system(size: 8, weight: .bold))
            Text(Formatters.playCount(count))
                .font(.system(size: 10, weight: .semibold))
        }
        .foregroundStyle(.white.opacity(0.95))
        .shadow(color: .black.opacity(0.30), radius: 2, y: 0.5)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(Color(white: 0.08).opacity(0.52))
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.34), .white.opacity(0.10)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.6
                    )
                )
        )
    }
}

// MARK: - Hover play overlay

struct ClassicPlayOverlayButton: View {
    var size: CGFloat = 40
    let action: () -> Void

    var body: some View {
        LiquidGlassCircleButton(
            systemName: "play.fill",
            iconSize: size * 0.36,
            weight: .bold,
            diameter: size,
            iconOffset: CGSize(width: 1.5, height: 0),
            tone: .crystal,
            prominent: true,
            action: action
        )
    }
}

// MARK: - Marquee

/// Scrolls text horizontally when it overflows, with faded edges.
///
/// Text that fits is a plain `Text`. Overflowing text loops as a Core Animation
/// translation keyed to the string, so it keeps the display's refresh rate
/// without re-evaluating SwiftUI every frame, and a new title always restarts
/// from its first character.
struct ClassicMarqueeText: View {
    let text: String
    var font: Font = .system(size: 13, weight: .medium)
    var isActive: Bool = true

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let gap: CGFloat = 32

    private var overflows: Bool { containerWidth > 0 && textWidth > containerWidth + 1 }

    var body: some View {
        Color.clear
            .overlay(alignment: .leading) {
                if overflows, !reduceMotion {
                    MarqueeTicker(
                        identity: text,
                        distance: textWidth + gap,
                        isActive: isActive,
                        content: HStack(spacing: gap) {
                            label.fixedSize()
                            label.fixedSize()
                        }
                    )
                    .accessibilityElement()
                    .accessibilityLabel(text)
                } else {
                    label
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { containerWidth = $0 }
            .background(
                label
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
            )
    }

    private var label: some View {
        Text(text)
            .font(font)
            .lineLimit(1)
    }
}

private struct MarqueeTicker<Content: View>: NSViewRepresentable {
    let identity: String
    let distance: CGFloat
    let isActive: Bool
    let content: Content

    func makeNSView(context: Context) -> MarqueeTickerView {
        let view = MarqueeTickerView()
        update(view, context: context)
        return view
    }

    func updateNSView(_ view: MarqueeTickerView, context: Context) {
        update(view, context: context)
    }

    private func update(_ view: MarqueeTickerView, context: Context) {
        // A nested hosting view does not inherit foreground style or color scheme.
        view.setContent(AnyView(content.environment(\.self, context.environment)))
        view.run(identity: identity, distance: distance, isActive: isActive)
    }
}

private final class MarqueeTickerView: NSView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let fade = CAGradientLayer()
    private var identity: String?
    private var distance: CGFloat = 0
    private var wantsActive = true
    private var isWindowVisible = true
    private var windowObservers: [NSObjectProtocol] = []

    private let pointsPerSecond: Double = 24
    private let startDelay: Double = 1.6

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        host.wantsLayer = true
        host.sizingOptions = [.intrinsicContentSize]
        addSubview(host)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)
        fade.locations = [0, 0, 0.94, 1]
        layer?.mask = fade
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

    func setContent(_ content: AnyView) {
        host.rootView = content
        needsLayout = true
    }

    func run(identity: String, distance: CGFloat, isActive: Bool) {
        let geometryChanged = identity != self.identity || abs(distance - self.distance) > 0.5
        let activeChanged = wantsActive != isActive
        self.identity = identity
        self.distance = distance
        self.wantsActive = isActive
        if geometryChanged || activeChanged {
            updateAnimationState()
        }
    }

    override func layout() {
        super.layout()
        let size = host.fittingSize
        host.frame = NSRect(x: 0, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = bounds
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if let window {
            isWindowVisible = !NSApp.isHidden && window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
            installWindowObservers(for: window)
            updateAnimationState()
        } else {
            isWindowVisible = false
            stopAnimations()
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
        updateAnimationState()
    }

    private func stopAnimations() {
        host.layer?.removeAnimation(forKey: "marquee")
        fade.removeAnimation(forKey: "marquee")
    }

    private func updateAnimationState() {
        guard wantsActive, isWindowVisible, distance > 0, window != nil else {
            stopAnimations()
            return
        }
        restart()
    }

    private func restart() {
        guard let layer = host.layer, distance > 0, window != nil else { return }
        let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + startDelay

        let scroll = CABasicAnimation(keyPath: "transform.translation.x")
        scroll.fromValue = 0
        scroll.toValue = -distance
        scroll.duration = Double(distance) / pointsPerSecond
        scroll.beginTime = begin
        scroll.repeatCount = .infinity
        scroll.isRemovedOnCompletion = false
        scroll.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        layer.add(scroll, forKey: "marquee")

        // The leading edge only fades once the first character starts leaving.
        let lead = CABasicAnimation(keyPath: "locations")
        lead.fromValue = [0, 0, 0.94, 1]
        lead.toValue = [0, 0.06, 0.94, 1]
        lead.duration = 0.3
        lead.beginTime = begin
        lead.fillMode = .forwards
        lead.isRemovedOnCompletion = false
        lead.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
        fade.add(lead, forKey: "marquee")
    }
}
