import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// High-frame-rate AppKit waveform surface. Waveform, ruler/grid, slice tints, selection,
/// markers, cursor and playhead live on separate layers; playhead and edge auto-scroll run
/// on a CADisplayLink that pauses whenever nothing moves.
struct WaveformCanvasView: NSViewRepresentable {
    let session: SamplerSession
    let viewport: DeckViewportCoordinator
    let waveformRevision: Int
    let tempo: TempoEstimate?
    let selection: Range<Int>?
    let markers: [SliceMarker]
    let cursor: Int
    let isDeckPlaying: Bool
    let isLiveChop: Bool
    let previewedSliceIndex: Int?
    let selectedPad: Int
    let selectedPadRange: Range<Double>?
    let selectedPadColor: NSColor
    let deckRevealRevision: Int
    let onDropFile: (URL) -> Void

    func makeNSView(context: Context) -> WaveformCanvasNSView {
        let view = WaveformCanvasNSView(session: session, viewport: viewport)
        view.onDropFile = onDropFile
        return view
    }

    func updateNSView(_ view: WaveformCanvasNSView, context: Context) {
        view.onDropFile = onDropFile
        view.apply(session: session,
                   waveformRevision: waveformRevision,
                   tempo: tempo,
                   selection: selection,
                   markers: markers,
                   cursor: cursor,
                   isDeckPlaying: isDeckPlaying,
                   isLiveChop: isLiveChop,
                   previewedSliceIndex: previewedSliceIndex,
                   selectedPad: selectedPad,
                   selectedPadRange: selectedPadRange,
                   selectedPadColor: selectedPadColor,
                   deckRevealRevision: deckRevealRevision)
    }
}

@MainActor
final class WaveformCanvasNSView: NSView {
    static let rulerHeight: CGFloat = 22

    private let session: SamplerSession
    private let viewport: DeckViewportCoordinator
    private var viewportToken: UUID?
    private var hitToken: UUID?
    var onDropFile: ((URL) -> Void)?

    // MARK: Separate CALayers

    private let gridAndRulerLayer = CALayer()
    private let sliceTintLayer = CALayer()
    private let activeSliceLayer = CALayer()
    private let activeSliceTopBar = CALayer()
    private let activePadSliceLayer = CALayer()
    private let activePadSliceTopBar = CALayer()
    private let waveformLayer = CALayer()

    private let selectedPadContainer = CALayer()
    private let selectedPadFillLayer = CALayer()
    private let selectedPadTopBar = CALayer()
    private let selectedPadBottomBar = CALayer()
    private let selectedPadStartEdge = CALayer()
    private let selectedPadEndEdge = CALayer()
    private let selectedPadStartGrip = CAShapeLayer()
    private let selectedPadEndGrip = CAShapeLayer()

    private let selectionContainer = CALayer()
    private let selectionFillLayer = CALayer()
    private let selectionTopBorder = CALayer()
    private let selectionBottomBorder = CALayer()
    private let selectionLeftEdge = CALayer()
    private let selectionRightEdge = CALayer()
    private let selectionLeftHandle = CAShapeLayer()
    private let selectionRightHandle = CAShapeLayer()

    private let markersLayer = CALayer()

    private let cursorLayer = CALayer()
    private let cursorCaret = CAShapeLayer()

    private let playheadLayer = CALayer()
    private let playheadGlow = CALayer()
    private let playheadCaret = CAShapeLayer()

    private let padPlayheadLayer = CALayer()
    private let padPlayheadGlow = CALayer()
    private let padPlayheadCaret = CAShapeLayer()

    private let dropBorderLayer = CAShapeLayer()

    // MARK: Cached render keys

    private struct GridKey: Equatable {
        var visible: Range<Double>
        var size: CGSize
        var scale: CGFloat
        var tempo: TempoEstimate?
        var sampleRate: Double
        var frameCount: Int
    }

    private struct WaveKey: Equatable {
        var visible: Range<Double>
        var size: CGSize
        var scale: CGFloat
        var revision: Int
    }

    private struct TintKey: Equatable {
        var visible: Range<Double>
        var size: CGSize
        var scale: CGFloat
        var selection: Range<Int>?
        var markers: [SliceMarker]
    }

    private struct MarkerKey: Equatable {
        var visible: Range<Double>
        var size: CGSize
        var scale: CGFloat
        var selection: Range<Int>?
        var markers: [SliceMarker]
        var hoveredMarkerID: UUID?
        var hoveredStartFlag: Bool
        var soundingSliceIndex: Int?
        var selectedSliceIndex: Int?
    }

    private var lastGridKey: GridKey?
    private var lastWaveKey: WaveKey?
    private var lastTintKey: TintKey?
    private var lastMarkerKey: MarkerKey?
    private var flagHitBoxes: [WaveformRenderer.FlagHitBox] = []

    // MARK: Snapshot state

    private var visible: Range<Double> = 0..<1
    private var waveformRevision = -1
    private var tempo: TempoEstimate?
    private var selection: Range<Int>?
    private var markers: [SliceMarker] = []
    private var cursorFrame = 0
    private var isDeckPlaying = false
    private var isLiveChop = false
    private var previewedSliceIndex: Int?
    private var selectedPad = 0
    private var selectedPadRange: Range<Double>?
    private var selectedPadColor: NSColor = SK.padNSColor(0)
    private var deckRevealRevision = -1
    private var selectedPadStartGripRect: CGRect = .null
    private var selectedPadEndGripRect: CGRect = .null
    private var hoveredPadEdge: Int = 0 // -1 start, 1 end, 0 none

    private struct TrackedPadPlayback {
        var pad: Int
        var range: Range<Double>
        var reverse: Bool
        var color: NSColor
    }
    private var trackedPadPlaybacks: [TrackedPadPlayback] = []
    private var activePadHighlightRange: Range<Double>?
    private var activePadHighlightColor: NSColor = NSColor(hex: 0xF2A65A)

    // MARK: Interaction & CADisplayLink

    private enum DragMode {
        case none
        case selecting(anchorFrame: Int, startPoint: CGPoint, didMove: Bool)
        case resizingLeft(fixedUpper: Int, linked: [SamplerSession.LinkedPadBoundary])
        case resizingRight(fixedLower: Int, linked: [SamplerSession.LinkedPadBoundary])
        case movingMarker(id: UUID, sliceIndex: Int?, sliceRange: Range<Int>?,
                          linked: [SamplerSession.LinkedPadBoundary],
                          grabOffsetX: CGFloat, startPoint: CGPoint, didMove: Bool)
        case movingStartFlag(sliceRange: Range<Int>, upperLimit: Int,
                             linked: [SamplerSession.LinkedPadBoundary],
                             grabOffsetX: CGFloat, startPoint: CGPoint, didMove: Bool)
        case draggingPadEdge(drag: SamplerSession.PadDeckEdgeDrag)
        case scrubbingRuler
    }

    private var dragMode: DragMode = .none
    private var dragHitHandleLimit = false
    private var lastDragPoint: CGPoint = .zero
    private var lastDragModifiers: NSEvent.ModifierFlags = []
    private var hoveredMarkerID: UUID?
    private var hoveredStartFlag = false
    private var hoveredEdge: Int = 0 // -1 left, 1 right, 0 none
    private var soundingSliceIndex: Int?
    private var trackingArea: NSTrackingArea?

    private var displayDriver: DisplayLinkDriver?
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var lastDeckPlayheadX: CGFloat = .nan
    private var lastPadPlayheadX: CGFloat = .nan

    init(session: SamplerSession, viewport: DeckViewportCoordinator) {
        self.session = session
        self.viewport = viewport
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        configureLayers()
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "主波形视图"))

        displayDriver = DisplayLinkDriver(preferredFPS: 60) { [weak self] in
            self?.onDisplayTick()
        }

        viewportToken = viewport.subscribe { [weak self] range in
            self?.applyVisibleFromCoordinator(range)
        }
        visible = DeckViewportCoordinator.clamped(session.deck.visible, totalFrames: session.deck.frameCount)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configureLayers() {
        guard let root = layer else { return }

        for sub in [gridAndRulerLayer, sliceTintLayer, activeSliceLayer, activePadSliceLayer, waveformLayer,
                    selectionContainer, selectedPadContainer, markersLayer, cursorLayer, padPlayheadLayer, playheadLayer, dropBorderLayer] {
            sub.contentsGravity = .resize
            root.addSublayer(sub)
        }

        // Persistent selected-pad slice bracket & directly draggable start/end handles.
        for grip in [selectedPadStartGrip, selectedPadEndGrip] {
            grip.strokeColor = NSColor(hex: 0x0C0B0A).withAlphaComponent(0.75).cgColor
            grip.lineWidth = 1
        }
        for sub in [selectedPadFillLayer, selectedPadTopBar, selectedPadBottomBar,
                    selectedPadStartEdge, selectedPadEndEdge, selectedPadStartGrip, selectedPadEndGrip] {
            selectedPadContainer.addSublayer(sub)
        }
        selectedPadContainer.isHidden = true

        // Sounding slice wash + lit top highlight bar.
        activeSliceLayer.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.13).cgColor
        activeSliceLayer.isHidden = true
        activeSliceTopBar.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.85).cgColor
        activeSliceLayer.addSublayer(activeSliceTopBar)

        // Same-source pad slice highlight wash + lit top bar.
        activePadSliceLayer.backgroundColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.15).cgColor
        activePadSliceLayer.isHidden = true
        activePadSliceTopBar.backgroundColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.92).cgColor
        activePadSliceLayer.addSublayer(activePadSliceTopBar)

        // Selection sublayers.
        selectionFillLayer.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.085).cgColor
        selectionTopBorder.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.55).cgColor
        selectionBottomBorder.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.55).cgColor
        selectionLeftEdge.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.92).cgColor
        selectionRightEdge.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.92).cgColor
        for handle in [selectionLeftHandle, selectionRightHandle] {
            handle.fillColor = NSColor(hex: 0xEC4949).cgColor
            handle.strokeColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.45).cgColor
            handle.lineWidth = 1
        }
        for sub in [selectionFillLayer, selectionTopBorder, selectionBottomBorder,
                    selectionLeftEdge, selectionRightEdge, selectionLeftHandle, selectionRightHandle] {
            selectionContainer.addSublayer(sub)
        }
        selectionContainer.isHidden = true

        // Cursor layer (audition start mark).
        cursorLayer.backgroundColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.72).cgColor
        cursorCaret.fillColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.85).cgColor
        cursorLayer.addSublayer(cursorCaret)
        cursorLayer.isHidden = true

        // Playhead layer (SK.accent red when sounding).
        playheadGlow.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.32).cgColor
        playheadLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.shadowOpacity = 0.85
        playheadLayer.shadowRadius = 4
        playheadLayer.shadowOffset = .zero
        playheadCaret.fillColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.addSublayer(playheadGlow)
        playheadLayer.addSublayer(playheadCaret)
        playheadLayer.isHidden = true

        // Pad-triggered slice playhead layer (tinted to the sounding pad's colour).
        padPlayheadGlow.backgroundColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.32).cgColor
        padPlayheadLayer.backgroundColor = NSColor(hex: 0xF2A65A).cgColor
        padPlayheadLayer.shadowColor = NSColor(hex: 0xF2A65A).cgColor
        padPlayheadLayer.shadowOpacity = 0.85
        padPlayheadLayer.shadowRadius = 4
        padPlayheadLayer.shadowOffset = .zero
        padPlayheadCaret.fillColor = NSColor(hex: 0xF2A65A).cgColor
        padPlayheadLayer.addSublayer(padPlayheadGlow)
        padPlayheadLayer.addSublayer(padPlayheadCaret)
        padPlayheadLayer.isHidden = true

        // File drop highlight border.
        dropBorderLayer.fillColor = nil
        dropBorderLayer.strokeColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.85).cgColor
        dropBorderLayer.lineWidth = 2
        dropBorderLayer.isHidden = true
    }

    // MARK: - Window & DisplayLink Lifecycle

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            subscribePadHits()
            displayDriver?.attach(to: self)
            updateDisplayLinkActivity()
            refreshAllLayers()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            displayDriver?.detach()
            unsubscribePadHits()
            if let token = viewportToken {
                viewport.unsubscribe(token)
                viewportToken = nil
            }
        } else {
            if viewportToken == nil {
                viewportToken = viewport.subscribe { [weak self] range in
                    self?.applyVisibleFromCoordinator(range)
                }
            }
            subscribePadHits()
        }
    }

    private func subscribePadHits() {
        guard hitToken == nil else { return }
        hitToken = session.onHit { [weak self] hit in
            guard let self, !hit.isRelease else { return }
            self.handlePadHit(hit)
        }
    }

    private func unsubscribePadHits() {
        if let token = hitToken {
            session.removeHitHandler(token)
            hitToken = nil
        }
    }

    private func handlePadHit(_ hit: PadHit) {
        guard let range = session.deckRange(forPad: hit.pad),
              session.project.pads.indices.contains(hit.pad) else { return }
        let settings = session.project.pads[hit.pad]
        let color = SK.padNSColor(settings.colorIndex)
        trackedPadPlaybacks.removeAll { $0.pad == hit.pad }
        trackedPadPlaybacks.append(TrackedPadPlayback(
            pad: hit.pad, range: range, reverse: settings.reverse, color: color
        ))

        if case .none = dragMode {
            revealFrameRangeIfNeeded(range)
        }
        updatePlayheadNow()
        updateDisplayLinkActivity()
    }

    private func revealFrameRangeIfNeeded(_ range: Range<Double>, ensureEditableWidth: Bool = false) {
        let total = Double(max(session.deck.frameCount, 1))
        guard session.deck.frameCount > 0 else { return }
        let sliceLen = max(range.upperBound - range.lowerBound, 1)
        var span = max(visible.upperBound - visible.lowerBound, 1)

        // When explicitly clicking a pad on a long zoomed-out song, zoom in just enough so
        // its Start/End handles are comfortably draggable while preserving neighboring slices.
        if ensureEditableWidth, bounds.width > 120 {
            let slicePx = CGFloat(sliceLen / span) * bounds.width
            if slicePx < 36, sliceLen < total * 0.5 {
                let targetSpan = min(total, max(sliceLen * 4.5, Double(DeckViewportCoordinator.minimumVisibleFrames)))
                let center = (range.lowerBound + range.upperBound) * 0.5
                let targetLower = center - targetSpan * 0.5
                viewport.setVisible(targetLower..<(targetLower + targetSpan), in: session.deck)
                return
            }
        }

        // Already comfortably in view: keep the user's current scroll position steady.
        if visible.contains(range.lowerBound)
            && (range.upperBound <= visible.upperBound || sliceLen > span * 0.85) {
            return
        }
        let targetLower: Double
        if span >= sliceLen * 1.25 {
            targetLower = (range.lowerBound + range.upperBound) * 0.5 - span * 0.5
        } else {
            targetLower = range.lowerBound - span * 0.12
        }
        span = max(span, 1)
        viewport.setVisible(targetLower..<(targetLower + span), in: session.deck)
    }

    private var needsAnimationLoop: Bool {
        if isDeckPlaying { return true }
        if isEdgeAutoScrolling { return true }
        if !trackedPadPlaybacks.isEmpty { return true }
        if session.engine.status().deckFrame >= 0 { return true }
        return false
    }

    private var isEdgeAutoScrolling: Bool {
        switch dragMode {
        case .selecting(_, _, let moved) where moved:
            return lastDragPoint.x < 0 || lastDragPoint.x > bounds.width
        case .resizingLeft, .resizingRight:
            return lastDragPoint.x < 0 || lastDragPoint.x > bounds.width
        case .movingMarker(_, _, _, _, _, _, let moved) where moved:
            return lastDragPoint.x < 0 || lastDragPoint.x > bounds.width
        case .movingStartFlag(_, _, _, _, _, let moved) where moved:
            return lastDragPoint.x < 0 || lastDragPoint.x > bounds.width
        case .draggingPadEdge:
            return lastDragPoint.x < 0 || lastDragPoint.x > bounds.width
        default:
            return false
        }
    }

    private func updateDisplayLinkActivity() {
        let active = needsAnimationLoop
        if active, displayDriver?.isRunning != true {
            lastFrameTimestamp = CACurrentMediaTime()
        }
        displayDriver?.setRunning(active)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        let waveRect = CGRect(x: 0, y: Self.rulerHeight, width: b.width, height: max(b.height - Self.rulerHeight, 1))
        gridAndRulerLayer.frame = b
        sliceTintLayer.frame = b
        waveformLayer.frame = waveRect
        selectionContainer.frame = b
        selectedPadContainer.frame = b
        markersLayer.frame = b
        dropBorderLayer.frame = b
        dropBorderLayer.path = CGPath(roundedRect: b.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 7, cornerHeight: 7, transform: nil)
        CATransaction.commit()
        refreshAllLayers()
    }

    // MARK: - SwiftUI / Coordinator Sync

    func apply(session: SamplerSession, waveformRevision: Int, tempo: TempoEstimate?,
               selection: Range<Int>?, markers: [SliceMarker], cursor: Int,
               isDeckPlaying: Bool, isLiveChop: Bool, previewedSliceIndex: Int?,
               selectedPad: Int, selectedPadRange: Range<Double>?, selectedPadColor: NSColor,
               deckRevealRevision: Int) {
        let revChanged = self.waveformRevision != waveformRevision
        let startedDeckPlay = !self.isDeckPlaying && isDeckPlaying
        let previewChanged = self.previewedSliceIndex != previewedSliceIndex
        let revealChanged = self.deckRevealRevision != deckRevealRevision
        self.waveformRevision = waveformRevision
        self.tempo = tempo
        self.selection = selection
        self.markers = markers
        self.cursorFrame = cursor
        self.isDeckPlaying = isDeckPlaying
        self.isLiveChop = isLiveChop
        self.previewedSliceIndex = previewedSliceIndex
        self.selectedPad = selectedPad
        self.selectedPadRange = selectedPadRange
        self.selectedPadColor = selectedPadColor
        self.deckRevealRevision = deckRevealRevision

        if revChanged {
            visible = DeckViewportCoordinator.clamped(session.deck.visible, totalFrames: session.deck.frameCount)
            soundingSliceIndex = nil
            trackedPadPlaybacks.removeAll()
            activePadHighlightRange = nil
        }
        if startedDeckPlay || previewChanged {
            playheadWasInView = true
            lastTickVisible = nil
            if let idx = previewedSliceIndex, session.deck.slices.indices.contains(idx) {
                let slice = session.deck.slices[idx]
                revealFrameRangeIfNeeded(Double(slice.lowerBound)..<Double(slice.upperBound))
            }
        }
        if revealChanged, case .none = dragMode, let padRange = selectedPadRange {
            revealFrameRangeIfNeeded(padRange, ensureEditableWidth: true)
        }

        updateAccessibilitySummary()
        refreshAllLayers()
        updatePlayheadNow()
        updateDisplayLinkActivity()
    }

    private func applyVisibleFromCoordinator(_ range: Range<Double>) {
        visible = range
        refreshAllLayers()
        updatePlayheadNow()
    }

    private func updateAccessibilitySummary() {
        let deck = session.deck
        guard deck.frameCount > 0 else {
            setAccessibilityValue(String(localized: "空"))
            return
        }
        let sliceCount = deck.slices.count
        if let selection {
            let dur = DeckFormatting.duration(Double(selection.count) / deck.sampleRate)
            setAccessibilityValue(String(localized: "选区时长 \(dur)，\(sliceCount) 个切片"))
        } else {
            let dur = DeckFormatting.duration(Double(deck.frameCount) / deck.sampleRate)
            setAccessibilityValue(String(localized: "全曲时长 \(dur)，\(sliceCount) 个切片"))
        }
    }

    // MARK: - Layer Rendering (Cached by Key)

    private var backingScale: CGFloat { max(window?.backingScaleFactor ?? 1, 1) }

    private func refreshAllLayers() {
        guard bounds.width > 1, bounds.height > Self.rulerHeight + 1 else { return }
        let scale = backingScale
        let deck = session.deck

        // 1. Ruler & grid
        let gKey = GridKey(visible: visible, size: bounds.size, scale: scale,
                           tempo: tempo, sampleRate: deck.sampleRate, frameCount: deck.frameCount)
        if gKey != lastGridKey {
            lastGridKey = gKey
            let img = WaveformRenderer.renderRulerAndGrid(
                visible: visible, size: bounds.size, scale: scale,
                rulerHeight: Self.rulerHeight, tempo: tempo,
                sampleRate: deck.sampleRate, frameCount: deck.frameCount
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gridAndRulerLayer.contentsScale = scale
            gridAndRulerLayer.contents = img
            CATransaction.commit()
        }

        // 2. Waveform bitmap
        let waveSize = CGSize(width: bounds.width, height: max(bounds.height - Self.rulerHeight, 1))
        let wKey = WaveKey(visible: visible, size: waveSize, scale: scale, revision: waveformRevision)
        if wKey != lastWaveKey {
            lastWaveKey = wKey
            let img = deck.waveform.flatMap {
                WaveformRenderer.renderWaveform(waveform: $0, visible: visible, size: waveSize, scale: scale)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            waveformLayer.contentsScale = scale
            waveformLayer.contents = img
            CATransaction.commit()
        }

        // 3. Slice alternating tints & dim masks
        let tKey = TintKey(visible: visible, size: bounds.size, scale: scale,
                           selection: selection, markers: markers)
        if tKey != lastTintKey {
            lastTintKey = tKey
            let img = WaveformRenderer.renderSliceTints(
                visible: visible, size: bounds.size, scale: scale,
                rulerHeight: Self.rulerHeight, selection: selection, slices: deck.slices
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            sliceTintLayer.contentsScale = scale
            sliceTintLayer.contents = img
            CATransaction.commit()
        }

        // 4. Selection & selected-pad slice layers (instant geometry update, no bitmap work)
        layoutSelectionLayers()
        layoutSelectedPadLayer()

        // 5. Markers & slice flags
        refreshMarkersLayer()

        // 6. Cursor & sounding slice layers
        layoutCursorLayer()
        layoutActiveSliceLayer()
        layoutActivePadSliceLayer()
    }

    private func refreshMarkersLayer() {
        guard bounds.width > 1, bounds.height > Self.rulerHeight + 1 else { return }
        let scale = backingScale
        let mKey = MarkerKey(visible: visible, size: bounds.size, scale: scale,
                             selection: selection, markers: markers,
                             hoveredMarkerID: hoveredMarkerID, hoveredStartFlag: hoveredStartFlag,
                             soundingSliceIndex: soundingSliceIndex,
                             selectedSliceIndex: previewedSliceIndex)
        guard mKey != lastMarkerKey else { return }
        lastMarkerKey = mKey
        let result = WaveformRenderer.renderMarkers(
            visible: visible, size: bounds.size, scale: scale,
            rulerHeight: Self.rulerHeight, selection: selection,
            markers: markers, slices: session.deck.slices,
            hoveredMarkerID: hoveredMarkerID, hoveredStartFlag: hoveredStartFlag,
            soundingSliceIndex: soundingSliceIndex,
            selectedSliceIndex: previewedSliceIndex
        )
        flagHitBoxes = result.hitBoxes
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markersLayer.contentsScale = scale
        markersLayer.contents = result.image
        CATransaction.commit()
    }

    private func layoutSelectionLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let selection, session.deck.frameCount > 0 else {
            selectionContainer.isHidden = true
            return
        }

        let scale = backingScale
        let onePx = 1 / scale
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)
        let waveHeight = max(bounds.height - waveTop, 1)
        let x0 = frameToX(Double(selection.lowerBound))
        let x1 = frameToX(Double(selection.upperBound))

        if x1 < -20 || x0 > bounds.width + 20 {
            selectionContainer.isHidden = true
            return
        }

        selectionContainer.isHidden = false
        let clippedLeft = max(x0, 0)
        let clippedRight = min(x1, bounds.width)
        let fillW = max(clippedRight - clippedLeft, 0)
        selectionFillLayer.frame = CGRect(x: clippedLeft, y: waveTop, width: fillW, height: waveHeight)
        selectionTopBorder.frame = CGRect(x: clippedLeft, y: waveTop, width: fillW, height: onePx)
        selectionBottomBorder.frame = CGRect(x: clippedLeft, y: bounds.height - onePx, width: fillW, height: onePx)

        let sx0 = DeckFormatting.snapPixel(x0, scale: scale)
        let sx1 = DeckFormatting.snapPixel(x1, scale: scale)
        let showLeft = sx0 >= -10 && sx0 <= bounds.width + 10
        let showRight = sx1 >= -10 && sx1 <= bounds.width + 10

        selectionLeftEdge.isHidden = !showLeft
        selectionLeftHandle.isHidden = !showLeft
        if showLeft {
            selectionLeftEdge.frame = CGRect(x: sx0, y: waveTop, width: onePx, height: waveHeight)
            let handleY = DeckFormatting.snapPixel(waveTop + waveHeight * 0.5 - 10, scale: scale)
            let handleRect = CGRect(x: sx0 - 2, y: handleY, width: 5, height: 20)
            selectionLeftHandle.frame = handleRect
            selectionLeftHandle.path = CGPath(roundedRect: CGRect(origin: .zero, size: handleRect.size),
                                              cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            selectionLeftHandle.fillColor = (hoveredEdge == -1 ? NSColor(hex: 0xF3EBDC) : NSColor(hex: 0xEC4949)).cgColor
        }

        selectionRightEdge.isHidden = !showRight
        selectionRightHandle.isHidden = !showRight
        if showRight {
            selectionRightEdge.frame = CGRect(x: sx1 - onePx, y: waveTop, width: onePx, height: waveHeight)
            let handleY = DeckFormatting.snapPixel(waveTop + waveHeight * 0.5 - 10, scale: scale)
            let handleRect = CGRect(x: sx1 - 3, y: handleY, width: 5, height: 20)
            selectionRightHandle.frame = handleRect
            selectionRightHandle.path = CGPath(roundedRect: CGRect(origin: .zero, size: handleRect.size),
                                               cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            selectionRightHandle.fillColor = (hoveredEdge == 1 ? NSColor(hex: 0xF3EBDC) : NSColor(hex: 0xEC4949)).cgColor
        }
    }

    private func layoutCursorLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard session.deck.frameCount > 0 else {
            cursorLayer.isHidden = true
            return
        }
        let scale = backingScale
        let onePx = 1 / scale
        let x = DeckFormatting.snapPixel(frameToX(Double(cursorFrame)), scale: scale)
        guard x >= -2 && x <= bounds.width + 2 else {
            cursorLayer.isHidden = true
            return
        }
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)
        cursorLayer.isHidden = false
        cursorLayer.frame = CGRect(x: x, y: waveTop, width: onePx, height: max(bounds.height - waveTop, 1))

        let caret = CGMutablePath()
        caret.move(to: CGPoint(x: -4, y: -7))
        caret.addLine(to: CGPoint(x: 4 + onePx, y: -7))
        caret.addLine(to: CGPoint(x: onePx * 0.5, y: 0))
        caret.closeSubpath()
        cursorCaret.path = caret
    }

    private func layoutActiveSliceLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let slices = session.deck.slices
        guard let idx = soundingSliceIndex, slices.indices.contains(idx) else {
            activeSliceLayer.isHidden = true
            return
        }
        let range = slices[idx]
        let scale = backingScale
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)
        let x0 = max(frameToX(Double(range.lowerBound)), 0)
        let x1 = min(frameToX(Double(range.upperBound)), bounds.width)
        guard x1 > x0 else {
            activeSliceLayer.isHidden = true
            return
        }
        activeSliceLayer.isHidden = false
        activeSliceLayer.frame = CGRect(x: x0, y: waveTop, width: x1 - x0, height: max(bounds.height - waveTop, 1))
        activeSliceTopBar.frame = CGRect(x: 0, y: 0, width: x1 - x0, height: 2)
    }

    private func layoutActivePadSliceLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard let range = activePadHighlightRange else {
            activePadSliceLayer.isHidden = true
            return
        }
        let scale = backingScale
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)
        let x0 = max(frameToX(range.lowerBound), 0)
        let x1 = min(frameToX(range.upperBound), bounds.width)
        guard x1 > x0 else {
            activePadSliceLayer.isHidden = true
            return
        }
        activePadSliceLayer.backgroundColor = activePadHighlightColor.withAlphaComponent(0.14).cgColor
        activePadSliceTopBar.backgroundColor = activePadHighlightColor.withAlphaComponent(0.92).cgColor
        activePadSliceLayer.isHidden = false
        activePadSliceLayer.frame = CGRect(x: x0, y: waveTop, width: x1 - x0, height: max(bounds.height - waveTop, 1))
        activePadSliceTopBar.frame = CGRect(x: 0, y: 0, width: x1 - x0, height: 2.5)
    }

    private func layoutSelectedPadLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        selectedPadStartGripRect = .null
        selectedPadEndGripRect = .null

        guard let range = selectedPadRange, session.deck.frameCount > 0, bounds.width > 1 else {
            selectedPadContainer.isHidden = true
            return
        }

        let scale = backingScale
        let onePx = 1 / scale
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)
        let waveHeight = max(bounds.height - waveTop, 1)
        let x0 = frameToX(range.lowerBound)
        let x1 = frameToX(range.upperBound)

        if x1 < -20 || x0 > bounds.width + 20 {
            selectedPadContainer.isHidden = true
            return
        }

        selectedPadContainer.isHidden = false
        let color = selectedPadColor
        let clippedLeft = max(x0, 0)
        let clippedRight = min(x1, bounds.width)
        let fillW = max(clippedRight - clippedLeft, 0)

        selectedPadFillLayer.backgroundColor = color.withAlphaComponent(0.09).cgColor
        selectedPadTopBar.backgroundColor = color.withAlphaComponent(0.72).cgColor
        selectedPadBottomBar.backgroundColor = color.withAlphaComponent(0.88).cgColor
        selectedPadFillLayer.frame = CGRect(x: clippedLeft, y: waveTop, width: fillW, height: waveHeight)
        selectedPadTopBar.frame = CGRect(x: clippedLeft, y: waveTop, width: fillW, height: max(onePx * 1.5, 1.5))
        selectedPadBottomBar.frame = CGRect(x: clippedLeft, y: bounds.height - max(onePx * 2, 2), width: fillW, height: max(onePx * 2, 2))

        let gripW: CGFloat = 11
        let gripH: CGFloat = 18
        let gripY = bounds.height - gripH - 2
        let railW = max(onePx * 1.5, 1.5)

        let showStart = x0 >= -10 && x0 <= bounds.width + 10
        let showEnd = x1 >= -10 && x1 <= bounds.width + 10

        selectedPadStartEdge.isHidden = !showStart
        selectedPadStartGrip.isHidden = !showStart
        if showStart {
            let sx0 = DeckFormatting.snapPixel(min(max(x0, 0), bounds.width - railW), scale: scale)
            let isLit = hoveredPadEdge == -1
            selectedPadStartEdge.backgroundColor = (isLit ? NSColor(hex: 0xFFFFFF) : color).withAlphaComponent(isLit ? 1.0 : 0.92).cgColor
            selectedPadStartEdge.frame = CGRect(x: sx0, y: waveTop, width: railW, height: waveHeight)

            // Inward-facing bracket tab at bottom of start rail (always inside canvas even at frame 0).
            let gx = min(max(sx0, 0), max(bounds.width - gripW, 0))
            let rect = CGRect(x: gx, y: gripY, width: gripW, height: gripH)
            selectedPadStartGripRect = rect
            selectedPadStartGrip.frame = rect
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: gripW - 3, y: 0))
            path.addLine(to: CGPoint(x: gripW, y: gripH * 0.5))
            path.addLine(to: CGPoint(x: gripW - 3, y: gripH))
            path.addLine(to: CGPoint(x: 0, y: gripH))
            path.closeSubpath()
            selectedPadStartGrip.path = path
            selectedPadStartGrip.fillColor = (isLit ? NSColor(hex: 0xF3EBDC) : color).cgColor
        }

        selectedPadEndEdge.isHidden = !showEnd
        selectedPadEndGrip.isHidden = !showEnd
        if showEnd {
            let sx1 = DeckFormatting.snapPixel(min(max(x1 - railW, 0), bounds.width - railW), scale: scale)
            let isLit = hoveredPadEdge == 1
            selectedPadEndEdge.backgroundColor = (isLit ? NSColor(hex: 0xFFFFFF) : color).withAlphaComponent(isLit ? 1.0 : 0.92).cgColor
            selectedPadEndEdge.frame = CGRect(x: sx1, y: waveTop, width: railW, height: waveHeight)

            // Inward-facing bracket tab at bottom of end rail (always inside canvas even at frameCount).
            let rawGx = sx1 + railW - gripW
            let gx = min(max(rawGx, 0), max(bounds.width - gripW, 0))
            let rect = CGRect(x: gx, y: gripY, width: gripW, height: gripH)
            selectedPadEndGripRect = rect
            selectedPadEndGrip.frame = rect
            let path = CGMutablePath()
            path.move(to: CGPoint(x: gripW, y: 0))
            path.addLine(to: CGPoint(x: 3, y: 0))
            path.addLine(to: CGPoint(x: 0, y: gripH * 0.5))
            path.addLine(to: CGPoint(x: 3, y: gripH))
            path.addLine(to: CGPoint(x: gripW, y: gripH))
            path.closeSubpath()
            selectedPadEndGrip.path = path
            selectedPadEndGrip.fillColor = (isLit ? NSColor(hex: 0xF3EBDC) : color).cgColor
        }
    }

    // MARK: - CADisplayLink Tick (Playhead + Auto-follow + Edge Auto-scroll)

    private func onDisplayTick() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrameTimestamp, 0), 0.05)
        lastFrameTimestamp = now

        if isEdgeAutoScrolling {
            performEdgeAutoScroll(dt: dt)
        }

        updatePlayheadNow()

        if !needsAnimationLoop {
            displayDriver?.setRunning(false)
        }
    }

    private var playheadWasInView = true
    private var lastTickVisible: Range<Double>?

    private func updatePlayheadNow() {
        var status = session.engine.status()
        let deckFrame = status.deckFrame
        let scale = backingScale
        let onePx = 1 / scale
        let waveTop = DeckFormatting.snapPixel(Self.rulerHeight, scale: scale)

        // 1. Resolve live same-source pad playback first so pad triggers animate on the waveform.
        var primaryPadFrame: (frame: Double, entry: TrackedPadPlayback)?
        if session.deck.frameCount > 0, !trackedPadPlaybacks.isEmpty {
            var alive: [TrackedPadPlayback] = []
            alive.reserveCapacity(trackedPadPlaybacks.count)
            withUnsafeBytes(of: &status.padPlayhead) { raw in
                let playheads = raw.bindMemory(to: Float.self)
                for entry in trackedPadPlaybacks {
                    guard playheads.indices.contains(entry.pad) else { continue }
                    let pos = playheads[entry.pad]
                    guard pos >= 0 else { continue }
                    let latestRange = session.deckRange(forPad: entry.pad) ?? entry.range
                    var updated = entry
                    updated.range = latestRange
                    if session.project.pads.indices.contains(entry.pad) {
                        let s = session.project.pads[entry.pad]
                        updated.reverse = s.reverse
                        updated.color = SK.padNSColor(s.colorIndex)
                    }
                    alive.append(updated)
                    let frame = updated.range.lowerBound + (updated.range.upperBound - updated.range.lowerBound) * Double(pos)
                    primaryPadFrame = (frame, updated)
                }
            }
            trackedPadPlaybacks = alive
        }

        if let padInfo = primaryPadFrame {
            let colorChanged = activePadHighlightColor != padInfo.entry.color
            if activePadHighlightRange != padInfo.entry.range || colorChanged {
                activePadHighlightRange = padInfo.entry.range
                activePadHighlightColor = padInfo.entry.color
                layoutActivePadSliceLayer()
            }
            let px = DeckFormatting.snapPixel(frameToX(padInfo.frame), scale: scale)
            let visibleX = px >= -2 && px <= bounds.width + 2
            if visibleX {
                if padPlayheadLayer.isHidden || px != lastPadPlayheadX || colorChanged {
                    lastPadPlayheadX = px
                    let color = padInfo.entry.color
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    padPlayheadLayer.backgroundColor = color.cgColor
                    padPlayheadLayer.shadowColor = color.cgColor
                    padPlayheadGlow.backgroundColor = color.withAlphaComponent(0.35).cgColor
                    padPlayheadCaret.fillColor = color.cgColor
                    padPlayheadLayer.isHidden = false
                    padPlayheadLayer.frame = CGRect(x: px, y: waveTop, width: max(onePx, 1.5), height: max(bounds.height - waveTop, 1))
                    padPlayheadGlow.frame = CGRect(x: -onePx, y: 0, width: onePx * 3.5, height: padPlayheadLayer.bounds.height)
                    let caret = CGMutablePath()
                    caret.move(to: CGPoint(x: -5, y: -9))
                    caret.addLine(to: CGPoint(x: 5 + onePx, y: -9))
                    caret.addLine(to: CGPoint(x: onePx * 0.5, y: 0))
                    caret.closeSubpath()
                    padPlayheadCaret.path = caret
                    CATransaction.commit()
                }
            } else if !padPlayheadLayer.isHidden {
                lastPadPlayheadX = .nan
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                padPlayheadLayer.isHidden = true
                CATransaction.commit()
            }
        } else {
            if activePadHighlightRange != nil {
                activePadHighlightRange = nil
                layoutActivePadSliceLayer()
            }
            if !padPlayheadLayer.isHidden {
                lastPadPlayheadX = .nan
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                padPlayheadLayer.isHidden = true
                CATransaction.commit()
            }
        }

        // 2. Deck audition playhead & slice highlight.
        guard deckFrame >= 0, session.deck.frameCount > 0 else {
            if !playheadLayer.isHidden {
                lastDeckPlayheadX = .nan
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                playheadLayer.isHidden = true
                CATransaction.commit()
            }
            playheadWasInView = true
            lastTickVisible = nil

            let nextPadSlice: Int? = {
                guard let padInfo = primaryPadFrame else { return nil }
                let slices = session.deck.slices
                guard slices.count > 1 else { return nil }
                let frameInt = Int(padInfo.frame)
                return slices.firstIndex(where: { $0.contains(frameInt) })
            }()
            if nextPadSlice != soundingSliceIndex {
                soundingSliceIndex = nextPadSlice
                layoutActiveSliceLayer()
                refreshMarkersLayer()
            }
            return
        }

        // Turn the page only when the playhead ran out of view by itself. If the user scrolled
        // it out of view, leave them there until it comes back.
        if case .none = dragMode, !visible.contains(deckFrame), playheadWasInView,
           lastTickVisible == nil || lastTickVisible == visible {
            let span = visible.upperBound - visible.lowerBound
            let targetLower = deckFrame - span * 0.12
            viewport.setVisible(targetLower..<(targetLower + span), in: session.deck)
        }
        playheadWasInView = visible.contains(deckFrame)
        lastTickVisible = visible

        // Update sounding slice highlight only when the slice index actually changes.
        let frameInt = Int(deckFrame)
        let slices = session.deck.slices
        let nextSlice = slices.count > 1
            ? slices.firstIndex(where: { $0.contains(frameInt) })
            : nil
        if nextSlice != soundingSliceIndex {
            soundingSliceIndex = nextSlice
            layoutActiveSliceLayer()
            refreshMarkersLayer()
        }

        // Position the playhead layer directly on whole device pixels.
        let x = DeckFormatting.snapPixel(frameToX(deckFrame), scale: scale)
        let inRange = x >= -2 && x <= bounds.width + 2
        if inRange {
            let playheadH = max(bounds.height - waveTop, 1)
            if playheadLayer.isHidden || x != lastDeckPlayheadX || playheadLayer.bounds.height != playheadH {
                lastDeckPlayheadX = x
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                playheadLayer.isHidden = false
                playheadLayer.frame = CGRect(x: x, y: waveTop, width: onePx, height: playheadH)
                playheadGlow.frame = CGRect(x: -onePx, y: 0, width: onePx * 3, height: playheadH)
                if playheadCaret.path == nil {
                    let caret = CGMutablePath()
                    caret.move(to: CGPoint(x: -5, y: -9))
                    caret.addLine(to: CGPoint(x: 5 + onePx, y: -9))
                    caret.addLine(to: CGPoint(x: onePx * 0.5, y: 0))
                    caret.closeSubpath()
                    playheadCaret.path = caret
                }
                CATransaction.commit()
            }
        } else if !playheadLayer.isHidden {
            lastDeckPlayheadX = .nan
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playheadLayer.isHidden = true
            CATransaction.commit()
        }
    }

    private func performEdgeAutoScroll(dt: Double) {
        guard dt > 0 else { return }
        let overshoot: CGFloat
        if lastDragPoint.x < 0 {
            overshoot = lastDragPoint.x
        } else if lastDragPoint.x > bounds.width {
            overshoot = lastDragPoint.x - bounds.width
        } else {
            return
        }
        let span = visible.upperBound - visible.lowerBound
        let speedFraction = min(abs(overshoot) / 90.0, 2.0) * 1.4
        let deltaFrames = Double(overshoot < 0 ? -1 : 1) * span * Double(speedFraction) * dt
        let shifted = (visible.lowerBound + deltaFrames)..<(visible.upperBound + deltaFrames)
        viewport.setVisible(shifted, in: session.deck)
        applyActiveDrag(at: lastDragPoint, modifiers: lastDragModifiers)
    }

    // MARK: - Coordinate Helpers & Snapping

    private func frameToX(_ frame: Double) -> CGFloat {
        let span = max(visible.upperBound - visible.lowerBound, 1)
        return CGFloat((frame - visible.lowerBound) / span) * bounds.width
    }

    private func xToFrame(_ x: CGFloat) -> Double {
        let span = visible.upperBound - visible.lowerBound
        let fraction = Double(x) / Double(max(bounds.width, 1))
        return visible.lowerBound + fraction * span
    }

    private func snappedFrame(at x: CGFloat, modifiers: NSEvent.ModifierFlags) -> Int {
        let deck = session.deck
        let raw = min(max(Int(xToFrame(x).rounded()), 0), deck.frameCount)
        if modifiers.contains(.command) { return raw }
        let framesPerPt = (visible.upperBound - visible.lowerBound) / Double(max(bounds.width, 1))
        let tolerance = max(Int((8.0 * framesPerPt).rounded()), 1)
        return deck.snapped(raw, tolerance: tolerance)
    }

    // MARK: - Hit Testing & Hover Cursors

    private func hitTestFlag(at point: CGPoint) -> WaveformRenderer.FlagHitBox? {
        for box in flagHitBoxes.reversed() {
            if box.rect.insetBy(dx: -2, dy: -2).contains(point) { return box }
        }
        return nil
    }

    private func hitTestSelectedPadEdge(at point: CGPoint) -> Int {
        guard let range = selectedPadRange, point.y >= Self.rulerHeight else { return 0 }
        let startHit = !selectedPadStartGripRect.isNull && selectedPadStartGripRect.insetBy(dx: -5, dy: -5).contains(point)
        let endHit = !selectedPadEndGripRect.isNull && selectedPadEndGripRect.insetBy(dx: -5, dy: -5).contains(point)
        if startHit && endHit {
            let midX = (selectedPadStartGripRect.midX + selectedPadEndGripRect.midX) * 0.5
            return point.x <= midX ? -1 : 1
        }
        if startHit { return -1 }
        if endHit { return 1 }

        // Also allow grabbing anywhere along the selected pad's vertical start/end rails.
        let x0 = frameToX(range.lowerBound)
        let x1 = frameToX(range.upperBound)
        let d0 = abs(point.x - x0)
        let d1 = abs(point.x - x1)
        let tol: CGFloat = 7
        if d0 <= tol && d1 <= tol {
            return point.x <= (x0 + x1) * 0.5 ? -1 : 1
        }
        if d0 <= tol { return -1 }
        if d1 <= tol { return 1 }
        return 0
    }

    private func hitTestSelectionEdge(at point: CGPoint) -> Int {
        guard let selection, point.y >= Self.rulerHeight else { return 0 }
        let x0 = frameToX(Double(selection.lowerBound))
        let x1 = frameToX(Double(selection.upperBound))
        let distL = abs(point.x - x0)
        let distR = abs(point.x - x1)
        if distL <= 7 && distL <= distR { return -1 }
        if distR <= 7 { return 1 }
        return 0
    }

    private func hitTestFirstSliceLine(at point: CGPoint) -> Range<Int>? {
        guard selection == nil, point.y >= Self.rulerHeight else { return nil }
        let slices = session.deck.slices
        guard slices.count > 1, let first = slices.first else { return nil }
        let x = frameToX(Double(first.lowerBound))
        return abs(point.x - x) <= 7 ? first : nil
    }

    private func hitTestMarkerLine(at point: CGPoint) -> SliceMarker? {
        guard point.y >= Self.rulerHeight else { return nil }
        var best: (marker: SliceMarker, dist: CGFloat)?
        for marker in markers {
            let d = abs(point.x - frameToX(Double(marker.frame)))
            if d <= 5.5, best == nil || d < best!.dist {
                best = (marker, d)
            }
        }
        return best?.marker
    }

    private func updateHover(at point: CGPoint, modifiers: NSEvent.ModifierFlags) {
        let prevMarker = hoveredMarkerID
        let prevStart = hoveredStartFlag
        let prevEdge = hoveredEdge
        let prevPadEdge = hoveredPadEdge

        hoveredMarkerID = nil
        hoveredStartFlag = false
        hoveredEdge = 0
        hoveredPadEdge = 0

        let desiredCursor: NSCursor
        if !session.deck.isReady {
            desiredCursor = .arrow
        } else if let flag = hitTestFlag(at: point) {
            if let id = flag.markerID { hoveredMarkerID = id } else { hoveredStartFlag = true }
            desiredCursor = .pointingHand
        } else if case let padEdge = hitTestSelectedPadEdge(at: point), padEdge != 0 {
            hoveredPadEdge = padEdge
            desiredCursor = .resizeLeftRight
        } else if case let edge = hitTestSelectionEdge(at: point), edge != 0 {
            hoveredEdge = edge
            desiredCursor = .resizeLeftRight
        } else if hitTestFirstSliceLine(at: point) != nil {
            hoveredStartFlag = true
            desiredCursor = .resizeLeftRight
        } else if let marker = hitTestMarkerLine(at: point) {
            hoveredMarkerID = marker.id
            desiredCursor = .resizeLeftRight
        } else if point.y < Self.rulerHeight {
            desiredCursor = .pointingHand
        } else if modifiers.contains(.option) {
            desiredCursor = .crosshair
        } else {
            desiredCursor = .iBeam
        }

        desiredCursor.set()

        if prevMarker != hoveredMarkerID || prevStart != hoveredStartFlag {
            refreshMarkersLayer()
        }
        if prevEdge != hoveredEdge {
            layoutSelectionLayers()
        }
        if prevPadEdge != hoveredPadEdge {
            layoutSelectedPadLayer()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHover(at: point, modifiers: event.modifierFlags)
    }

    override func mouseExited(with event: NSEvent) {
        let changedMarker = hoveredMarkerID != nil || hoveredStartFlag
        let changedEdge = hoveredEdge != 0
        let changedPadEdge = hoveredPadEdge != 0
        hoveredMarkerID = nil
        hoveredStartFlag = false
        hoveredEdge = 0
        hoveredPadEdge = 0
        if changedMarker { refreshMarkersLayer() }
        if changedEdge { layoutSelectionLayers() }
        if changedPadEdge { layoutSelectedPadLayer() }
        NSCursor.arrow.set()
    }

    // MARK: - Mouse Down / Drag / Up

    override func mouseDown(with event: NSEvent) {
        guard session.deck.isReady else { return }
        session.playbackFocus = .deck
        let point = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        lastDragPoint = point
        lastDragModifiers = mods
        dragHitHandleLimit = false
        let deck = session.deck

        // 1. Slice flags at top of waveform
        if let flag = hitTestFlag(at: point) {
            let grabOffsetX = min(max(point.x - flag.lineX, 0), flag.rect.width)
            if let markerID = flag.markerID {
                if event.clickCount == 2 {
                    deck.removeMarker(markerID)
                    syncLocalDeckStateAndRefresh()
                    dragMode = .none
                    return
                }
                let anchorFrame = deck.markers.first(where: { $0.id == markerID })?.frame ?? flag.sliceRange?.lowerBound
                let linked = anchorFrame.map { session.linkedPadBoundaries(atDeckFrame: $0, kind: .sliceMarker) } ?? []
                let sliceIdx = flag.index >= 0 ? flag.index : nil
                dragMode = .movingMarker(id: markerID, sliceIndex: sliceIdx, sliceRange: flag.sliceRange,
                                         linked: linked, grabOffsetX: grabOffsetX, startPoint: point, didMove: false)
                return
            } else if let sliceRange = flag.sliceRange {
                let linked = session.linkedPadBoundaries(atDeckFrame: sliceRange.lowerBound, kind: .regionStart)
                dragMode = .movingStartFlag(sliceRange: sliceRange,
                                            upperLimit: sliceRange.upperBound,
                                            linked: linked,
                                            grabOffsetX: grabOffsetX,
                                            startPoint: point,
                                            didMove: false)
                return
            }
        }

        // 2. Option-click on waveform adds a slice marker
        if mods.contains(.option), point.y >= Self.rulerHeight {
            let target = snappedFrame(at: point.x, modifiers: mods)
            deck.addMarker(at: target)
            syncLocalDeckStateAndRefresh()
            dragMode = .none
            return
        }

        // 2b. Selected pad start / end direct trim handles & rails
        let padEdge = hitTestSelectedPadEdge(at: point)
        if padEdge != 0, let padRange = selectedPadRange {
            let edgeKind: SamplerSession.PadDeckEdgeDrag.Edge = padEdge == -1 ? .start : .end
            let anchorFrame = Int((padEdge == -1 ? padRange.lowerBound : padRange.upperBound).rounded())
            if let edgeDrag = session.beginPadDeckEdgeDrag(pad: selectedPad, edge: edgeKind, anchorDeckFrame: anchorFrame) {
                dragMode = .draggingPadEdge(drag: edgeDrag)
                NSCursor.resizeLeftRight.set()
                return
            }
        }

        // 3. Selection edge resize handles
        let edge = hitTestSelectionEdge(at: point)
        if edge == -1, let selection {
            let linked = session.linkedPadBoundaries(atDeckFrame: selection.lowerBound, kind: .regionStart)
            dragMode = .resizingLeft(fixedUpper: selection.upperBound, linked: linked)
            NSCursor.resizeLeftRight.set()
            return
        }
        if edge == 1, let selection {
            let linked = session.linkedPadBoundaries(atDeckFrame: selection.upperBound, kind: .regionEnd)
            dragMode = .resizingRight(fixedLower: selection.lowerBound, linked: linked)
            NSCursor.resizeLeftRight.set()
            return
        }

        // 3b. First slice vertical start line when no selection box is active
        if let firstSlice = hitTestFirstSliceLine(at: point) {
            let linked = session.linkedPadBoundaries(atDeckFrame: firstSlice.lowerBound, kind: .regionStart)
            dragMode = .movingStartFlag(sliceRange: firstSlice,
                                        upperLimit: firstSlice.upperBound,
                                        linked: linked,
                                        grabOffsetX: 0,
                                        startPoint: point,
                                        didMove: false)
            NSCursor.resizeLeftRight.set()
            return
        }

        // 4. Slice marker vertical line
        if let marker = hitTestMarkerLine(at: point) {
            if event.clickCount == 2 {
                deck.removeMarker(marker.id)
                syncLocalDeckStateAndRefresh()
                dragMode = .none
                return
            }
            let matchingBox = flagHitBoxes.first(where: { $0.markerID == marker.id })
            let linked = session.linkedPadBoundaries(atDeckFrame: marker.frame, kind: .sliceMarker)
            dragMode = .movingMarker(id: marker.id,
                                     sliceIndex: matchingBox.flatMap { $0.index >= 0 ? $0.index : nil },
                                     sliceRange: matchingBox?.sliceRange,
                                     linked: linked,
                                     grabOffsetX: 0, startPoint: point, didMove: false)
            NSCursor.resizeLeftRight.set()
            return
        }

        // 5. Ruler click sets cursor without clearing selection
        if point.y < Self.rulerHeight {
            deck.clearAuditionFocus()
            deck.cursor = snappedFrame(at: point.x, modifiers: mods)
            syncLocalDeckStateAndRefresh()
            dragMode = .scrubbingRuler
            return
        }

        // 6. Double-click on waveform selects the slice under the pointer
        if event.clickCount == 2 {
            let rawFrame = min(max(Int(xToFrame(point.x).rounded()), 0), max(deck.frameCount - 1, 0))
            let candidateRanges = deck.slices.contains(where: { $0.contains(rawFrame) })
                ? deck.slices
                : SliceMath.ranges(in: 0..<deck.frameCount, cutAt: deck.markers.map(\.frame))
            if let hitSlice = candidateRanges.first(where: { $0.contains(rawFrame) }) {
                deck.clearAuditionFocus()
                deck.select(hitSlice)
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
            }
            dragMode = .none
            return
        }

        // 7. Shift-click extends the current selection (or from cursor if nothing is selected)
        if mods.contains(.shift) {
            deck.clearAuditionFocus()
            let target = snappedFrame(at: point.x, modifiers: mods)
            if let existing = deck.selection {
                let anchor: Int
                if target < existing.lowerBound {
                    anchor = existing.upperBound
                } else if target > existing.upperBound {
                    anchor = existing.lowerBound
                } else {
                    anchor = abs(target - existing.lowerBound) < abs(target - existing.upperBound)
                        ? existing.upperBound : existing.lowerBound
                }
                let lo = min(anchor, target), hi = max(anchor, target)
                deck.select(lo..<hi)
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
                dragMode = .selecting(anchorFrame: anchor, startPoint: point, didMove: true)
            } else {
                let anchor = min(max(deck.cursor, 0), deck.frameCount)
                let lo = min(anchor, target), hi = max(anchor, target)
                deck.select(lo..<hi)
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
                dragMode = .selecting(anchorFrame: anchor, startPoint: point, didMove: true)
            }
            return
        }

        // 8. Plain click / drag on waveform: drag selects, plain click moves cursor without clearing selection
        let anchor = snappedFrame(at: point.x, modifiers: mods)
        dragMode = .selecting(anchorFrame: anchor, startPoint: point, didMove: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard session.deck.isReady else { return nil }
        session.playbackFocus = .deck
        let point = convert(event.locationInWindow, from: nil)
        let deck = session.deck
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)

        if point.y >= Self.rulerHeight {
            let target = snappedFrame(at: point.x, modifiers: event.modifierFlags)
            menu.addActionItem(title: String(localized: "在此处添加切片")) { [weak self] in
                deck.addMarker(at: target)
                self?.syncLocalDeckStateAndRefresh()
            }
        }
        if deck.canCrop {
            menu.addActionItem(title: String(localized: "裁剪为短采样")) {
                Task { _ = await self.session.cropDeckToSelection() }
            }
        }
        if deck.selection != nil {
            menu.addActionItem(title: String(localized: "清除选区")) { [weak self] in
                deck.select(nil)
                self?.syncLocalDeckStateAndRefresh()
            }
        }
        if !deck.markers.isEmpty {
            menu.addItem(.separator())
            menu.addActionItem(title: String(localized: "清除所有切片")) { [weak self] in
                deck.clearMarkers()
                self?.syncLocalDeckStateAndRefresh()
            }
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func syncLocalDeckStateAndRefresh() {
        let deck = session.deck
        selection = deck.selection
        markers = deck.markers
        cursorFrame = deck.cursor
        previewedSliceIndex = deck.previewedSliceIndex
        selectedPadRange = session.deckRange(forPad: selectedPad)
        refreshAllLayers()
    }

    override func mouseDragged(with event: NSEvent) {
        guard session.deck.isReady else { return }
        let point = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        lastDragPoint = point
        lastDragModifiers = mods
        applyActiveDrag(at: point, modifiers: mods)
        updateDisplayLinkActivity()
    }

    private func applyActiveDrag(at point: CGPoint, modifiers mods: NSEvent.ModifierFlags) {
        let deck = session.deck
        switch dragMode {
        case .none:
            break

        case .scrubbingRuler:
            deck.cursor = snappedFrame(at: point.x, modifiers: mods)
            syncLocalDeckStateAndRefresh()

        case .selecting(let anchor, let startPoint, let didMove):
            if !didMove, abs(point.x - startPoint.x) < 3 { return }
            if !didMove {
                deck.clearAuditionFocus()
                dragMode = .selecting(anchorFrame: anchor, startPoint: startPoint, didMove: true)
            }
            let current = snappedFrame(at: point.x, modifiers: mods)
            let lo = min(anchor, current), hi = max(anchor, current)
            deck.select(lo..<hi)
            syncLocalDeckStateAndRefresh()
            session.deckSelectionChanged()

        case .resizingLeft(let fixedUpper, let linked):
            let current = snappedFrame(at: point.x, modifiers: mods)
            if current < fixedUpper - deck.minimumSliceFrames {
                deck.select(current..<fixedUpper)
                if !linked.isEmpty,
                   session.applyDeckBoundaryMove(bindings: linked, toDeckFrame: deck.activeRegion.lowerBound,
                                                 coalesceKey: "region.start") {
                    dragHitHandleLimit = true
                }
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
            } else if current > fixedUpper + deck.minimumSliceFrames {
                dragMode = .resizingRight(fixedLower: fixedUpper, linked: [])
                deck.select(fixedUpper..<current)
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
            }

        case .resizingRight(let fixedLower, let linked):
            let current = snappedFrame(at: point.x, modifiers: mods)
            if current > fixedLower + deck.minimumSliceFrames {
                deck.select(fixedLower..<current)
                if !linked.isEmpty,
                   session.applyDeckBoundaryMove(bindings: linked, toDeckFrame: deck.activeRegion.upperBound,
                                                 coalesceKey: "region.end") {
                    dragHitHandleLimit = true
                }
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
            } else if current < fixedLower - deck.minimumSliceFrames {
                dragMode = .resizingLeft(fixedUpper: fixedLower, linked: [])
                deck.select(current..<fixedLower)
                syncLocalDeckStateAndRefresh()
                session.deckSelectionChanged()
            }

        case .movingMarker(let id, let sliceIndex, let sliceRange, let linked,
                           let grabOffsetX, let startPoint, let didMove):
            if !didMove, abs(point.x - startPoint.x) < 3 { return }
            if !didMove {
                dragMode = .movingMarker(id: id, sliceIndex: sliceIndex, sliceRange: sliceRange,
                                         linked: linked, grabOffsetX: grabOffsetX,
                                         startPoint: startPoint, didMove: true)
                NSCursor.resizeLeftRight.set()
            }
            let target = snappedFrame(at: point.x - grabOffsetX, modifiers: mods)
            deck.moveMarker(id, to: target)
            if !linked.isEmpty, let moved = deck.markers.first(where: { $0.id == id })?.frame,
               session.applyDeckBoundaryMove(bindings: linked, toDeckFrame: moved, coalesceKey: id.uuidString) {
                dragHitHandleLimit = true
            }
            syncLocalDeckStateAndRefresh()

        case .movingStartFlag(let sliceRange, let upperLimit, let linked,
                              let grabOffsetX, let startPoint, let didMove):
            if !didMove, abs(point.x - startPoint.x) < 3 { return }
            if !didMove {
                dragMode = .movingStartFlag(sliceRange: sliceRange, upperLimit: upperLimit,
                                            linked: linked, grabOffsetX: grabOffsetX,
                                            startPoint: startPoint, didMove: true)
                NSCursor.resizeLeftRight.set()
            }
            let target = snappedFrame(at: point.x - grabOffsetX, modifiers: mods)
            deck.moveFirstSliceStart(to: target, upperLimit: upperLimit, clearSelectionAtZero: false)
            if !linked.isEmpty,
               session.applyDeckBoundaryMove(bindings: linked, toDeckFrame: deck.activeRegion.lowerBound,
                                             coalesceKey: "slice.start") {
                dragHitHandleLimit = true
            }
            syncLocalDeckStateAndRefresh()
            session.deckSelectionChanged()

        case .draggingPadEdge(let edgeDrag):
            let target = snappedFrame(at: point.x, modifiers: mods)
            if session.updatePadDeckEdgeDrag(edgeDrag, toDeckFrame: target) {
                dragHitHandleLimit = true
            }
            syncLocalDeckStateAndRefresh()
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let mods = event.modifierFlags
        let deck = session.deck

        switch dragMode {
        case .selecting(let anchor, _, let didMove) where !didMove:
            // Keep any active selection (and Slice 1's adjusted start!) intact on plain click,
            // while clearing remembered slice replay so Space falls back to selection / cursor.
            deck.clearAuditionFocus()
            deck.cursor = anchor
            syncLocalDeckStateAndRefresh()
        case .movingMarker(_, let sliceIndex, let sliceRange, _, _, _, let didMove) where !didMove:
            if let sliceIndex, session.previewSlice(at: sliceIndex) {
                syncLocalDeckStateAndRefresh()
            } else if let sliceRange {
                deck.previewedSliceIndex = nil
                deck.lastAuditionedRange = sliceRange
                session.playDeck(sliceRange, loop: false)
                syncLocalDeckStateAndRefresh()
            }
        case .movingStartFlag(_, _, _, _, _, let didMove) where !didMove:
            if session.previewSlice(at: 0) {
                syncLocalDeckStateAndRefresh()
            }
        default:
            break
        }

        if dragHitHandleLimit {
            session.post(.info, String(localized: "已触及已保存采样的 3 秒缓冲边界，如需更大范围请重新发送到打击垫"))
        }
        dragHitHandleLimit = false
        dragMode = .none
        deck.endGesture()
        session.endGesture()
        updateDisplayLinkActivity()
        updateHover(at: point, modifiers: mods)
    }

    // MARK: - Scroll Wheel & Trackpad Zoom / Pan

    override func scrollWheel(with event: NSEvent) {
        guard session.deck.isReady, bounds.width > 1 else {
            super.scrollWheel(with: event)
            return
        }
        session.playbackFocus = .deck
        let deck = session.deck
        let point = convert(event.locationInWindow, from: nil)
        let anchorFraction = Double(min(max(point.x / bounds.width, 0), 1))
        let span = visible.upperBound - visible.lowerBound

        // Shift + wheel always pans horizontally.
        if event.modifierFlags.contains(.shift) {
            let primary = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX : event.scrollingDeltaY
            guard primary != 0 else { return }
            let deltaFrames: Double
            if event.hasPreciseScrollingDeltas {
                deltaFrames = -Double(primary) / Double(bounds.width) * span
            } else {
                deltaFrames = -Double(primary) * 0.11 * span
            }
            viewport.setVisible((visible.lowerBound + deltaFrames)..<(visible.upperBound + deltaFrames), in: deck)
            return
        }

        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        if event.hasPreciseScrollingDeltas {
            if abs(dx) > abs(dy) * 1.15, dx != 0 {
                let deltaFrames = -Double(dx) / Double(bounds.width) * span
                viewport.setVisible((visible.lowerBound + deltaFrames)..<(visible.upperBound + deltaFrames), in: deck)
            } else if dy != 0 {
                // Skip momentum tail for zoom so zooming stops cleanly where fingers lift.
                guard event.momentumPhase.isEmpty else { return }
                let factor = exp(-Double(dy) * 0.0085)
                let next = DeckViewportCoordinator.zoomed(from: visible, factor: factor,
                                                          anchorFraction: anchorFraction,
                                                          totalFrames: deck.frameCount)
                viewport.setVisible(next, in: deck)
            }
        } else {
            if abs(dx) > abs(dy), dx != 0 {
                let deltaFrames = -Double(dx) * 0.11 * span
                viewport.setVisible((visible.lowerBound + deltaFrames)..<(visible.upperBound + deltaFrames), in: deck)
            } else if dy != 0 {
                let factor = exp(-Double(dy) * 0.14)
                let next = DeckViewportCoordinator.zoomed(from: visible, factor: factor,
                                                          anchorFraction: anchorFraction,
                                                          totalFrames: deck.frameCount)
                viewport.setVisible(next, in: deck)
            }
        }
    }

    override func magnify(with event: NSEvent) {
        guard session.deck.isReady, bounds.width > 1 else { return }
        let point = convert(event.locationInWindow, from: nil)
        let anchorFraction = Double(min(max(point.x / bounds.width, 0), 1))
        let factor = 1.0 / max(1.0 + Double(event.magnification), 0.25)
        let next = DeckViewportCoordinator.zoomed(from: visible, factor: factor,
                                                  anchorFraction: anchorFraction,
                                                  totalFrames: session.deck.frameCount)
        viewport.setVisible(next, in: session.deck)
    }

    // MARK: - Audio File Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard DeckFormatting.firstImportableAudioURL(from: sender) != nil else { return [] }
        setDropHighlight(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        DeckFormatting.firstImportableAudioURL(from: sender) != nil ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { setDropHighlight(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { setDropHighlight(false) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        setDropHighlight(false)
        guard let url = DeckFormatting.firstImportableAudioURL(from: sender) else { return false }
        onDropFile?(url)
        return true
    }

    private func setDropHighlight(_ active: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dropBorderLayer.isHidden = !active
        CATransaction.commit()
    }
}
