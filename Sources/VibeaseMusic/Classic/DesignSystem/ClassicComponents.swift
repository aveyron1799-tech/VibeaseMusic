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
        .foregroundStyle(.white)
        .padding(.horizontal, 7)
        .padding(.vertical, 3.5)
        .background(.black.opacity(0.55), in: Capsule())
    }
}

struct ClassicVIPBadge: View {
    var body: some View {
        Text("VIP")
            .font(.system(size: 8.5, weight: .bold))
            .foregroundStyle(ClassicTheme.accent)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .stroke(ClassicTheme.accent.opacity(0.8), lineWidth: 1)
            )
    }
}

struct ClassicQualityTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(ClassicTheme.accent)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .overlay(
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .stroke(ClassicTheme.accent.opacity(0.7), lineWidth: 1)
            )
    }
}

// MARK: - Hover play overlay

struct ClassicPlayOverlayButton: View {
    var size: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.fill")
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: 1)
                .frame(width: size, height: size)
                .background(ClassicTheme.accent.opacity(0.92), in: Circle())
                .shadow(color: .black.opacity(0.3), radius: 8, y: 3)
        }
        .buttonStyle(.classicPressable)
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
        view.run(identity: identity, distance: distance)
    }
}

private final class MarqueeTickerView: NSView {
    private let host = NSHostingView(rootView: AnyView(EmptyView()))
    private let fade = CAGradientLayer()
    private var identity: String?
    private var distance: CGFloat = 0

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

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func setContent(_ content: AnyView) {
        host.rootView = content
        needsLayout = true
    }

    func run(identity: String, distance: CGFloat) {
        guard identity != self.identity || abs(distance - self.distance) > 0.5 else { return }
        self.identity = identity
        self.distance = distance
        restart()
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
        if window != nil { restart() }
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
        layer.add(scroll, forKey: "marquee")

        // The leading edge only fades once the first character starts leaving.
        let lead = CABasicAnimation(keyPath: "locations")
        lead.fromValue = [0, 0, 0.94, 1]
        lead.toValue = [0, 0.06, 0.94, 1]
        lead.duration = 0.3
        lead.beginTime = begin
        lead.fillMode = .forwards
        lead.isRemovedOnCompletion = false
        fade.add(lead, forKey: "marquee")
    }
}
