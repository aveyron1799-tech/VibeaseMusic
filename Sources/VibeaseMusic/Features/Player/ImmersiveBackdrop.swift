import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

// MARK: - SwiftUI entry point

/// Artwork-derived ambient backdrop for the immersive player surfaces.
///
/// The cover is blurred once into a tiny bitmap off the main thread. Everything
/// that moves afterwards is a slow render-server rotation, so an animated
/// backdrop on every display costs the app no per-frame work.
struct ImmersiveBackdrop: View {
    let artworkURL: String?
    var isDrifting = true

    @State private var artwork: ImmersiveBackdropArtwork?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(artworkURL: String?, isDrifting: Bool = true) {
        self.artworkURL = artworkURL
        self.isDrifting = isDrifting
        // Seeded so the very first frame already carries the artwork's colors.
        _artwork = State(initialValue: artworkURL.flatMap(ImmersiveBackdropArtwork.cached(for:)))
    }

    var body: some View {
        BackdropLayers(artwork: artwork, isDrifting: isDrifting && !reduceMotion)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: artworkURL) {
                guard let artworkURL else {
                    artwork = nil
                    return
                }
                let rendered = await ImmersiveBackdropArtwork.load(for: artworkURL)
                guard !Task.isCancelled, let rendered else { return }
                artwork = rendered
            }
    }
}

// MARK: - Offline rendering

final class ImmersiveBackdropArtwork: @unchecked Sendable {
    /// Fully blurred cover filling the stage.
    let field: CGImage
    /// The same colors with a radial falloff, layered over `field` for depth.
    let bloom: CGImage

    private init(field: CGImage, bloom: CGImage) {
        self.field = field
        self.bloom = bloom
    }

    private static let cache: NSCache<NSString, ImmersiveBackdropArtwork> = {
        let cache = NSCache<NSString, ImmersiveBackdropArtwork>()
        cache.countLimit = 60
        return cache
    }()
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let side = 128

    static func cached(for key: String) -> ImmersiveBackdropArtwork? {
        cache.object(forKey: key as NSString)
    }

    /// Renders from the player bar's thumbnail size, which is already cached for the
    /// playing track and more than enough detail for a full blur.
    static func load(for artworkURL: String) async -> ImmersiveBackdropArtwork? {
        if let ready = cached(for: artworkURL) { return ready }
        guard let url = artworkURL.resizedImageURL(side),
              let image = await ImageCache.shared.image(for: url),
              let cover = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            guard let artwork = make(from: cover) else { return nil }
            cache.setObject(artwork, forKey: artworkURL as NSString)
            return artwork
        }.value
    }

    private static func make(from cover: CGImage) -> ImmersiveBackdropArtwork? {
        let bytesPerRow = side * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * side)
        let thumbnail = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(cover, in: CGRect(x: 0, y: 0, width: side, height: side))
            return context.makeImage()
        }
        guard let thumbnail else { return nil }

        var luminance = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            luminance += 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                + 0.0722 * Double(pixels[index + 2])
        }
        luminance /= Double(side * side) * 255
        // White lyrics must stay readable over any cover, so bright artwork is
        // brought down to a common ceiling while dark artwork keeps its mood.
        let gain = CGFloat(min(1.0, 0.30 / max(luminance, 0.01)))

        let extent = CGRect(x: 0, y: 0, width: side, height: side)
        let blur = CIFilter.gaussianBlur()
        blur.inputImage = CIImage(cgImage: thumbnail).clampedToExtent()
        blur.radius = 17
        let color = CIFilter.colorControls()
        color.inputImage = blur.outputImage
        color.saturation = 1.32
        color.contrast = 1.02
        color.brightness = 0
        let exposure = CIFilter.colorMatrix()
        exposure.inputImage = color.outputImage
        exposure.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        exposure.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
        exposure.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
        guard let toned = exposure.outputImage?.cropped(to: extent) else { return nil }

        let falloff = CIFilter.radialGradient()
        falloff.center = CGPoint(x: side / 2, y: side / 2)
        falloff.radius0 = Float(side) * 0.06
        falloff.radius1 = Float(side) * 0.49
        falloff.color0 = .white
        falloff.color1 = CIColor(red: 0, green: 0, blue: 0, alpha: 1)
        let mask = CIFilter.blendWithMask()
        mask.inputImage = toned
        mask.backgroundImage = CIImage(color: .clear).cropped(to: extent)
        mask.maskImage = falloff.outputImage?.cropped(to: extent)

        guard let field = context.createCGImage(toned, from: extent),
              let bloomImage = mask.outputImage,
              let bloom = context.createCGImage(bloomImage, from: extent) else { return nil }
        return ImmersiveBackdropArtwork(field: field, bloom: bloom)
    }
}

// MARK: - Layers

private struct BackdropLayers: NSViewRepresentable {
    let artwork: ImmersiveBackdropArtwork?
    let isDrifting: Bool

    func makeNSView(context: Context) -> BackdropLayerView {
        let view = BackdropLayerView()
        view.setArtwork(artwork, animated: false)
        view.setDrifting(isDrifting)
        return view
    }

    func updateNSView(_ view: BackdropLayerView, context: Context) {
        view.setArtwork(artwork, animated: true)
        view.setDrifting(isDrifting)
    }
}

private final class BackdropLayerView: NSView {
    private let drift = CALayer()
    private let field = CALayer()
    private let bloom = CALayer()
    private let shade = CAGradientLayer()
    private let vignette = CAGradientLayer()
    private let grain = CALayer()
    private var artwork: ImmersiveBackdropArtwork?
    private var wantsDrifting = true
    private var isWindowVisible = true
    private var isEffectivelyDrifting = true
    private var windowObservers: [NSObjectProtocol] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = true
        layer.isOpaque = true
        layer.backgroundColor = CGColor(gray: 0.07, alpha: 1)

        for image in [field, bloom] {
            image.contentsGravity = .resize
            image.minificationFilter = .linear
            image.magnificationFilter = .linear
            drift.addSublayer(image)
        }
        bloom.opacity = 0.72

        shade.colors = [0.20, 0.10, 0.42].map { CGColor(gray: 0, alpha: $0) }
        shade.locations = [0, 0.45, 1]
        // Layer space is bottom-up here, so the heavier end sits under the controls.
        shade.startPoint = CGPoint(x: 0.5, y: 1)
        shade.endPoint = CGPoint(x: 0.5, y: 0)

        vignette.type = .radial
        vignette.colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.34)]
        vignette.locations = [0.45, 1]
        vignette.startPoint = CGPoint(x: 0.5, y: 0.5)
        vignette.endPoint = CGPoint(x: 1.15, y: 1.15)

        if let pattern = Self.grainPatternColor {
            grain.backgroundColor = pattern
        }

        [drift, shade, vignette, grain].forEach(layer.addSublayer)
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

    func setArtwork(_ next: ImmersiveBackdropArtwork?, animated: Bool) {
        guard next !== artwork else { return }
        let isFirst = artwork == nil
        artwork = next
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (target, image) in [(field, next?.field), (bloom, next?.bloom)] {
            if animated, window != nil {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = isFirst ? 0.35 : 1.4
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                target.add(transition, forKey: "artwork")
            }
            target.contents = image
        }
        CATransaction.commit()
    }

    func setDrifting(_ drifting: Bool) {
        wantsDrifting = drifting
        applyEffectiveDrift()
    }

    private func applyEffectiveDrift() {
        let effective = wantsDrifting && isWindowVisible && window != nil
        guard effective != isEffectivelyDrifting else { return }
        isEffectivelyDrifting = effective
        // Freeze in place rather than removing the rotation, so resuming never jumps.
        if effective {
            let paused = drift.timeOffset
            drift.speed = 1
            drift.timeOffset = 0
            drift.beginTime = 0
            drift.beginTime = drift.convertTime(CACurrentMediaTime(), from: nil) - paused
        } else {
            let now = drift.convertTime(CACurrentMediaTime(), from: nil)
            drift.speed = 0
            drift.timeOffset = now
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if let window {
            isWindowVisible = !NSApp.isHidden && window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
            installWindowObservers(for: window)
            startDrift()
        } else {
            isWindowVisible = false
        }
        applyEffectiveDrift()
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
        applyEffectiveDrift()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drift.frame = bounds
        // Large enough that no corner is exposed at any rotation.
        let diagonal = hypot(bounds.width, bounds.height) * 1.08
        field.bounds = CGRect(x: 0, y: 0, width: diagonal, height: diagonal)
        field.position = CGPoint(x: bounds.midX, y: bounds.midY)
        let glow = max(bounds.width, bounds.height) * 1.05
        bloom.bounds = CGRect(x: 0, y: 0, width: glow, height: glow)
        bloom.position = CGPoint(x: bounds.width * 0.30, y: bounds.height * 0.62)
        // Rotating around an off-center anchor makes the glow travel instead of spin.
        bloom.anchorPoint = CGPoint(x: 0.42, y: 0.56)
        shade.frame = bounds
        vignette.frame = bounds
        grain.frame = bounds
        CATransaction.commit()
    }

    private func startDrift() {
        for (target, duration, direction) in [(field, 170.0, 1.0), (bloom, 110.0, -1.0)]
        where target.animation(forKey: "drift") == nil {
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = 0
            rotation.toValue = direction * 2 * Double.pi
            rotation.duration = duration
            rotation.repeatCount = .infinity
            rotation.isRemovedOnCompletion = false
            // Blurred 170s/110s rotations step < 0.2 deg/frame at 15 fps — halves full-screen GPU fill rate.
            rotation.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 20, preferred: 15)
            target.add(rotation, forKey: "drift")
        }
    }

    // MARK: Grain

    private static let grainPatternColor: CGColor? = {
        let side = 256
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let value: UInt8 = Bool.random(using: &generator) ? 255 : 0
            let alpha = UInt8.random(in: 0...5, using: &generator)
            let premultiplied = UInt8(Int(value) * Int(alpha) / 255)
            pixels[index] = premultiplied
            pixels[index + 1] = premultiplied
            pixels[index + 2] = premultiplied
            pixels[index + 3] = alpha
        }
        guard let cg = CGContext(
            data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )?.makeImage() else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: 128, height: 128))
        return NSColor(patternImage: image).cgColor
    }()
}
