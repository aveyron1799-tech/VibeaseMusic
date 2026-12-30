import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Core Animation showcase for the pulled record: ~300 pt square sleeve with a spring-animated
/// half-emerged vinyl disc whose grooves mirror `selectedAsset.overview`, spinning at 33⅓ RPM
/// with an animated tonearm and groove playhead during audition.
struct PulledRecordStageRepresentable: NSViewRepresentable {
    let session: SamplerSession
    let sleeve: RecordSleeve
    let selectedAsset: SampleAsset?
    let audition: CrateAuditionController
    let isAuditioningThisSleeve: Bool
    let reduceMotion: Bool
    let onReturn: () -> Void

    func makeNSView(context: Context) -> PulledRecordNSView {
        let view = PulledRecordNSView(session: session, audition: audition)
        apply(to: view)
        return view
    }

    func updateNSView(_ view: PulledRecordNSView, context: Context) {
        apply(to: view)
    }

    static func dismantleNSView(_ view: PulledRecordNSView, coordinator: ()) {
        view.teardown()
    }

    private func apply(to view: PulledRecordNSView) {
        view.onReturn = onReturn
        view.reduceMotion = reduceMotion
        view.configure(sleeve: sleeve, selectedAsset: selectedAsset, isAuditioning: isAuditioningThisSleeve)
    }
}

final class PulledRecordNSView: NSView, NSDraggingSource {
    private let session: SamplerSession
    private let audition: CrateAuditionController
    var onReturn: (() -> Void)?
    var reduceMotion = false

    private var currentSleeve: RecordSleeve?
    private var currentAsset: SampleAsset?
    private var isAuditioning = false
    private var isWindowHiddenOrMiniaturized = false

    // MARK: Core Animation layers

    private let vinylContainer = CALayer()
    private let vinylShadowLayer = CAShapeLayer()
    private let vinylDiscLayer = CALayer()
    private let vinylSheenLayer = CALayer()
    private let grooveProgressLayer = CAShapeLayer()

    private let sleeveContainer = CALayer()
    private let sleeveShadowLayer = CALayer()
    private let sleeveArtLayer = CALayer()
    private let sleeveWearLayer = CALayer()
    private let sleeveSheenLayer = CAGradientLayer()
    private let sleeveOpeningShadow = CAGradientLayer()

    // Precision tonearm pivoting from top-right gimbal onto the exposed vinyl grooves.
    private let armPivotBase = CAShapeLayer()
    private let armCounterweight = CAShapeLayer()
    private let armBeamLayer = CAShapeLayer()
    private let armHeadshellLayer = CAShapeLayer()
    private let stylusLampLayer = CAShapeLayer()

    // MARK: Interruptible spring & spin state (never in SwiftUI state)

    private var pullSpring: (value: Double, velocity: Double, target: Double) = (0, 0, 1)
    private var slideSpring: (value: Double, velocity: Double, target: Double) = (0, 0, 1)
    private var armSpring: (value: Double, velocity: Double, target: Double) = (0, 0, 0)
    private var vinylAngle: Double = 0 // radians
    private var lastProgress: Double?

    private var displayLink: CADisplayLink?
    private var windowObservers: [NSObjectProtocol] = []
    private var lastTimestamp: CFTimeInterval = 0
    private var lastSleeveID: String?
    private var lastDiscKey: String?
    private var cachedArt: ResolvedSleeveArt?
    private var discRenderTask: Task<Void, Never>?

    private var downPoint: NSPoint?
    private var didDrag = false
    private var sleeveFrameCache: CGRect = .zero

    /// 33⅓ RPM in radians per second.
    private static let rpm33RadiansPerSecond = (33.333333 / 60.0) * Double.pi * 2.0

    init(session: SamplerSession, audition: CrateAuditionController) {
        self.session = session
        self.audition = audition
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        setupLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        discRenderTask?.cancel()
        discRenderTask = nil
        displayLink?.invalidate()
        displayLink = nil
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func teardown() {
        downPoint = nil
        didDrag = false
        discRenderTask?.cancel()
        discRenderTask = nil
        removeWindowObservers()
        teardownDisplayLink()
        onReturn = nil
    }

    private func setupLayers() {
        guard let root = layer else { return }

        // 1. Vinyl disc (sits behind the sleeve and slides half out to the right).
        vinylShadowLayer.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
        vinylShadowLayer.shadowColor = NSColor.black.cgColor
        vinylShadowLayer.shadowOpacity = 0.65
        vinylShadowLayer.shadowRadius = 14
        vinylShadowLayer.shadowOffset = CGSize(width: 4, height: 8)
        vinylContainer.addSublayer(vinylShadowLayer)

        vinylDiscLayer.contentsGravity = .resizeAspect
        vinylContainer.addSublayer(vinylDiscLayer)

        // Stationary overhead anisotropic PVC specular sheen (never spins with the disc!).
        vinylSheenLayer.contents = Self.makeAnisotropicSheenTexture()
        vinylSheenLayer.contentsGravity = .resize
        vinylSheenLayer.opacity = 0.9
        vinylContainer.addSublayer(vinylSheenLayer)

        // Active playback groove ring indicator.
        grooveProgressLayer.fillColor = nil
        grooveProgressLayer.strokeColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.85).cgColor
        grooveProgressLayer.lineWidth = 1.5
        grooveProgressLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        grooveProgressLayer.shadowOpacity = 0.75
        grooveProgressLayer.shadowRadius = 4
        grooveProgressLayer.shadowOffset = .zero
        grooveProgressLayer.isHidden = true
        vinylContainer.addSublayer(grooveProgressLayer)

        root.addSublayer(vinylContainer)

        // 2. Pulled square sleeve (sits on top of the left half of the vinyl).
        sleeveShadowLayer.backgroundColor = NSColor(hex: 0x161413).cgColor
        sleeveShadowLayer.cornerRadius = 4
        sleeveShadowLayer.shadowColor = NSColor.black.cgColor
        sleeveShadowLayer.shadowOpacity = 0.72
        sleeveShadowLayer.shadowRadius = 18
        sleeveShadowLayer.shadowOffset = CGSize(width: 6, height: 10)
        sleeveContainer.addSublayer(sleeveShadowLayer)

        sleeveArtLayer.cornerRadius = 4
        sleeveArtLayer.masksToBounds = true
        sleeveArtLayer.contentsGravity = .resizeAspectFill
        sleeveArtLayer.borderWidth = 1
        sleeveArtLayer.borderColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.22).cgColor
        sleeveContainer.addSublayer(sleeveArtLayer)

        sleeveWearLayer.contents = SleeveDetailTextures.wearVariants.first
        sleeveWearLayer.contentsGravity = .resize
        sleeveWearLayer.opacity = 0.72
        // Wear texture is authored bottom-up for the 3D crate; flip to align top bevel on flipped view.
        sleeveWearLayer.transform = CATransform3DMakeScale(1, -1, 1)
        sleeveArtLayer.addSublayer(sleeveWearLayer)

        // Subtle cellophane diagonal highlight.
        sleeveSheenLayer.colors = [
            NSColor.clear.cgColor,
            NSColor.white.withAlphaComponent(0.03).cgColor,
            NSColor.white.withAlphaComponent(0.11).cgColor,
            NSColor.clear.cgColor,
        ]
        sleeveSheenLayer.locations = [0, 0.35, 0.52, 0.72]
        sleeveSheenLayer.startPoint = CGPoint(x: 0.0, y: 0.0)
        sleeveSheenLayer.endPoint = CGPoint(x: 0.9, y: 1.0)
        sleeveArtLayer.addSublayer(sleeveSheenLayer)

        // Crisp dark pocket edge on the right side where the vinyl slides out.
        sleeveOpeningShadow.colors = [
            NSColor.clear.cgColor,
            NSColor.black.withAlphaComponent(0.42).cgColor,
        ]
        sleeveOpeningShadow.startPoint = CGPoint(x: 0, y: 0.5)
        sleeveOpeningShadow.endPoint = CGPoint(x: 1, y: 0.5)
        sleeveArtLayer.addSublayer(sleeveOpeningShadow)

        root.addSublayer(sleeveContainer)

        // 3. Tonearm assembly (sits above the exposed right half of the vinyl).
        armPivotBase.fillColor = NSColor(hex: 0x35312D).cgColor
        armPivotBase.strokeColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.26).cgColor
        armPivotBase.lineWidth = 1
        armPivotBase.shadowColor = NSColor.black.cgColor
        armPivotBase.shadowOpacity = 0.65
        armPivotBase.shadowRadius = 4
        armPivotBase.shadowOffset = CGSize(width: 0, height: 2)

        armCounterweight.fillColor = NSColor(hex: 0x4A4540).cgColor
        armCounterweight.strokeColor = NSColor.black.withAlphaComponent(0.55).cgColor
        armCounterweight.lineWidth = 1

        armBeamLayer.fillColor = nil
        armBeamLayer.strokeColor = NSColor(hex: 0xD2CCC2).cgColor
        armBeamLayer.lineWidth = 2.5
        armBeamLayer.lineCap = .round
        armBeamLayer.lineJoin = .round
        armBeamLayer.shadowColor = NSColor.black.cgColor
        armBeamLayer.shadowOpacity = 0.6
        armBeamLayer.shadowRadius = 3
        armBeamLayer.shadowOffset = CGSize(width: 1, height: 3)

        armHeadshellLayer.fillColor = NSColor(hex: 0x262321).cgColor
        armHeadshellLayer.strokeColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.35).cgColor
        armHeadshellLayer.lineWidth = 1

        stylusLampLayer.fillColor = NSColor(hex: 0xEC4949).cgColor
        stylusLampLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        stylusLampLayer.shadowOpacity = 0.9
        stylusLampLayer.shadowRadius = 5
        stylusLampLayer.shadowOffset = .zero
        stylusLampLayer.isHidden = true

        root.addSublayer(armBeamLayer)
        root.addSublayer(armHeadshellLayer)
        root.addSublayer(stylusLampLayer)
        root.addSublayer(armPivotBase)
        root.addSublayer(armCounterweight)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeWindowObservers()
        if let window {
            isWindowHiddenOrMiniaturized = window.isMiniaturized || NSApp.isHidden || !window.occlusionState.contains(.visible)
            installWindowObservers(for: window)
            setupDisplayLink()
            wakeDisplayLink()
            if vinylDiscLayer.contents == nil {
                rebuildVinylDiscIfNeeded(force: true)
            }
        } else {
            discRenderTask?.cancel()
            discRenderTask = nil
            teardownDisplayLink()
        }
    }

    private func installWindowObservers(for window: NSWindow) {
        let nc = NotificationCenter.default
        windowObservers = [
            nc.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.downPoint = nil
                    self?.didDrag = false
                    self?.discRenderTask?.cancel()
                    self?.discRenderTask = nil
                    self?.teardownDisplayLink()
                }
            },
            nc.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self, weak window] _ in
                MainActor.assumeIsolated {
                    guard let self, let window else { return }
                    let hidden = NSApp.isHidden || window.isMiniaturized || !window.occlusionState.contains(.visible)
                    self.isWindowHiddenOrMiniaturized = hidden
                    if hidden {
                        self.pauseDisplayLink()
                    } else {
                        self.resumeAfterUnhide()
                    }
                }
            },
            nc.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isWindowHiddenOrMiniaturized = true
                    self?.discRenderTask?.cancel()
                    self?.discRenderTask = nil
                    self?.pauseDisplayLink()
                }
            },
            nc.addObserver(forName: NSWindow.didDeminiaturizeNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isWindowHiddenOrMiniaturized = NSApp.isHidden
                    self?.resumeAfterUnhide()
                }
            },
            nc.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.downPoint = nil
                    self?.didDrag = false
                }
            },
            nc.addObserver(forName: NSApplication.didHideNotification, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isWindowHiddenOrMiniaturized = true
                    self?.discRenderTask?.cancel()
                    self?.discRenderTask = nil
                    self?.pauseDisplayLink()
                }
            },
            nc.addObserver(forName: NSApplication.didUnhideNotification, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.isWindowHiddenOrMiniaturized = self.window?.isMiniaturized ?? false
                    self.resumeAfterUnhide()
                }
            },
        ]
    }

    private func removeWindowObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }

    private func resumeAfterUnhide() {
        guard !isWindowHiddenOrMiniaturized else { return }
        if vinylDiscLayer.contents == nil {
            rebuildVinylDiscIfNeeded(force: true)
        }
        wakeDisplayLink()
    }

    private func setupDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let target = CrateDisplayLinkTarget { [weak self] link in
            self?.onDisplayLink(link)
        }
        let link = self.displayLink(target: target, selector: #selector(CrateDisplayLinkTarget.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    private func pauseDisplayLink() {
        displayLink?.isPaused = true
    }

    private func teardownDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func wakeDisplayLink() {
        guard !isWindowHiddenOrMiniaturized else { return }
        if reduceMotion {
            pullSpring = (1, 0, 1)
            slideSpring = (1, 0, 1)
            if let p = audition.pollProgress(in: session), isAuditioning {
                lastProgress = p
                armSpring = (0.08 + p * 0.92, 0, 0.08 + p * 0.92)
            } else {
                lastProgress = nil
                armSpring = (0, 0, 0)
            }
            layoutAll()
            // In Reduce Motion, only poll progress while actually auditioning (no spinning).
            if isAuditioning {
                if displayLink == nil, window != nil { setupDisplayLink() }
                if displayLink?.isPaused == true {
                    lastTimestamp = CACurrentMediaTime()
                    displayLink?.isPaused = false
                }
            }
            return
        }
        if displayLink == nil, window != nil { setupDisplayLink() }
        if displayLink?.isPaused == true {
            lastTimestamp = CACurrentMediaTime()
            displayLink?.isPaused = false
        }
    }

    func configure(sleeve: RecordSleeve, selectedAsset: SampleAsset?, isAuditioning: Bool) {
        let sleeveChanged = (lastSleeveID != sleeve.id)
        let auditionChanged = (self.isAuditioning != isAuditioning)
        currentSleeve = sleeve
        currentAsset = selectedAsset ?? sleeve.assets.first
        self.isAuditioning = isAuditioning

        if sleeveChanged {
            lastSleeveID = sleeve.id
            cachedArt = nil
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sleeveArtLayer.contents = nil
            CATransaction.commit()

            let variant = Int(CrateHash.fnv1a(sleeve.id) % UInt64(max(SleeveDetailTextures.wearVariants.count, 1)))
            if SleeveDetailTextures.wearVariants.indices.contains(variant) {
                sleeveWearLayer.contents = SleeveDetailTextures.wearVariants[variant]
            }
            // Interruptible spring rise & vinyl slide-out whenever a new record is pulled.
            if reduceMotion {
                pullSpring = (1, 0, 1)
                slideSpring = (1, 0, 1)
            } else {
                pullSpring = (0.0, 2.2, 1.0)
                slideSpring = (-0.15, 0.0, 1.0)
            }
            loadArtwork(for: sleeve)
            wakeDisplayLink()
        }

        rebuildVinylDiscIfNeeded()

        if auditionChanged || isAuditioning {
            wakeDisplayLink()
        }
    }

    private func loadArtwork(for sleeve: RecordSleeve) {
        let pixelSize = 640
        if let hit = SleeveArtworkStore.shared.cachedArt(for: sleeve, pixelSize: pixelSize) {
            cachedArt = hit
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sleeveArtLayer.contents = hit.image
            CATransaction.commit()
            rebuildVinylDiscIfNeeded(force: true)
            return
        }
        let targetID = sleeve.id
        SleeveArtworkStore.shared.loadArt(for: sleeve, pixelSize: pixelSize) { [weak self] art in
            guard let self, self.lastSleeveID == targetID else { return }
            self.cachedArt = art
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.sleeveArtLayer.contents = art.image
            CATransaction.commit()
            self.rebuildVinylDiscIfNeeded(force: true)
        }
    }

    private func rebuildVinylDiscIfNeeded(force: Bool = false) {
        guard !isWindowHiddenOrMiniaturized, let sleeve = currentSleeve else { return }
        let asset = currentAsset ?? sleeve.assets.first
        let sliceFrames = asset?.slices.map { String($0.frame) }.joined(separator: ",") ?? ""
        let updatedStamp = asset.map { String($0.updatedAt.timeIntervalSinceReferenceDate) } ?? "none"
        let key = "\(sleeve.id)|\(asset?.id.uuidString ?? "none")|\(updatedStamp)|\(asset?.overview.count ?? 0)|\(sliceFrames)|\(cachedArt != nil)"
        guard force || key != lastDiscKey else { return }
        lastDiscKey = key

        let overview = asset?.overview ?? []
        let slicePositions: [Double]
        if let asset, asset.endFrame > asset.startFrame {
            let span = Double(asset.endFrame - asset.startFrame)
            slicePositions = asset.slices.map { Double($0.frame - asset.startFrame) / span }.filter { $0 > 0 && $0 < 1 }
        } else {
            slicePositions = []
        }
        let labelColor = cachedArt?.dominantColor ?? CGColor(srgbRed: 0.80, green: 0.56, blue: 0.34, alpha: 1)
        let title = sleeve.source.title
        let artist = sleeve.source.artist
        let catalog = CrateHash.catalogCode(for: sleeve.source)
        let expectedKey = key

        discRenderTask?.cancel()
        discRenderTask = Task { @MainActor [weak self] in
            let image = await Task.detached(priority: .userInitiated) {
                VinylDiscRenderer.render(
                    pixelSize: 600,
                    overview: overview,
                    slicePositions: slicePositions,
                    labelColor: labelColor,
                    title: title,
                    artist: artist,
                    catalogCode: catalog
                )
            }.value
            guard !Task.isCancelled, let self, let image, self.lastDiscKey == expectedKey else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.vinylDiscLayer.contents = image
            CATransaction.commit()
        }
    }

    private func onDisplayLink(_ link: CADisplayLink) {
        guard !isWindowHiddenOrMiniaturized else {
            link.isPaused = true
            return
        }
        let now = link.timestamp
        let dt = min(max(lastTimestamp > 0 ? now - lastTimestamp : 1.0 / 60.0, 1.0 / 240.0), 1.0 / 24.0)
        lastTimestamp = now

        var active = false
        if !reduceMotion {
            // 1. Sleeve rise-from-crate spring.
            if stepSpring(&pullSpring, stiffness: 170, damping: 18, dt: dt) { active = true }
            // 2. Vinyl slide-out spring (slightly softer so it trails the sleeve rise gracefully).
            if stepSpring(&slideSpring, stiffness: 115, damping: 15.5, dt: dt) { active = true }
        }

        // 3. Audition progress & 33⅓ RPM spin.
        let progress = isAuditioning ? audition.pollProgress(in: session) : nil
        lastProgress = progress
        if let progress {
            active = true
            if !reduceMotion {
                vinylAngle = (vinylAngle + Self.rpm33RadiansPerSecond * dt).truncatingRemainder(dividingBy: Double.pi * 2.0)
            }
            armSpring.target = 0.08 + progress * 0.92
        } else {
            armSpring.target = 0.0
        }

        if reduceMotion {
            armSpring.value = armSpring.target
            armSpring.velocity = 0
        } else {
            if stepSpring(&armSpring, stiffness: 140, damping: 18, dt: dt) { active = true }
        }

        layoutAll()

        if !active {
            link.isPaused = true
        }
    }

    private func stepSpring(_ s: inout (value: Double, velocity: Double, target: Double),
                            stiffness: Double, damping: Double, dt: Double) -> Bool {
        let diff = s.target - s.value
        let accel = stiffness * diff - damping * s.velocity
        s.velocity += accel * dt
        s.value += s.velocity * dt
        if abs(diff) < 0.0005 && abs(s.velocity) < 0.002 {
            s.value = s.target
            s.velocity = 0
            return false
        }
        return true
    }

    override func layout() {
        super.layout()
        layoutAll()
    }

    private func layoutAll() {
        guard bounds.width > 40, bounds.height > 40 else { return }

        // Sleeve targets ~290 pt square on default window, gracefully shrinking on min window.
        let maxSideByWidth = (bounds.width - 28) / 1.54
        let maxSideByHeight = bounds.height - 36
        let side = floor(min(max(min(maxSideByWidth, maxSideByHeight), 176), 296))

        let pull = CGFloat(pullSpring.value)
        let slide = CGFloat(max(slideSpring.value, 0))

        let totalGroupWidth = side + side * 0.51
        let originX = floor((bounds.width - totalGroupWidth) * 0.5)
        let originY = floor((bounds.height - side) * 0.5)

        // Rise arc from lower-left crate into showcase spot.
        let liftOffsetX = (1 - pull) * -34
        let liftOffsetY = (1 - pull) * 44
        let sleeveOrigin = CGPoint(x: floor(originX + liftOffsetX), y: floor(originY + liftOffsetY))
        let sleeveRect = CGRect(origin: sleeveOrigin, size: CGSize(width: side, height: side))
        sleeveFrameCache = sleeveRect

        let discDiameter = floor(side * 0.955)
        let discY = floor(sleeveRect.midY - discDiameter * 0.5)
        let discRestX = sleeveRect.minX + (side - discDiameter) * 0.5
        let discTargetX = sleeveRect.minX + side * 0.51
        let discX = floor(discRestX + (discTargetX - discRestX) * slide)
        let discFrame = CGRect(x: discX, y: discY, width: discDiameter, height: discDiameter)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        // Sleeve layers: always use bounds + position (never frame) on a transformed CALayer.
        let sleeveBounds = CGRect(origin: .zero, size: sleeveRect.size)
        sleeveContainer.bounds = sleeveBounds
        sleeveContainer.position = CGPoint(x: sleeveRect.midX, y: sleeveRect.midY)
        sleeveContainer.opacity = Float(min(max(pull * 1.4, 0), 1))
        let subtleTilt = (1 - pull) * -0.06
        sleeveContainer.transform = CATransform3DMakeRotation(subtleTilt, 0, 0, 1)

        sleeveShadowLayer.frame = sleeveBounds
        sleeveShadowLayer.shadowPath = CGPath(roundedRect: sleeveBounds, cornerWidth: 4, cornerHeight: 4, transform: nil)
        sleeveArtLayer.frame = sleeveBounds
        sleeveWearLayer.frame = sleeveBounds
        sleeveSheenLayer.frame = sleeveBounds
        sleeveOpeningShadow.frame = CGRect(x: side - 12, y: 0, width: 12, height: side)

        // Vinyl disc layers
        vinylContainer.frame = discFrame
        vinylContainer.opacity = Float(min(max(pull * 1.2, 0), 1))
        vinylShadowLayer.frame = vinylContainer.bounds
        vinylShadowLayer.path = CGPath(ellipseIn: vinylContainer.bounds, transform: nil)

        vinylDiscLayer.bounds = vinylContainer.bounds
        vinylDiscLayer.position = CGPoint(x: discDiameter * 0.5, y: discDiameter * 0.5)
        vinylDiscLayer.transform = CATransform3DMakeRotation(CGFloat(vinylAngle), 0, 0, 1)

        vinylSheenLayer.frame = vinylContainer.bounds

        // Active groove progress ring on the disc.
        let outerGrooveR = discDiameter * 0.49 * 0.955
        let innerGrooveR = discDiameter * 0.49 * 0.435
        if let progress = lastProgress {
            let r = outerGrooveR - CGFloat(progress) * (outerGrooveR - innerGrooveR)
            let center = CGPoint(x: discDiameter * 0.5, y: discDiameter * 0.5)
            grooveProgressLayer.frame = vinylContainer.bounds
            grooveProgressLayer.path = CGPath(
                ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2),
                transform: nil
            )
            grooveProgressLayer.isHidden = false
        } else {
            grooveProgressLayer.isHidden = true
        }

        // Tonearm pivoted cleanly near the top-right corner of the vinyl disc.
        let pivot = CGPoint(x: min(discFrame.maxX + 6, bounds.width - 18), y: max(discFrame.minY + 20, 22))
        let pivotR: CGFloat = 12
        armPivotBase.frame = bounds
        let basePath = CGMutablePath()
        basePath.addEllipse(in: CGRect(x: pivot.x - pivotR, y: pivot.y - pivotR, width: pivotR * 2, height: pivotR * 2))
        basePath.addEllipse(in: CGRect(x: pivot.x - 5.5, y: pivot.y - 5.5, width: 11, height: 11))
        armPivotBase.path = basePath
        armPivotBase.opacity = Float(min(max(slide, 0), 1))

        // Arm tip smoothly swings from parked rest position onto the outer lead-in groove during
        // `engaged ∈ [0, 0.08]`, then tracks continuously inward across `[0.08, 1.0]`.
        let discCenter = CGPoint(x: discFrame.midX, y: discFrame.midY)
        let engaged = CGFloat(armSpring.value)
        let parkedTip = CGPoint(x: pivot.x - 4, y: discFrame.midY + discDiameter * 0.16)
        let outerContactAngle: CGFloat = 0.28
        let outerGrooveTip = CGPoint(
            x: discCenter.x + cos(outerContactAngle) * outerGrooveR,
            y: discCenter.y + sin(outerContactAngle) * outerGrooveR
        )
        let tipPoint: CGPoint
        if engaged <= 0.08 {
            let t = min(max(engaged / 0.08, 0), 1)
            let eased = t * t * (3.0 - 2.0 * t)
            tipPoint = CGPoint(
                x: parkedTip.x + (outerGrooveTip.x - parkedTip.x) * eased,
                y: parkedTip.y + (outerGrooveTip.y - parkedTip.y) * eased
            )
        } else {
            let norm = min(max((engaged - 0.08) / 0.92, 0), 1)
            let grooveR = outerGrooveR - norm * (outerGrooveR - innerGrooveR)
            let contactAngle: CGFloat = outerContactAngle + norm * 0.12
            tipPoint = CGPoint(
                x: discCenter.x + cos(contactAngle) * grooveR,
                y: discCenter.y + sin(contactAngle) * grooveR
            )
        }

        // Gentle classic S-bend tonearm curve from pivot to headshell.
        let elbow = CGPoint(
            x: pivot.x + (tipPoint.x - pivot.x) * 0.72 + 12,
            y: pivot.y + (tipPoint.y - pivot.y) * 0.68
        )
        let backAngle = atan2(pivot.y - elbow.y, pivot.x - elbow.x)
        let tailPoint = CGPoint(x: pivot.x + cos(backAngle) * 16, y: pivot.y + sin(backAngle) * 16)
        let armPath = CGMutablePath()
        armPath.move(to: tailPoint)
        armPath.addLine(to: pivot)
        armPath.addQuadCurve(to: tipPoint, control: elbow)
        armBeamLayer.frame = bounds
        armBeamLayer.path = armPath
        armBeamLayer.opacity = Float(min(max(slide, 0), 1))

        // Machined counterweight cylinder behind the gimbal pivot.
        var cwTransform = CGAffineTransform(translationX: tailPoint.x, y: tailPoint.y).rotated(by: backAngle)
        armCounterweight.frame = bounds
        armCounterweight.path = CGPath(roundedRect: CGRect(x: -5, y: -4, width: 10, height: 8),
                                       cornerWidth: 1.5, cornerHeight: 1.5, transform: &cwTransform)
        armCounterweight.opacity = Float(min(max(slide, 0), 1))

        // Cartridge headshell aligned tangent to the tip.
        let dirAngle = atan2(tipPoint.y - elbow.y, tipPoint.x - elbow.x)
        let headLen: CGFloat = 14
        let headW: CGFloat = 6
        var headTransform = CGAffineTransform(translationX: tipPoint.x, y: tipPoint.y).rotated(by: dirAngle)
        let headRect = CGRect(x: -headLen * 0.6, y: -headW * 0.5, width: headLen, height: headW)
        armHeadshellLayer.frame = bounds
        armHeadshellLayer.path = CGPath(roundedRect: headRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: &headTransform)
        armHeadshellLayer.opacity = Float(min(max(slide, 0), 1))

        stylusLampLayer.frame = bounds
        stylusLampLayer.isHidden = (lastProgress == nil)
        if lastProgress != nil {
            stylusLampLayer.path = CGPath(ellipseIn: CGRect(x: tipPoint.x - 2.5, y: tipPoint.y - 2.5, width: 5, height: 5), transform: nil)
        }

        CATransaction.commit()
    }

    // MARK: Mouse & Drag out

    override func mouseDown(with event: NSEvent) {
        didDrag = false
        downPoint = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard !didDrag, let start = downPoint,
              let asset = currentAsset ?? currentSleeve?.assets.first else { return }
        let now = convert(event.locationInWindow, from: nil)
        guard hypot(now.x - start.x, now.y - start.y) >= 6 else { return }
        didDrag = true
        CrateDragCoordinator.isInternalDragActive = true
        let thumb = cachedArt?.image ?? currentSleeve.flatMap { SleeveArtworkStore.shared.cachedArtAnySize(for: $0)?.image }
        let dragItem = CrateDragFactory.makeDraggingItem(
            asset: asset,
            session: session,
            originInView: now,
            thumbnail: thumb
        )
        beginDraggingSession(with: [dragItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        defer { downPoint = nil; didDrag = false }
        guard !didDrag else { return }
        let pt = convert(event.locationInWindow, from: nil)
        // Clicking the pulled sleeve returns it to the crate.
        if sleeveFrameCache.contains(pt) {
            onReturn?()
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        CrateDragCoordinator.isInternalDragActive = false
    }

    // MARK: Stationary Anisotropic PVC Sheen

    private static func makeAnisotropicSheenTexture() -> CGImage? {
        let side = 320
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let s = CGFloat(side)
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let outerR = s * 0.49
        let innerR = outerR * 0.37

        // Clip to the grooved PVC donut only so the paper center label stays matte.
        let donut = CGMutablePath()
        donut.addEllipse(in: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2))
        donut.addEllipse(in: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2))
        ctx.addPath(donut)
        ctx.clip(using: .evenOdd)

        // Dual opposing diagonal light wedges characteristic of real spinning vinyl under overhead lighting.
        for baseAngle in [-CGFloat.pi * 0.24, CGFloat.pi * 0.76] {
            for i in -9...9 {
                let frac = CGFloat(i) / 9.0
                let falloff = pow(max(0, 1 - abs(frac)), 2.2)
                let a0 = baseAngle + frac * 0.34
                let a1 = a0 + 0.045
                ctx.setFillColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.92, alpha: 0.14 * falloff))
                ctx.beginPath()
                ctx.move(to: center)
                ctx.addArc(center: center, radius: outerR, startAngle: a0, endAngle: a1, clockwise: false)
                ctx.closePath()
                ctx.fillPath()
            }
        }
        return ctx.makeImage()
    }
}
