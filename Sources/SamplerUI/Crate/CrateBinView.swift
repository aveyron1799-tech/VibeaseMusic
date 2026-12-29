import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Core Animation 3D perspective record crate driven by a display-linked spring integrator.
/// Only sleeves near the current index exist as layers, keeping fast flips across 300+ sleeves at 60 fps.
struct CrateBinRepresentable: NSViewRepresentable {
    let session: SamplerSession
    let snapshot: CrateSnapshot
    let pulledSleeveID: String?
    let scrollRequestToken: Int
    let scrollRequestIndex: Int?
    let scrollRequestAnimated: Bool
    let stepRequestToken: Int
    let stepRequestDelta: Double
    let reduceMotion: Bool
    let onFocusChanged: (String) -> Void
    let onPullSleeve: (String) -> Void
    let onReturnPulled: () -> Void
    let onArrowVertical: (Int) -> Void

    func makeNSView(context: Context) -> CrateBinNSView {
        let view = CrateBinNSView(session: session)
        apply(to: view)
        return view
    }

    func updateNSView(_ view: CrateBinNSView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: CrateBinNSView) {
        view.onFocusChanged = onFocusChanged
        view.onPullSleeve = onPullSleeve
        view.onReturnPulled = onReturnPulled
        view.onArrowVertical = onArrowVertical
        view.reduceMotion = reduceMotion
        view.updateSnapshot(snapshot, pulledSleeveID: pulledSleeveID)
        view.handleScrollRequest(token: scrollRequestToken, index: scrollRequestIndex, animated: scrollRequestAnimated)
        view.handleStepRequest(token: stepRequestToken, delta: stepRequestDelta)
    }
}

/// Pure AppKit + Core Animation record bin view.
final class CrateBinNSView: NSView, NSDraggingSource {
    private let session: SamplerSession
    private let physics = CratePhysicsEngine()

    private var snapshot = CrateSnapshot(sections: [])
    private var pulledSleeveID: String?
    var reduceMotion = false

    var onFocusChanged: ((String) -> Void)?
    var onPullSleeve: ((String) -> Void)?
    var onReturnPulled: (() -> Void)?
    var onArrowVertical: ((Int) -> Void)?

    private var lastScrollRequestToken = 0
    private var lastStepRequestToken = 0

    // MARK: Core Animation scene graph

    /// Non-flipped (`+Y` up, `+Z` toward viewer) 3D perspective stage.
    private let backdropLayer = CAGradientLayer()
    private let spotlightLayer = CAGradientLayer()
    private let binWallLayer = CAShapeLayer()
    private let binFloorShadow = CAGradientLayer()
    /// Regular CALayer flattening the 3D CATransformLayer subtree over the backdrop so
    /// sleeves receding to negative Z are never depth-clipped by the background plane.
    private let stageHostLayer = CALayer()
    private let stageLayer = CATransformLayer()
    private var didClaimInitialFocus = false

    private var activeSleeves: [Int: SleeveLayerNode] = [:]
    private var sleevePool: [SleeveLayerNode] = []
    private var activeDividers: [String: DividerLayerNode] = [:]
    private var dividerPool: [DividerLayerNode] = []

    /// Cached 2D hit rects updated whenever layers are positioned.
    private var sleeveHitRects: [(index: Int, rect: CGRect, offset: Double)] = []
    private var dividerHitRects: [(sleeveIndex: Int, rect: CGRect)] = []

    // MARK: Display link & interaction state

    private var displayLink: CADisplayLink?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var lastReportedFocusID: String?
    private var didUseTrackpadThisGesture = false

    /// Frame timing instrumentation for verification (rolling average during active motion).
    private(set) var recentFrameMs: Double = 0

    private enum DragMode {
        case none
        case pendingFrontSleeve(downPoint: CGPoint, index: Int)
        case scrubbingCrate(lastPoint: CGPoint)
        case pendingOtherClick(downPoint: CGPoint, targetIndex: Int)
    }
    private var dragMode: DragMode = .none

    /// Geometry metrics in native bottom-up (`+Y` up, `+Z` toward viewer) view coordinates.
    private var sleeveSide: CGFloat = 280
    private var eyeDistance: CGFloat = 1280
    private var vanishingY: CGFloat = 580
    private var floorY: CGFloat = 86
    private var behindZStep: CGFloat = 76

    init(session: SamplerSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setupScene()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // Native bottom-up coordinates match Core Animation 3D (+Y up, +Z toward viewer) with zero flips.
    override var isFlipped: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupScene() {
        guard let root = layer else { return }

        // Warm matte recessed trough gradient (no skeuomorphic wood — warm anodized graphite).
        backdropLayer.colors = [
            NSColor(hex: 0x1A1817).cgColor,
            NSColor(hex: 0x131110).cgColor,
            NSColor(hex: 0x0E0D0C).cgColor,
        ]
        backdropLayer.locations = [0, 0.55, 1]
        backdropLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        backdropLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        root.addSublayer(backdropLayer)

        // Overhead warm tungsten gallery pool focused on the front sleeve.
        spotlightLayer.type = .radial
        spotlightLayer.colors = [
            NSColor(srgbRed: 0.96, green: 0.90, blue: 0.80, alpha: 0.11).cgColor,
            NSColor(srgbRed: 0.94, green: 0.88, blue: 0.78, alpha: 0.03).cgColor,
            NSColor.clear.cgColor,
        ]
        spotlightLayer.locations = [0, 0.48, 1]
        spotlightLayer.startPoint = CGPoint(x: 0.5, y: 0.66)
        spotlightLayer.endPoint = CGPoint(x: 1.05, y: 0.05)
        root.addSublayer(spotlightLayer)

        // Subtle recessed matte-graphite trough (sculpted shadow recess, no wireframe lines or wood).
        binWallLayer.fillColor = NSColor(srgbRed: 0.035, green: 0.032, blue: 0.030, alpha: 0.62).cgColor
        binWallLayer.strokeColor = NSColor.white.withAlphaComponent(0.035).cgColor
        binWallLayer.lineWidth = 1
        root.addSublayer(binWallLayer)

        // Soft floor contact shadow grounding the front sleeve and flipped stack.
        binFloorShadow.type = .radial
        binFloorShadow.colors = [
            NSColor.black.withAlphaComponent(0.68).cgColor,
            NSColor.black.withAlphaComponent(0.28).cgColor,
            NSColor.clear.cgColor,
        ]
        binFloorShadow.locations = [0, 0.55, 1]
        binFloorShadow.startPoint = CGPoint(x: 0.5, y: 0.5)
        binFloorShadow.endPoint = CGPoint(x: 1.0, y: 1.0)
        root.addSublayer(binFloorShadow)

        stageHostLayer.masksToBounds = false
        stageHostLayer.addSublayer(stageLayer)
        root.addSublayer(stageHostLayer)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            setupDisplayLink()
            layoutSceneLayers(animatedCrossfade: false)
            if !didClaimInitialFocus {
                didClaimInitialFocus = true
                DispatchQueue.main.async { [weak self, weak window] in
                    guard let self, let window, window.firstResponder is NSText else { return }
                    // Prevent macOS from auto-focusing the search box on initial page open.
                    window.makeFirstResponder(self)
                }
            }
        } else {
            teardownDisplayLink()
        }
    }

    private func setupDisplayLink() {
        guard displayLink == nil else { return }
        let link = self.displayLink(target: self, selector: #selector(onDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    private func teardownDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func wakeDisplayLink() {
        guard !reduceMotion else {
            // In Reduce Motion, settle directly with a clean crossfade and never animate 3D motion.
            if let target = physics.targetIndex {
                physics.snapImmediately(to: target, count: snapshot.sleeves.count)
            } else {
                physics.snapImmediately(to: physics.roundedIndex, count: snapshot.sleeves.count)
            }
            layoutSceneLayers(animatedCrossfade: true)
            reportFocusIfNeeded()
            return
        }
        if displayLink == nil, window != nil { setupDisplayLink() }
        if displayLink?.isPaused == true {
            lastFrameTimestamp = CACurrentMediaTime()
            displayLink?.isPaused = false
        }
    }

    @objc private func onDisplayLink(_ link: CADisplayLink) {
        let startCPU = CACurrentMediaTime()
        let now = link.timestamp
        let dt = lastFrameTimestamp > 0 ? (now - lastFrameTimestamp) : (1.0 / 60.0)
        lastFrameTimestamp = now

        let outcome = physics.step(dt: dt, count: snapshot.sleeves.count)
        if outcome.crossedSleeveBoundary && didUseTrackpadThisGesture {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        layoutSceneLayers(animatedCrossfade: false)
        reportFocusIfNeeded()

        let frameMs = (CACurrentMediaTime() - startCPU) * 1000.0
        recentFrameMs = recentFrameMs == 0 ? frameMs : recentFrameMs * 0.85 + frameMs * 0.15

        if outcome.isAtRest {
            didUseTrackpadThisGesture = false
            link.isPaused = true
        }
    }

    // MARK: Data updates

    func updateSnapshot(_ next: CrateSnapshot, pulledSleeveID: String?) {
        let sleevesChanged = next != snapshot
        let pulledChanged = pulledSleeveID != self.pulledSleeveID
        let previousFocusedID = snapshot.sleeve(at: physics.roundedIndex)?.id

        snapshot = next
        self.pulledSleeveID = pulledSleeveID

        if sleevesChanged {
            if let previousFocusedID, let newIndex = next.index(of: previousFocusedID) {
                physics.snapImmediately(to: newIndex, count: next.sleeves.count)
            } else {
                physics.clamp(to: next.sleeves.count)
            }
            recycleAllLayers()
            layoutSceneLayers(animatedCrossfade: false)
            reportFocusIfNeeded()
        } else if pulledChanged {
            layoutSceneLayers(animatedCrossfade: false)
        }
    }

    func handleScrollRequest(token: Int, index: Int?, animated: Bool) {
        guard token != lastScrollRequestToken else { return }
        lastScrollRequestToken = token
        guard let index, snapshot.sleeves.indices.contains(index) else { return }
        if animated && !reduceMotion {
            physics.jump(to: index, count: snapshot.sleeves.count)
            wakeDisplayLink()
        } else {
            physics.snapImmediately(to: index, count: snapshot.sleeves.count)
            layoutSceneLayers(animatedCrossfade: reduceMotion)
            reportFocusIfNeeded()
        }
    }

    func handleStepRequest(token: Int, delta: Double) {
        guard token != lastStepRequestToken else { return }
        lastStepRequestToken = token
        guard !snapshot.sleeves.isEmpty else { return }
        if reduceMotion {
            let step = delta > 0 ? max(1, Int(delta.rounded())) : min(-1, Int(delta.rounded()))
            physics.snapImmediately(to: physics.roundedIndex + step, count: snapshot.sleeves.count)
            layoutSceneLayers(animatedCrossfade: true)
            reportFocusIfNeeded()
        } else {
            physics.stepBy(delta: delta, count: snapshot.sleeves.count)
            wakeDisplayLink()
        }
    }

    private func reportFocusIfNeeded() {
        guard let sleeve = snapshot.sleeve(at: physics.roundedIndex) else { return }
        if lastReportedFocusID != sleeve.id {
            lastReportedFocusID = sleeve.id
            onFocusChanged?(sleeve.id)
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    // MARK: Layout & 3D Projection

    override func layout() {
        super.layout()
        updateMetrics()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = bounds
        spotlightLayer.frame = bounds
        binWallLayer.frame = bounds
        binWallLayer.path = makeBinTroughPath()
        let shadowW = sleeveSide * 1.24
        binFloorShadow.frame = CGRect(x: floor(bounds.midX - shadowW * 0.5), y: floor(max(floorY - 26, 4)),
                                      width: floor(shadowW), height: 48)
        stageHostLayer.frame = bounds

        // Anchor stageLayer at the camera vanishing point so m34 projects all sleeves
        // symmetrically toward the elevated horizon while keeping 1:1 view coordinates.
        let anchorY = vanishingY / max(bounds.height, 1)
        stageLayer.anchorPoint = CGPoint(x: 0.5, y: anchorY)
        stageLayer.bounds = bounds
        stageLayer.position = CGPoint(x: floor(bounds.midX), y: floor(vanishingY))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / eyeDistance
        stageLayer.sublayerTransform = perspective
        CATransaction.commit()
        layoutSceneLayers(animatedCrossfade: false)
    }

    private func updateMetrics() {
        let w = max(bounds.width, 180)
        let h = max(bounds.height, 220)
        let compact = w < 480
        let heightBudget = h * (compact ? 0.50 : 0.56)
        let widthBudget = w * (compact ? 0.72 : 0.62)
        sleeveSide = floor(min(max(min(heightBudget, widthBudget), 140), 312))
        eyeDistance = max(sleeveSide * 4.15, 1100)
        // Elevated shop-crate vantage point (~22 deg downward look) revealing generous slices behind.
        vanishingY = floor(h * 1.24)
        floorY = floor(max(h * (compact ? 0.145 : 0.158), 58))
        behindZStep = floor(sleeveSide * 0.30)
    }

    /// Subtle perspective trough silhouette with faint recessed floor ribs (no wood).
    private func makeBinTroughPath() -> CGPath {
        let path = CGMutablePath()
        guard bounds.width > 120, bounds.height > 120 else { return path }
        let frontHalfW = sleeveSide * 0.57
        let frontBottomY = max(floorY - 12, 16)
        let backScale = eyeDistance / (eyeDistance + behindZStep * 13)
        let backHalfW = frontHalfW * backScale
        let backTopY = vanishingY + (floorY + sleeveSide - vanishingY) * backScale + 12
        let cx = floor(bounds.midX)

        path.move(to: CGPoint(x: floor(cx - frontHalfW), y: floor(frontBottomY)))
        path.addLine(to: CGPoint(x: floor(cx - backHalfW), y: floor(backTopY)))
        path.addLine(to: CGPoint(x: floor(cx + backHalfW), y: floor(backTopY)))
        path.addLine(to: CGPoint(x: floor(cx + frontHalfW), y: floor(frontBottomY)))
        path.closeSubpath()
        return path
    }

    private func layoutSceneLayers(animatedCrossfade: Bool) {
        let count = snapshot.sleeves.count
        guard count > 0, bounds.width > 10, bounds.height > 10 else {
            recycleAllLayers()
            sleeveHitRects.removeAll(keepingCapacity: true)
            dividerHitRects.removeAll(keepingCapacity: true)
            return
        }

        let focus = physics.position
        let centerIdx = min(max(Int(focus.rounded()), 0), count - 1)
        let minIdx = max(0, centerIdx - CratePhysicsEngine.frontVisible)
        let maxIdx = min(count - 1, centerIdx + CratePhysicsEngine.behindVisible)

        CATransaction.begin()
        if animatedCrossfade {
            CATransaction.setAnimationDuration(0.18)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }

        // Recycle sleeves outside the visible window so layer count stays ~20 even with 300+ sleeves.
        for (idx, node) in activeSleeves where idx < minIdx || idx > maxIdx {
            node.root.removeFromSuperlayer()
            activeSleeves.removeValue(forKey: idx)
            sleevePool.append(node)
        }

        sleeveHitRects.removeAll(keepingCapacity: true)
        let scale = window?.backingScaleFactor ?? 2.0
        let thumbPixels = Int(max(sleeveSide * scale, 320))

        for idx in minIdx...maxIdx {
            let sleeve = snapshot.sleeves[idx]
            let node = acquireSleeveNode(for: idx, sleeve: sleeve, pixelSize: thumbPixels)
            let isPulled = (pulledSleeveID == sleeve.id)

            let dyn = reduceMotion ? (offset: Double(idx) - Double(centerIdx), tiltImpulse: 0.0) : physics.effectiveOffset(for: idx)
            let offset = dyn.offset
            let pose = computeSleevePose(offset: offset, tiltImpulse: dyn.tiltImpulse)

            node.apply(
                side: sleeveSide,
                pose: pose,
                isFront: abs(offset) < 0.35,
                isPulled: isPulled,
                isFavorite: sleeve.isFavorite,
                sampleCount: sleeve.assets.count
            )

            if let hit = projectHitRect(pose: pose, side: sleeveSide) {
                sleeveHitRects.append((index: idx, rect: hit, offset: offset))
            }
        }

        // Layout visible divider cards between CrateSection groups.
        let visibleDividers = snapshot.dividers.filter { div in
            let off = Double(div.sleeveIndex) - focus
            return off >= -1.2 && off <= Double(CratePhysicsEngine.behindVisible) + 0.5
        }
        let visibleDividerIDs = Set(visibleDividers.map(\.id))
        for (id, node) in activeDividers where !visibleDividerIDs.contains(id) {
            node.root.removeFromSuperlayer()
            activeDividers.removeValue(forKey: id)
            dividerPool.append(node)
        }

        dividerHitRects.removeAll(keepingCapacity: true)
        for divider in visibleDividers {
            let node = acquireDividerNode(for: divider)
            // First section divider rises just behind sleeve 0 so it introduces the group without
            // obstructing the front cover; later dividers stand cleanly between sections.
            let offset = divider.sleeveIndex == 0
                ? Double(divider.sleeveIndex) - focus + 0.14
                : Double(divider.sleeveIndex) - focus - 0.44
            let pose = computeDividerPose(offset: offset)
            node.apply(side: sleeveSide, pose: pose, tabSlot: divider.order % 3)
            if let tabHit = projectDividerTabRect(pose: pose, side: sleeveSide, tabSlot: divider.order % 3) {
                dividerHitRects.append((sleeveIndex: divider.sleeveIndex, rect: tabHit))
            }
        }

        CATransaction.commit()

        // Sort sleeve hit rects from frontmost (closest to 0 or flipped) to farthest so clicks hit visually top sleeve.
        sleeveHitRects.sort { a, b in
            abs(a.offset) < abs(b.offset)
        }
    }

    private struct SleevePose {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
        var tiltX: CGFloat // radians; positive leans forward toward viewer
        var shade: Float   // 0 = lit front sleeve, 0.8 = deep back
        var sheenShift: CGFloat // -1...1 driving moving shrink-wrap highlight
        var opacity: Float
        var zOrder: CGFloat
    }

    private func computeSleevePose(offset: Double, tiltImpulse: Double) -> SleevePose {
        let cx = floor(bounds.midX)
        if offset >= 0 {
            let z = -CGFloat(offset) * behindZStep
            let y = floorY
            // Slight relaxed backward lean (-4° at front, -10° deeper in bin) + dynamic impulse.
            let restDeg = -4.0 - min(offset, 8.0) * 0.75
            let tilt = CGFloat(restDeg * .pi / 180.0 + tiltImpulse * 0.22)
            let shade = Float(min(pow(offset / 11.5, 0.72) * 0.76, 0.78))
            let fadeStart = Double(CratePhysicsEngine.behindVisible) - 2.5
            let alpha = offset > fadeStart ? Float(max(0, 1.0 - (offset - fadeStart) / 2.5)) : 1.0
            let sheen = CGFloat(sin(tilt * 2.5) * 0.65)
            return SleevePose(
                x: cx,
                y: y,
                z: z,
                tiltX: tilt,
                shade: shade,
                sheenShift: sheen,
                opacity: alpha,
                zOrder: CGFloat(-offset * 10)
            )
        } else {
            let past = -offset
            let flipT = min(past, 1.0)
            let easedFall = flipT * flipT * (3.0 - 2.0 * flipT)
            // Smooth fall forward past vertical into a tidy front lean showing spine & cardboard top edge.
            let baseDeg = -4.0 + easedFall * 66.0 + max(0, past - 1.0) * 3.6
            let clampedDeg = min(baseDeg, 74.0)
            let tilt = CGFloat(clampedDeg * .pi / 180.0 + tiltImpulse * 0.35)

            let z = CGFloat(min(past * 13.0, 52.0))
            let y = floorY
            let shade = Float(min(past * 0.18, 0.58))
            let alpha: Float = past > 2.8 ? Float(max(0, 1.0 - (past - 2.8) / 1.8)) : 1.0
            let sheen = CGFloat(min(max((clampedDeg - 16.0) / 38.0, -1), 1))
            return SleevePose(
                x: cx,
                y: y,
                z: z,
                tiltX: tilt,
                shade: shade,
                sheenShift: sheen,
                opacity: alpha,
                zOrder: 0
            )
        }
    }

    private func computeDividerPose(offset: Double) -> SleevePose {
        let cx = floor(bounds.midX)
        if offset >= 0 {
            let z = -CGFloat(offset) * behindZStep
            let restDeg = -5.0 - min(offset, 8.0) * 0.7
            let shade = Float(min(pow(offset / 12.0, 0.75) * 0.48, 0.52))
            let fadeStart = Double(CratePhysicsEngine.behindVisible) - 2.0
            let alpha = offset > fadeStart ? Float(max(0, 1.0 - (offset - fadeStart) / 2.0)) : 1.0
            return SleevePose(
                x: cx, y: floorY, z: z,
                tiltX: CGFloat(restDeg * .pi / 180.0),
                shade: shade, sheenShift: 0, opacity: alpha,
                zOrder: 0
            )
        } else {
            // Once flipped past, fold the divider forward quickly so the focused sleeve stays clear.
            let past = min(-offset, 1.2)
            let t = min(past / 0.45, 1.0)
            let deg = -5.0 + t * 76.0
            return SleevePose(
                x: cx, y: floorY, z: CGFloat(past * 14.0),
                tiltX: CGFloat(deg * .pi / 180.0),
                shade: 0.45, sheenShift: 0,
                opacity: Float(max(0, 1.0 - past * 1.4)),
                zOrder: 0
            )
        }
    }

    /// Projects a sleeve's approximate 2D bounding box in native bottom-up view coordinates.
    private func projectHitRect(pose: SleevePose, side: CGFloat) -> CGRect? {
        guard pose.opacity > 0.1 else { return nil }
        let bottomScale = eyeDistance / max(eyeDistance - pose.z, 80)
        let topWorldY = pose.y + side * cos(pose.tiltX)
        let topZ = pose.z + side * sin(pose.tiltX)
        let topScale = eyeDistance / max(eyeDistance - topZ, 80)

        let bottomY = vanishingY + (pose.y - vanishingY) * bottomScale
        let topY = vanishingY + (topWorldY - vanishingY) * topScale
        let halfW = side * 0.5 * max(topScale, bottomScale)
        let minY = min(topY, bottomY)
        let maxY = max(topY, bottomY)
        return CGRect(x: pose.x - halfW, y: minY, width: halfW * 2, height: max(maxY - minY, 16))
    }

    private func projectDividerTabRect(pose: SleevePose, side: CGFloat, tabSlot: Int) -> CGRect? {
        guard pose.opacity > 0.15 else { return nil }
        let tabH: CGFloat = 24
        let topWorldY = pose.y + (side + tabH) * cos(pose.tiltX)
        let topZ = pose.z + (side + tabH) * sin(pose.tiltX)
        let topScale = eyeDistance / max(eyeDistance - topZ, 80)
        let tabTopY = vanishingY + (topWorldY - vanishingY) * topScale
        let tabW = min(max(side * 0.33, 74), 110) * topScale
        let scaledTabH = max(tabH * topScale, 16)
        let slots: [CGFloat] = [-0.46, -0.17, 0.13]
        let leftX = pose.x + side * slots[tabSlot % 3] * topScale
        return CGRect(x: leftX, y: tabTopY - scaledTabH - 2, width: tabW, height: scaledTabH + 4)
    }

    // MARK: Layer Pooling

    private func acquireSleeveNode(for index: Int, sleeve: RecordSleeve, pixelSize: Int) -> SleeveLayerNode {
        if let existing = activeSleeves[index] {
            if existing.boundSleeveID != sleeve.id {
                bind(node: existing, to: sleeve, pixelSize: pixelSize)
            }
            return existing
        }
        let node = sleevePool.popLast() ?? SleeveLayerNode()
        stageLayer.addSublayer(node.root)
        activeSleeves[index] = node
        bind(node: node, to: sleeve, pixelSize: pixelSize)
        return node
    }

    private func bind(node: SleeveLayerNode, to sleeve: RecordSleeve, pixelSize: Int) {
        node.boundSleeveID = sleeve.id
        let variant = Int(CrateHash.fnv1a(sleeve.id) % UInt64(max(SleeveDetailTextures.wearVariants.count, 1)))
        node.setWearVariant(variant)

        if let cached = SleeveArtworkStore.shared.cachedArt(for: sleeve, pixelSize: pixelSize) {
            node.setArtwork(cached.image)
        } else {
            node.setArtwork(nil)
            let targetID = sleeve.id
            SleeveArtworkStore.shared.loadArt(for: sleeve, pixelSize: pixelSize) { [weak self, weak node] art in
                guard self != nil, let node, node.boundSleeveID == targetID else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                node.setArtwork(art.image)
                CATransaction.commit()
            }
        }
    }

    private func acquireDividerNode(for divider: CrateSnapshot.Divider) -> DividerLayerNode {
        if let existing = activeDividers[divider.id] {
            existing.setTitle(divider.title)
            return existing
        }
        let node = dividerPool.popLast() ?? DividerLayerNode()
        node.setTitle(divider.title)
        stageLayer.addSublayer(node.root)
        activeDividers[divider.id] = node
        return node
    }

    private func recycleAllLayers() {
        for node in activeSleeves.values {
            node.root.removeFromSuperlayer()
            sleevePool.append(node)
        }
        activeSleeves.removeAll(keepingCapacity: true)
        for node in activeDividers.values {
            node.root.removeFromSuperlayer()
            dividerPool.append(node)
        }
        activeDividers.removeAll(keepingCapacity: true)
    }

    // MARK: Mouse, Scroll & Trackpad

    override func scrollWheel(with event: NSEvent) {
        guard !snapshot.sleeves.isEmpty else { return super.scrollWheel(with: event) }
        window?.makeFirstResponder(self)

        // Support both vertical and horizontal scrolling on trackpads and mice.
        let rawY = event.scrollingDeltaY
        let rawX = event.scrollingDeltaX
        let primary = abs(rawY) >= abs(rawX) ? rawY : -rawX
        let delta = event.isDirectionInvertedFromDevice ? -primary : primary

        if event.hasPreciseScrollingDeltas {
            if !event.momentumPhase.isEmpty {
                // Ignore synthetic OS momentum; our own spring-momentum integrator always settles squarely on a sleeve.
                return
            }
            didUseTrackpadThisGesture = true
            switch event.phase {
            case .began:
                physics.beginInteraction()
            case .changed:
                if !physics.isInteracting { physics.beginInteraction() }
                // ~78 pt of trackpad sweep flips one record sleeve.
                let sensitivity = max(sleeveSide * 0.30, 68.0)
                if reduceMotion {
                    if abs(delta) > 12 {
                        let dir = delta > 0 ? 1 : -1
                        physics.snapImmediately(to: physics.roundedIndex + dir, count: snapshot.sleeves.count)
                        layoutSceneLayers(animatedCrossfade: true)
                        reportFocusIfNeeded()
                    }
                } else {
                    physics.applyDirectDelta(Double(delta / sensitivity), count: snapshot.sleeves.count)
                    wakeDisplayLink()
                }
            case .ended, .cancelled:
                physics.endInteraction(count: snapshot.sleeves.count)
                wakeDisplayLink()
            default:
                if abs(delta) > 0.1 {
                    let sensitivity = max(sleeveSide * 0.30, 68.0)
                    physics.applyDirectDelta(Double(delta / sensitivity), count: snapshot.sleeves.count)
                    physics.endInteraction(count: snapshot.sleeves.count)
                    wakeDisplayLink()
                }
            }
        } else {
            // Discrete scroll wheel detent.
            guard abs(delta) > 0.01 else { return }
            didUseTrackpadThisGesture = false
            let step: Double = delta > 0 ? 1 : -1
            if reduceMotion {
                physics.snapImmediately(to: physics.roundedIndex + Int(step), count: snapshot.sleeves.count)
                layoutSceneLayers(animatedCrossfade: true)
                reportFocusIfNeeded()
            } else {
                physics.applyImpulse(step, count: snapshot.sleeves.count)
                wakeDisplayLink()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        dragMode = .none

        // 1. Check divider tabs first (they stick up cleanly above the sleeves).
        for hit in dividerHitRects where hit.rect.contains(point) {
            if reduceMotion {
                physics.snapImmediately(to: hit.sleeveIndex, count: snapshot.sleeves.count)
                layoutSceneLayers(animatedCrossfade: true)
                reportFocusIfNeeded()
            } else {
                physics.jump(to: hit.sleeveIndex, count: snapshot.sleeves.count)
                wakeDisplayLink()
            }
            return
        }

        // 2. Check sleeves front-to-back.
        for hit in sleeveHitRects where hit.rect.contains(point) {
            if abs(hit.offset) < 0.35 {
                dragMode = .pendingFrontSleeve(downPoint: point, index: hit.index)
            } else {
                dragMode = .pendingOtherClick(downPoint: point, targetIndex: hit.index)
            }
            return
        }

        // 3. Background bin drag scrubs the crate.
        dragMode = .scrubbingCrate(lastPoint: point)
        physics.beginInteraction()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .none:
            return
        case .pendingFrontSleeve(let downPoint, let index):
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) >= 6 else { return }
            // Dragging the front sleeve starts an AppKit drag session carrying the sample out to pads or DAWs.
            guard let sleeve = snapshot.sleeve(at: index),
                  let asset = sleeve.assets.first else {
                dragMode = .scrubbingCrate(lastPoint: point)
                physics.beginInteraction()
                return
            }
            dragMode = .none
            CrateDragCoordinator.isInternalDragActive = true
            let thumb = SleeveArtworkStore.shared.cachedArt(for: sleeve, pixelSize: Int(sleeveSide * 2))?.image
            let dragItem = CrateDragFactory.makeDraggingItem(
                asset: asset,
                session: session,
                originInView: point,
                thumbnail: thumb
            )
            beginDraggingSession(with: [dragItem], event: event, source: self)
        case .pendingOtherClick(let downPoint, _):
            guard hypot(point.x - downPoint.x, point.y - downPoint.y) >= 6 else { return }
            dragMode = .scrubbingCrate(lastPoint: point)
            physics.beginInteraction()
        case .scrubbingCrate(let lastPoint):
            // In native bottom-up coordinates, dragging downward (dy < 0) flips forward into the crate.
            let dy = lastPoint.y - point.y
            let dx = point.x - lastPoint.x
            let primary = abs(dy) >= abs(dx) ? dy : -dx
            dragMode = .scrubbingCrate(lastPoint: point)
            let sensitivity = max(sleeveSide * 0.32, 72.0)
            physics.applyDirectDelta(Double(primary / sensitivity), count: snapshot.sleeves.count)
            wakeDisplayLink()
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragMode = .none }
        switch dragMode {
        case .none:
            break
        case .pendingFrontSleeve(_, let index):
            guard let sleeve = snapshot.sleeve(at: index) else { return }
            if pulledSleeveID == sleeve.id {
                onReturnPulled?()
            } else {
                onPullSleeve?(sleeve.id)
            }
        case .pendingOtherClick(_, let targetIndex):
            if reduceMotion {
                physics.snapImmediately(to: targetIndex, count: snapshot.sleeves.count)
                layoutSceneLayers(animatedCrossfade: true)
                reportFocusIfNeeded()
            } else {
                physics.jump(to: targetIndex, count: snapshot.sleeves.count)
                wakeDisplayLink()
            }
        case .scrubbingCrate:
            physics.endInteraction(count: snapshot.sleeves.count)
            wakeDisplayLink()
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: // Left arrow -> previous sleeve
            stepKeyboard(-1)
        case 124: // Right arrow -> next sleeve
            stepKeyboard(1)
        case 126: // Up arrow -> deeper into crate (or previous row when pulled)
            if pulledSleeveID != nil {
                onArrowVertical?(-1)
            } else {
                stepKeyboard(1)
            }
        case 125: // Down arrow -> toward viewer (or next row when pulled)
            if pulledSleeveID != nil {
                onArrowVertical?(1)
            } else {
                stepKeyboard(-1)
            }
        case 36, 76: // Return / Enter -> pull current sleeve
            if let sleeve = snapshot.sleeve(at: physics.roundedIndex) {
                onPullSleeve?(sleeve.id)
            }
        case 53: // Escape -> return pulled record
            if pulledSleeveID != nil {
                onReturnPulled?()
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func stepKeyboard(_ delta: Int) {
        guard !snapshot.sleeves.isEmpty else { return }
        let base = physics.targetIndex ?? physics.roundedIndex
        let next = min(max(base + delta, 0), snapshot.sleeves.count - 1)
        if reduceMotion {
            physics.snapImmediately(to: next, count: snapshot.sleeves.count)
            layoutSceneLayers(animatedCrossfade: true)
            reportFocusIfNeeded()
        } else {
            physics.jump(to: next, count: snapshot.sleeves.count)
            wakeDisplayLink()
        }
    }

    // MARK: NSDraggingSource

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        CrateDragCoordinator.isInternalDragActive = false
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .incrementor }
    override func accessibilityLabel() -> String? { String(localized: "唱片箱") }

    override func accessibilityValue() -> Any? {
        guard let sleeve = snapshot.sleeve(at: physics.roundedIndex) else {
            return String(localized: "空唱片箱")
        }
        let artist = sleeve.source.artist
        let indexDesc = "\(physics.roundedIndex + 1) / \(snapshot.sleeves.count)"
        if artist.isEmpty {
            return "\(sleeve.source.title)，\(indexDesc)"
        }
        return "\(sleeve.source.title) - \(artist)，\(indexDesc)"
    }

    override func accessibilityPerformIncrement() -> Bool {
        stepKeyboard(1)
        return true
    }

    override func accessibilityPerformDecrement() -> Bool {
        stepKeyboard(-1)
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let sleeve = snapshot.sleeve(at: physics.roundedIndex) else { return false }
        if pulledSleeveID == sleeve.id {
            onReturnPulled?()
        } else {
            onPullSleeve?(sleeve.id)
        }
        return true
    }

    // MARK: 3D Sleeve & Divider Sublayer Nodes

    private final class SleeveLayerNode {
        let root = CATransformLayer()
        private let frontFace = CALayer()
        private let artLayer = CALayer()
        private let wearLayer = CALayer()
        private let sheenLayer = CAGradientLayer()
        private let shadeLayer = CALayer()
        private let rimHighlight = CALayer()
        private let backFace = CALayer()
        private let topEdge = CALayer()
        private let leftEdge = CALayer()
        private let rightEdge = CALayer()
        private let pulledSlotOutline = CAShapeLayer()

        var boundSleeveID: String?
        private let thickness: CGFloat = 6.5

        init() {
            // Hinge around the bottom center edge of the sleeve so flipping tilts naturally from the floor.
            root.anchorPoint = CGPoint(x: 0.5, y: 0.0)

            // Front cardboard cover face (z = 0, facing +Z).
            frontFace.backgroundColor = NSColor(hex: 0x262321).cgColor
            frontFace.cornerRadius = 3
            frontFace.masksToBounds = true
            frontFace.isDoubleSided = false
            frontFace.borderWidth = 1
            frontFace.borderColor = NSColor.black.withAlphaComponent(0.55).cgColor

            artLayer.contentsGravity = .resizeAspectFill
            frontFace.addSublayer(artLayer)

            // Subtle cardboard scuffing & faint LP ring wear.
            wearLayer.contentsGravity = .resize
            wearLayer.opacity = 0.85
            frontFace.addSublayer(wearLayer)

            // Moving shrink-wrap specular highlight that glides with the sleeve tilt angle.
            sheenLayer.colors = [
                NSColor.clear.cgColor,
                NSColor.white.withAlphaComponent(0.03).cgColor,
                NSColor.white.withAlphaComponent(0.15).cgColor,
                NSColor.white.withAlphaComponent(0.025).cgColor,
                NSColor.clear.cgColor,
            ]
            sheenLayer.locations = [0, 0.36, 0.50, 0.64, 1]
            sheenLayer.startPoint = CGPoint(x: 0.1, y: 0.0)
            sheenLayer.endPoint = CGPoint(x: 0.9, y: 1.0)
            frontFace.addSublayer(sheenLayer)

            // Top overhead light edge catch.
            rimHighlight.backgroundColor = NSColor(srgbRed: 1, green: 0.96, blue: 0.90, alpha: 0.24).cgColor
            frontFace.addSublayer(rimHighlight)

            // Depth darkening overlay for sleeves deeper in the crate.
            shadeLayer.backgroundColor = NSColor(hex: 0x0B0A09).cgColor
            shadeLayer.opacity = 0
            frontFace.addSublayer(shadeLayer)

            // Back cardboard jacket face (z = -thickness, facing -Z) seen on flipped-forward sleeves.
            backFace.backgroundColor = NSColor(hex: 0x1D1B19).cgColor
            backFace.cornerRadius = 3
            backFace.isDoubleSided = false
            backFace.borderWidth = 1
            backFace.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor

            // Physical 3D cardboard top spine edge (perpendicular to front/back, facing +Y toward eye).
            topEdge.contents = SleeveDetailTextures.cardboardTopEdge
            topEdge.contentsGravity = .resize
            topEdge.backgroundColor = NSColor(srgbRed: 0.72, green: 0.68, blue: 0.62, alpha: 1).cgColor

            // Side cardboard edges for subtle physical depth.
            leftEdge.backgroundColor = NSColor(hex: 0x3D3935).cgColor
            rightEdge.backgroundColor = NSColor(hex: 0x2F2C29).cgColor

            // Subtle empty-slot outline shown in the bin while this exact record is pulled aside.
            // Keep fill transparent so the next sleeve behind stays clean and unobstructed.
            pulledSlotOutline.fillColor = nil
            pulledSlotOutline.strokeColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.26).cgColor
            pulledSlotOutline.lineWidth = 1
            pulledSlotOutline.lineDashPattern = [5, 5]
            pulledSlotOutline.isHidden = true

            root.addSublayer(backFace)
            root.addSublayer(topEdge)
            root.addSublayer(leftEdge)
            root.addSublayer(rightEdge)
            root.addSublayer(frontFace)
            root.addSublayer(pulledSlotOutline)
        }

        func setArtwork(_ image: CGImage?) {
            artLayer.contents = image
        }

        func setWearVariant(_ variant: Int) {
            if SleeveDetailTextures.wearVariants.indices.contains(variant) {
                wearLayer.contents = SleeveDetailTextures.wearVariants[variant]
            }
        }

        func apply(
            side: CGFloat,
            pose: SleevePose,
            isFront: Bool,
            isPulled: Bool,
            isFavorite: Bool,
            sampleCount: Int
        ) {
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            root.bounds = rect
            root.position = CGPoint(x: pose.x, y: pose.y)
            root.opacity = pose.opacity

            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, 0, 0, pose.z)
            t = CATransform3DRotate(t, pose.tiltX, 1, 0, 0)
            root.transform = t

            // Front face
            frontFace.frame = rect
            frontFace.isHidden = isPulled
            artLayer.frame = rect
            wearLayer.frame = rect
            shadeLayer.frame = rect
            shadeLayer.opacity = pose.shade
            rimHighlight.frame = CGRect(x: 0, y: side - 1, width: side, height: 1)
            frontFace.borderColor = isFront
                ? NSColor(hex: 0xF3EBDC).withAlphaComponent(0.28).cgColor
                : NSColor.black.withAlphaComponent(0.6).cgColor

            // Moving diagonal cellophane highlight follows tilt angle.
            sheenLayer.frame = rect
            let shift = pose.sheenShift * 0.42
            sheenLayer.startPoint = CGPoint(x: 0.05 + shift, y: 0.0)
            sheenLayer.endPoint = CGPoint(x: 0.85 + shift, y: 1.0)
            sheenLayer.opacity = isFront ? 1.0 : max(0.25, 1.0 - pose.shade * 1.1)

            // Back cardboard face
            backFace.frame = rect
            backFace.isHidden = isPulled
            var backT = CATransform3DMakeTranslation(0, 0, -thickness)
            backT = CATransform3DRotate(backT, .pi, 0, 1, 0)
            backFace.transform = backT

            // 3D top cardboard thickness edge
            topEdge.bounds = CGRect(x: 0, y: 0, width: side, height: thickness)
            topEdge.position = CGPoint(x: side * 0.5, y: side)
            topEdge.isHidden = isPulled
            var topT = CATransform3DMakeTranslation(0, 0, -thickness * 0.5)
            topT = CATransform3DRotate(topT, -.pi * 0.5, 1, 0, 0)
            topEdge.transform = topT
            topEdge.opacity = max(0.32, 1.0 - pose.shade * 0.65)

            // Left & right cardboard thickness strips
            leftEdge.bounds = CGRect(x: 0, y: 0, width: thickness, height: side)
            leftEdge.position = CGPoint(x: 0, y: side * 0.5)
            leftEdge.isHidden = isPulled
            var leftT = CATransform3DMakeTranslation(0, 0, -thickness * 0.5)
            leftT = CATransform3DRotate(leftT, -.pi * 0.5, 0, 1, 0)
            leftEdge.transform = leftT

            rightEdge.bounds = CGRect(x: 0, y: 0, width: thickness, height: side)
            rightEdge.position = CGPoint(x: side, y: side * 0.5)
            rightEdge.isHidden = isPulled
            var rightT = CATransform3DMakeTranslation(0, 0, -thickness * 0.5)
            rightT = CATransform3DRotate(rightT, .pi * 0.5, 0, 1, 0)
            rightEdge.transform = rightT

            // Empty slot marker when this exact sleeve is pulled aside.
            pulledSlotOutline.isHidden = !isPulled
            if isPulled {
                pulledSlotOutline.frame = rect
                pulledSlotOutline.path = CGPath(roundedRect: rect.insetBy(dx: 3, dy: 3), cornerWidth: 4, cornerHeight: 4, transform: nil)
            }
        }
    }

    private final class DividerLayerNode {
        let root = CATransformLayer()
        private let bodyLayer = CALayer()
        private let tabLayer = CALayer()
        private let shadeLayer = CALayer()
        private var currentTitle = ""
        private var currentWidth: CGFloat = 0

        init() {
            root.anchorPoint = CGPoint(x: 0.5, y: 0.0)

            // Subtle dark cardstock spine behind sleeves; only the upper rim & tab peek out.
            bodyLayer.backgroundColor = NSColor(hex: 0x2B2724).cgColor
            bodyLayer.borderWidth = 1
            bodyLayer.borderColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.14).cgColor
            bodyLayer.cornerRadius = 3

            tabLayer.contentsGravity = .resize
            tabLayer.shadowColor = NSColor.black.cgColor
            tabLayer.shadowOpacity = 0.42
            tabLayer.shadowRadius = 2.5
            tabLayer.shadowOffset = CGSize(width: 0, height: -1)

            shadeLayer.backgroundColor = NSColor(hex: 0x0B0A09).cgColor
            shadeLayer.cornerRadius = 4
            shadeLayer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            shadeLayer.opacity = 0
            tabLayer.addSublayer(shadeLayer)

            root.addSublayer(bodyLayer)
            root.addSublayer(tabLayer)
        }

        func setTitle(_ title: String) {
            guard title != currentTitle else { return }
            currentTitle = title
            currentWidth = 0 // Force crisp redraw on next apply
        }

        func apply(side: CGFloat, pose: SleevePose, tabSlot: Int) {
            let tabH: CGFloat = 27
            let totalH = side + tabH
            root.bounds = CGRect(x: 0, y: 0, width: side, height: totalH)
            root.position = CGPoint(x: pose.x, y: pose.y)
            root.opacity = pose.opacity

            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, 0, 0, pose.z)
            t = CATransform3DRotate(t, pose.tiltX, 1, 0, 0)
            root.transform = t

            bodyLayer.frame = CGRect(x: 0, y: 0, width: side, height: side + 2)

            let tabW = floor(min(max(side * 0.34, 78), 112))
            let slots: [CGFloat] = [floor(side * 0.04), floor((side - tabW) * 0.5), floor(side - tabW - side * 0.04)]
            let tabX = slots[tabSlot % 3]
            tabLayer.frame = CGRect(x: tabX, y: side, width: tabW, height: tabH)
            shadeLayer.frame = tabLayer.bounds
            shadeLayer.opacity = pose.shade

            if abs(tabW - currentWidth) > 0.5 {
                currentWidth = tabW
                tabLayer.contents = Self.renderTabImage(title: currentTitle, width: tabW, height: tabH)
            }
        }

        private static func renderTabImage(title: String, width: CGFloat, height: CGFloat) -> CGImage? {
            let scale: CGFloat = 2.0
            let pw = max(Int(width * scale), 40)
            let ph = max(Int(height * scale), 20)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(
                data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.scaleBy(x: scale, y: scale)

            // Chamfered record-shop divider card tab in warm cream-kraft cardstock.
            let r: CGFloat = 5
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: height - r))
            path.addQuadCurve(to: CGPoint(x: r, y: height), control: CGPoint(x: 0, y: height))
            path.addLine(to: CGPoint(x: width - r, y: height))
            path.addQuadCurve(to: CGPoint(x: width, y: height - r), control: CGPoint(x: width, y: height))
            path.addLine(to: CGPoint(x: width, y: 0))
            path.closeSubpath()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()

            let bgColors = [
                CGColor(srgbRed: 0.90, green: 0.86, blue: 0.79, alpha: 1),
                CGColor(srgbRed: 0.82, green: 0.78, blue: 0.71, alpha: 1),
            ] as CFArray
            if let grad = CGGradient(colorsSpace: space, colors: bgColors, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: height), end: CGPoint(x: 0, y: 0), options: [])
            }

            // Warm amber-terracotta shop tab header strip.
            ctx.setFillColor(CGColor(srgbRed: 0.86, green: 0.54, blue: 0.25, alpha: 1))
            ctx.fill(CGRect(x: 0, y: height - 3, width: width, height: 3))

            // Subtle handwritten-feel bold ink title.
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byTruncatingTail
            let font = NSFont(name: "Noteworthy-Bold", size: 12.5)
                ?? NSFont.systemFont(ofSize: 12, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor(hex: 0x1A1715),
                .paragraphStyle: style,
            ]
            let attr = NSAttributedString(string: title, attributes: attrs)
            let textSize = attr.size()
            let textY = floor((height - 3 - textSize.height) * 0.5)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            attr.draw(in: CGRect(x: 6, y: textY, width: width - 12, height: textSize.height + 2))
            NSGraphicsContext.restoreGraphicsState()

            ctx.restoreGState()

            // Crisp hairline border.
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.setLineWidth(1)
            ctx.strokePath()

            return ctx.makeImage()
        }
    }
}
