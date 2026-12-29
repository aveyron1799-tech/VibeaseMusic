import AppKit
import SwiftUI

// MARK: - Shared Liquid Glass Press Style

struct GlassPressStyle: ButtonStyle {
    var pressScale: CGFloat = 0.88
    var pressedOpacity: Double = 0.72

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressScale : 1.0)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.76), value: configuration.isPressed)
    }
}

// MARK: - Dual-Layer Specular Edge Lights (Volumetric Crystal Rim)

/// Signature two-layer prismatic specular rim used across Clear Liquid Glass
/// panels (menu bar player & redesigned Classic sidebar).
struct DualSpecularRim: View {
    enum Tone {
        /// Original menu bar smoked-crystal specular rim.
        case crystal
        /// Adaptive light/dark window rim (adds a delicate crisp hairline on bright light pages).
        case adaptive(ColorScheme)
    }

    let cornerRadius: CGFloat
    var tone: Tone = .crystal

    private var isLightCanvas: Bool {
        if case .adaptive(.light) = tone { return true }
        return false
    }

    private var isAdaptiveDark: Bool {
        if case .adaptive(.dark) = tone { return true }
        return false
    }

    var body: some View {
        ZStack {
            if isLightCanvas {
                // Strictly neutral hairline edge definition against bright window backgrounds
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: Color.black.opacity(0.065), location: 0.0),
                                .init(color: Color.black.opacity(0.095), location: 0.5),
                                .init(color: Color.black.opacity(0.115), location: 1.0),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.65
                    )
            }

            // Outer primary specular edge:
            // - .crystal (menu bar): vivid volumetric catch-light over busy desktop wallpapers
            // - .adaptive(.light): crisp neutral crystal edge
            // - .adaptive(.dark): subtle, restrained obsidian bevel that blends with dark chrome
            RoundedRectangle(cornerRadius: isLightCanvas ? cornerRadius - 0.5 : cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: outerEdgeStops,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isAdaptiveDark ? 0.8 : 0.95
                )
                .padding(isLightCanvas ? 0.5 : 0)

            // Secondary inset inner light (adds tangible optical glass thickness)
            RoundedRectangle(cornerRadius: max(0, cornerRadius - 1.5), style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        stops: innerEdgeStops,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: isAdaptiveDark ? 0.65 : 0.8
                )
                .padding(1.5)
        }
        .allowsHitTesting(false)
    }

    private var outerEdgeStops: [Gradient.Stop] {
        if isLightCanvas {
            return [
                .init(color: .white.opacity(0.98), location: 0.0),
                .init(color: .white.opacity(0.55), location: 0.28),
                .init(color: .white.opacity(0.24), location: 0.54),
                .init(color: .white.opacity(0.45), location: 0.78),
                .init(color: .white.opacity(0.88), location: 1.0),
            ]
        }
        if isAdaptiveDark {
            return [
                .init(color: .white.opacity(0.20), location: 0.0),
                .init(color: .white.opacity(0.08), location: 0.28),
                .init(color: .white.opacity(0.045), location: 0.54),
                .init(color: .white.opacity(0.07), location: 0.78),
                .init(color: .white.opacity(0.14), location: 1.0),
            ]
        }
        return [
            .init(color: .white.opacity(0.72), location: 0.0),
            .init(color: .white.opacity(0.18), location: 0.30),
            .init(color: Color(red: 0.78, green: 0.90, blue: 1.0).opacity(0.16), location: 0.52),
            .init(color: Color(red: 1.0, green: 0.82, blue: 0.96).opacity(0.22), location: 0.76),
            .init(color: .white.opacity(0.55), location: 1.0),
        ]
    }

    private var innerEdgeStops: [Gradient.Stop] {
        if isLightCanvas {
            return [
                .init(color: .white.opacity(0.58), location: 0.0),
                .init(color: .clear, location: 0.40),
                .init(color: .clear, location: 0.66),
                .init(color: .white.opacity(0.36), location: 1.0),
            ]
        }
        if isAdaptiveDark {
            return [
                .init(color: .white.opacity(0.075), location: 0.0),
                .init(color: .clear, location: 0.38),
                .init(color: .clear, location: 0.66),
                .init(color: .white.opacity(0.045), location: 1.0),
            ]
        }
        return [
            .init(color: .white.opacity(0.26), location: 0.0),
            .init(color: .clear, location: 0.42),
            .init(color: .clear, location: 0.64),
            .init(color: .white.opacity(0.18), location: 1.0),
        ]
    }
}

// MARK: - Hardware-Accelerated Analytical Panel Shadow

/// Casts a rounded-rect drop shadow using `CALayer.shadowPath` directly in
/// CoreAnimation, avoiding SwiftUI's expensive per-frame offscreen alpha
/// rasterization of glass panels and scroll views during resize or slide.
struct GlassPanelShadow: NSViewRepresentable {
    let cornerRadius: CGFloat
    var isVisible: Bool = true
    var isDark: Bool = false
    var radius: CGFloat? = nil
    var yOffset: CGFloat = 7

    final class ShadowView: NSView {
        var cornerRadius: CGFloat = 20
        var isVisible: Bool = true
        var isDark: Bool = false
        var shadowRadius: CGFloat = 18
        var yOffset: CGFloat = 7

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = false
            layer?.backgroundColor = nil
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            updateShadow()
        }

        func updateShadow() {
            guard let layer, !bounds.isEmpty else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let clamped = min(cornerRadius, min(bounds.width, bounds.height) / 2)
            layer.shadowPath = CGPath(
                roundedRect: bounds,
                cornerWidth: clamped,
                cornerHeight: clamped,
                transform: nil
            )
            layer.shadowColor = NSColor.black.cgColor
            layer.shadowOpacity = isVisible ? (isDark ? 0.36 : 0.11) : 0
            layer.shadowRadius = shadowRadius
            layer.shadowOffset = CGSize(width: 0, height: -yOffset)
            CATransaction.commit()
        }
    }

    func makeNSView(context: Context) -> ShadowView {
        let view = ShadowView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: ShadowView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: ShadowView) {
        view.cornerRadius = cornerRadius
        view.isVisible = isVisible
        view.isDark = isDark
        view.shadowRadius = radius ?? (isDark ? 20 : 18)
        view.yOffset = yOffset
        view.updateShadow()
    }
}

// MARK: - Clear Liquid Glass Panel Surface

/// Native macOS 26+ `Glass.clear` surface with matched tinting and graceful macOS 15 fallback.
struct ClearLiquidGlassBacking: View {
    let cornerRadius: CGFloat
    let tint: Color
    var interactive: Bool = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            Color.clear
                .glassEffect(
                    interactive ? .clear.tint(tint).interactive() : .clear.tint(tint),
                    in: shape
                )
                .allowsHitTesting(false)
        } else {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(tint))
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Album-Driven Diffused Mesh Gradient (弥散渐变)

struct DiffusedGlassGradientBackdrop: View {
    let palette: ArtworkDiffusedPalette
    let cornerRadius: CGFloat
    var meshOpacity: Double? = nil
    var highlightOpacity: Double? = nil
    var accentOpacity: Double? = nil

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let resolvedMesh = meshOpacity ?? (colorScheme == .dark ? 0.56 : 0.48)
        let resolvedHighlight = highlightOpacity ?? (colorScheme == .dark ? 0.30 : 0.34)
        let resolvedAccent = accentOpacity ?? (colorScheme == .dark ? 0.36 : 0.30)

        ZStack {
            // Smooth GPU-interpolated 3×3 Coons-patch diffused gradient
            MeshGradient(
                width: 3,
                height: 3,
                points: [
                    [0.0, 0.0], [0.52, 0.0], [1.0, 0.0],
                    [0.0, 0.48], [0.44, 0.54], [1.0, 0.46],
                    [0.0, 1.0], [0.56, 1.0], [1.0, 1.0],
                ],
                colors: [
                    palette.topLeft, palette.topMid, palette.topRight,
                    palette.midLeft, palette.center, palette.midRight,
                    palette.bottomLeft, palette.bottomMid, palette.bottomRight,
                ],
                smoothsColors: true
            )
            .opacity(resolvedMesh)

            // Soft upper-left diffused light orb
            RadialGradient(
                colors: [
                    palette.glowHighlight.opacity(resolvedHighlight),
                    .clear,
                ],
                center: UnitPoint(x: 0.16, y: 0.14),
                startRadius: 8,
                endRadius: 210
            )
            .blendMode(.plusLighter)

            // Soft lower-right jewel diffusion pool behind controls
            RadialGradient(
                colors: [
                    palette.glowAccent.opacity(resolvedAccent),
                    .clear,
                ],
                center: UnitPoint(x: 0.84, y: 0.86),
                startRadius: 12,
                endRadius: 220
            )
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}

// MARK: - Artwork Diffused Palette Extractor

struct ArtworkDiffusedPalette: Equatable, Sendable {
    var topLeft: Color
    var topMid: Color
    var topRight: Color
    var midLeft: Color
    var center: Color
    var midRight: Color
    var bottomLeft: Color
    var bottomMid: Color
    var bottomRight: Color
    var glowHighlight: Color
    var glowAccent: Color

    /// Default dreamy pearl-sapphire diffused aurora (also used for empty state & achromatic covers).
    static let fallback = ArtworkDiffusedPalette(
        topLeft: Color(hue: 0.56, saturation: 0.46, brightness: 0.72),
        topMid: Color(hue: 0.62, saturation: 0.38, brightness: 0.62),
        topRight: Color(hue: 0.72, saturation: 0.42, brightness: 0.64),
        midLeft: Color(hue: 0.58, saturation: 0.54, brightness: 0.56),
        center: Color(hue: 0.64, saturation: 0.52, brightness: 0.48),
        midRight: Color(hue: 0.74, saturation: 0.48, brightness: 0.50),
        bottomLeft: Color(hue: 0.61, saturation: 0.62, brightness: 0.44),
        bottomMid: Color(hue: 0.66, saturation: 0.56, brightness: 0.38),
        bottomRight: Color(hue: 0.76, saturation: 0.52, brightness: 0.42),
        glowHighlight: Color(hue: 0.54, saturation: 0.35, brightness: 0.90),
        glowAccent: Color(hue: 0.68, saturation: 0.58, brightness: 0.64)
    )

    private static let lock = NSLock()
    private nonisolated(unsafe) static var cache: [String: ArtworkDiffusedPalette] = [:]

    static func cached(for key: String) -> ArtworkDiffusedPalette? {
        lock.lock()
        defer { lock.unlock() }
        return cache[key]
    }

    private static func store(_ palette: ArtworkDiffusedPalette, for key: String) {
        lock.lock()
        defer { lock.unlock() }
        if cache.count > 120 { cache.removeAll() }
        cache[key] = palette
    }

    @MainActor
    static func extractAsync(from image: NSImage, cacheKey: String) async -> ArtworkDiffusedPalette {
        if let hit = cached(for: cacheKey) { return hit }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .fallback
        }
        let result = await Task.detached(priority: .utility) {
            compute(from: cg)
        }.value
        store(result, for: cacheKey)
        return result
    }

    private struct HSB {
        var h: Double
        var s: Double
        var b: Double
    }

    private static func compute(from cgImage: CGImage) -> ArtworkDiffusedPalette {
        let size = 16
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &buffer,
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return .fallback
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        func sampleRegion(xRange: Range<Int>, yRange: Range<Int>) -> HSB {
            var sinSum = 0.0, cosSum = 0.0, satSum = 0.0, brightSum = 0.0, weightSum = 0.0
            for y in yRange {
                for x in xRange {
                    let i = (y * size + x) * 4
                    let a = Double(buffer[i + 3]) / 255.0
                    let invA = a > 0.001 ? 1.0 / a : 0
                    let r = min(max(Double(buffer[i]) / 255.0 * invA, 0), 1)
                    let g = min(max(Double(buffer[i + 1]) / 255.0 * invA, 0), 1)
                    let b = min(max(Double(buffer[i + 2]) / 255.0 * invA, 0), 1)

                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    let delta = maxC - minC

                    var hue = 0.0
                    if delta > 0.0001 {
                        if maxC == r {
                            hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                        } else if maxC == g {
                            hue = (b - r) / delta + 2
                        } else {
                            hue = (r - g) / delta + 4
                        }
                        hue /= 6
                        if hue < 0 { hue += 1 }
                    }
                    let sat = maxC > 0.0001 ? delta / maxC : 0
                    let bright = maxC
                    // Favor rich mid-bright chromatic tones over flat black/white borders
                    let weight = max(sat * sat * (1.0 - abs(bright - 0.52)), 0.008)
                    let angle = hue * 2.0 * .pi
                    sinSum += sin(angle) * weight
                    cosSum += cos(angle) * weight
                    satSum += sat * weight
                    brightSum += bright * weight
                    weightSum += weight
                }
            }
            guard weightSum > 0 else { return HSB(h: 0.60, s: 0.40, b: 0.55) }
            var h = atan2(sinSum, cosSum) / (2.0 * .pi)
            if h < 0 { h += 1 }
            return HSB(h: h, s: satSum / weightSum, b: brightSum / weightSum)
        }

        let half = size / 2
        let qTL = sampleRegion(xRange: 0..<half, yRange: 0..<half)
        let qTR = sampleRegion(xRange: half..<size, yRange: 0..<half)
        let qBL = sampleRegion(xRange: 0..<half, yRange: half..<size)
        let qBR = sampleRegion(xRange: half..<size, yRange: half..<size)
        let whole = sampleRegion(xRange: 0..<size, yRange: 0..<size)

        // If the cover is essentially monochrome/B&W, fall back to the luminous pearl-sapphire aurora.
        if whole.s < 0.11 {
            return .fallback
        }

        func tuned(_ q: HSB, hueShift: Double = 0, minB: Double, maxB: Double, satBoost: Double = 1.38) -> Color {
            let baseH = q.s > 0.12 ? q.h : whole.h
            var h = (baseH + hueShift).truncatingRemainder(dividingBy: 1.0)
            if h < 0 { h += 1 }
            let s = min(max(max(q.s, whole.s * 0.72) * satBoost, 0.34), 0.76)
            let b = min(max(q.b * 0.92 + 0.16, minB), maxB)
            return Color(hue: h, saturation: s, brightness: b)
        }

        // Introduce subtle analogous hue drift across the 3×3 mesh so even single-color covers
        // diffuse into a rich multi-tone ambient gradient instead of a flat tint.
        let topLeft = tuned(qTL, hueShift: -0.04, minB: 0.56, maxB: 0.76)
        let topMid = tuned(whole, hueShift: 0.0, minB: 0.52, maxB: 0.70)
        let topRight = tuned(qTR, hueShift: 0.05, minB: 0.54, maxB: 0.74)

        let midLeft = tuned(qTL, hueShift: -0.02, minB: 0.44, maxB: 0.62)
        let center = tuned(whole, hueShift: 0.03, minB: 0.40, maxB: 0.58)
        let midRight = tuned(qTR, hueShift: 0.07, minB: 0.42, maxB: 0.60)

        let bottomLeft = tuned(qBL, hueShift: -0.05, minB: 0.34, maxB: 0.50, satBoost: 1.48)
        let bottomMid = tuned(whole, hueShift: 0.02, minB: 0.30, maxB: 0.46, satBoost: 1.45)
        let bottomRight = tuned(qBR, hueShift: 0.08, minB: 0.34, maxB: 0.52, satBoost: 1.50)

        let glowHighlight = tuned(qTL, hueShift: -0.03, minB: 0.76, maxB: 0.90, satBoost: 1.15)
        let glowAccent = tuned(qBR, hueShift: 0.09, minB: 0.52, maxB: 0.72, satBoost: 1.55)

        return ArtworkDiffusedPalette(
            topLeft: topLeft,
            topMid: topMid,
            topRight: topRight,
            midLeft: midLeft,
            center: center,
            midRight: midRight,
            bottomLeft: bottomLeft,
            bottomMid: bottomMid,
            bottomRight: bottomRight,
            glowHighlight: glowHighlight,
            glowAccent: glowAccent
        )
    }
}

// MARK: - Adaptive Monochrome Liquid Glass Player Controls

/// Strictly achromatic optical palette for Clear Liquid Glass player chrome,
/// aligning the main window's bottom player bar with the menu bar player's
/// zero-accent luminous control language across light and dark appearances.
struct LiquidGlassControlPalette {
    let isDark: Bool
    var diffused: Bool = false

    var base: Color { isDark ? .white : .black }

    var primaryOpacity: Double { isDark ? 0.96 : 0.88 }
    var secondaryOpacity: Double { isDark ? 0.72 : 0.56 }
    var restingIconOpacity: Double { isDark ? 0.62 : 0.54 }
    var activeIconOpacity: Double { isDark ? 0.98 : 0.92 }
    var hoverFillOpacity: Double { isDark ? 0.16 : 0.08 }

    var glyphShadowColor: Color {
        isDark ? .black.opacity(diffused ? 0.28 : 0.18) : .clear
    }
    var glyphShadowRadius: CGFloat { isDark ? (diffused ? 3 : 2) : 0 }

    var trackFill: Color {
        isDark ? Color.white.opacity(diffused ? 0.24 : 0.18)
               : Color.black.opacity(diffused ? 0.14 : 0.11)
    }
    var trackStroke: Color {
        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.07)
    }
    var progressFill: Color {
        isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.84)
    }
    var progressGlow: Color {
        isDark ? Color.white.opacity(0.24) : .clear
    }
    var knobFill: Color {
        isDark ? Color.white : Color.white
    }
    var knobBorder: Color {
        isDark ? Color.white.opacity(0.25) : Color.black.opacity(0.14)
    }
    var knobGlow: Color {
        isDark ? Color.white.opacity(0.38) : .clear
    }
    var knobShadow: Color {
        .black.opacity(isDark ? 0.26 : 0.20)
    }
}

/// Bare monochrome SF Symbol button with circular glass hover halo,
/// `GlassPressStyle` spring compression, and optional 3pt bottom active dot.
struct LiquidGlassBareGlyphButton: View {
    let systemName: String
    var size: CGFloat = 13.5
    var weight: Font.Weight = .medium
    var hitSize: CGFloat = 28
    var isActive: Bool = false
    var showActiveDot: Bool = false
    var disabled: Bool = false
    var prominent: Bool = false
    var diffused: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var palette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: colorScheme == .dark, diffused: diffused)
    }

    private var glyphOpacity: Double {
        if disabled { return 0.28 }
        if isActive { return palette.activeIconOpacity }
        let base = prominent ? palette.primaryOpacity : palette.restingIconOpacity
        return isHovering ? min(1.0, base + 0.20) : base
    }

    var body: some View {
        let p = palette
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(p.base.opacity(isHovering && !disabled ? p.hoverFillOpacity : 0))
                    .frame(width: hitSize, height: hitSize)

                Image(systemName: systemName)
                    .font(.system(size: size, weight: isActive ? .semibold : weight))
                    .foregroundStyle(p.base.opacity(glyphOpacity))
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 1)
                    .contentTransition(.symbolEffect(.replace))
                    .overlay(alignment: .bottom) {
                        if showActiveDot && isActive && !disabled {
                            Circle()
                                .fill(p.base.opacity(p.activeIconOpacity))
                                .shadow(color: p.glyphShadowColor, radius: 1.5, y: 0.5)
                                .frame(width: 3, height: 3)
                                .offset(y: 6)
                                .transition(.scale(scale: 0.3).combined(with: .opacity))
                        }
                    }
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .disabled(disabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isActive)
    }
}

/// Bare-glyph Play/Pause button matching the menu bar player's focal control:
/// zero solid filled circle, circular glass halo on hover, and spring press.
struct LiquidGlassPlayPauseButton: View {
    let isPlaying: Bool
    let isBuffering: Bool
    let enabled: Bool
    var size: CGFloat = 19.5
    var hitSize: CGFloat = 34
    var diffused: Bool = false
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var palette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: colorScheme == .dark, diffused: diffused)
    }

    var body: some View {
        let p = palette
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(p.base.opacity(isHovering && enabled ? (p.isDark ? 0.18 : 0.09) : 0))
                    .frame(width: hitSize, height: hitSize)

                if isBuffering && isPlaying {
                    ProgressView()
                        .controlSize(.small)
                        .tint(p.base.opacity(p.primaryOpacity))
                        .scaleEffect(0.74)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size, weight: .semibold))
                        .foregroundStyle(p.base.opacity(enabled ? p.activeIconOpacity : 0.30))
                        .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius + 0.5, y: 1)
                        .offset(x: isPlaying ? 0 : 1.5)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .disabled(!enabled)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
    }
}

/// Achromatic heart button with circular glass hover halo and `.symbolEffect(.bounce)`.
struct LiquidGlassHeartButton: View {
    let trackID: Int
    var size: CGFloat = 14
    var hitSize: CGFloat = 28
    var diffused: Bool = false

    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var palette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: colorScheme == .dark, diffused: diffused)
    }

    var body: some View {
        let p = palette
        let liked = account.isLiked(trackID)
        Button {
            Task { await account.toggleLike(trackID: trackID) }
        } label: {
            ZStack {
                Circle()
                    .fill(p.base.opacity(isHovering ? p.hoverFillOpacity : 0))
                    .frame(width: hitSize, height: hitSize)

                Image(systemName: liked ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .medium))
                    .foregroundStyle(
                        p.base.opacity(
                            liked ? p.activeIconOpacity
                                  : (isHovering ? p.primaryOpacity : p.restingIconOpacity)
                        )
                    )
                    .shadow(color: p.glyphShadowColor, radius: p.glyphShadowRadius, y: 1)
                    .symbolEffect(.bounce, value: liked)
            }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Circle())
        }
        .buttonStyle(GlassPressStyle())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering }
        }
        .help(liked ? String(localized: "取消喜欢") : String(localized: "喜欢"))
    }
}

/// Plump horizontal Liquid Glass slider matching the menu bar scrubber & volume bar:
/// inset grooved track + achromatic luminous fill + persistent rounded white knob.
struct LiquidGlassPlumpSlider: View {
    let fraction: Double
    var enabled: Bool = true
    var showKnob: Bool = true
    var restingTrackHeight: CGFloat = 4.5
    var activeTrackHeight: CGFloat = 6.0
    var restingKnobSize: CGFloat = 9.5
    var activeKnobSize: CGFloat = 11.5
    var hitHeight: CGFloat = 15
    var diffused: Bool = false
    let onDragChanged: (Double) -> Void
    let onDragEnded: (Double) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false
    @State private var isDragging = false

    private var palette: LiquidGlassControlPalette {
        LiquidGlassControlPalette(isDark: colorScheme == .dark, diffused: diffused)
    }

    var body: some View {
        let p = palette
        let clamped = min(max(fraction, 0), 1)
        let active = (isHovering || isDragging) && enabled
        let trackHeight = active ? activeTrackHeight : restingTrackHeight
        let knobSize = active ? activeKnobSize : restingKnobSize

        GeometryReader { geo in
            let width = geo.size.width
            let fillWidth = max(0, width * CGFloat(clamped))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(p.trackFill)
                    .overlay(
                        Capsule()
                            .strokeBorder(p.trackStroke, lineWidth: 0.5)
                    )
                    .frame(height: trackHeight)

                Capsule()
                    .fill(p.progressFill)
                    .shadow(color: p.progressGlow, radius: 2.5, y: 0)
                    .frame(width: fillWidth, height: trackHeight)

                if showKnob {
                    Circle()
                        .fill(p.knobFill)
                        .overlay(
                            Circle()
                                .strokeBorder(p.knobBorder, lineWidth: 0.5)
                        )
                        .shadow(color: p.knobGlow, radius: active ? 4.5 : 2.5, y: 0)
                        .shadow(color: p.knobShadow, radius: active ? 3 : 2, y: 1)
                        .frame(width: knobSize, height: knobSize)
                        .offset(
                            x: min(
                                max(0, fillWidth - knobSize / 2),
                                max(0, width - knobSize)
                            )
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: active)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard enabled, width > 0 else { return }
                        isDragging = true
                        let pct = min(max(Double(value.location.x / width), 0), 1)
                        onDragChanged(pct)
                    }
                    .onEnded { value in
                        defer { isDragging = false }
                        guard enabled, width > 0 else { return }
                        let pct = min(max(Double(value.location.x / width), 0), 1)
                        onDragEnded(pct)
                    }
            )
        }
        .frame(height: hitHeight)
        .onDisappear {
            isDragging = false
        }
    }
}
