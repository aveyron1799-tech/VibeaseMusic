import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Full-song overview strip with a draggable, resizable visible-window bracket and click-to-jump.
struct DeckOverviewView: NSViewRepresentable {
    let session: SamplerSession
    let viewport: DeckViewportCoordinator
    let waveformRevision: Int
    let selection: Range<Int>?
    let markers: [SliceMarker]
    let isDeckPlaying: Bool
    let onDropFile: (URL) -> Void

    func makeNSView(context: Context) -> DeckOverviewNSView {
        let view = DeckOverviewNSView(session: session, viewport: viewport)
        view.onDropFile = onDropFile
        return view
    }

    func updateNSView(_ view: DeckOverviewNSView, context: Context) {
        view.onDropFile = onDropFile
        view.apply(waveformRevision: waveformRevision,
                   selection: selection,
                   markers: markers,
                   isDeckPlaying: isDeckPlaying)
    }
}

@MainActor
final class DeckOverviewNSView: NSView {
    private let session: SamplerSession
    private let viewport: DeckViewportCoordinator
    private var viewportToken: UUID?
    var onDropFile: ((URL) -> Void)?

    private let waveformLayer = CALayer()
    private let selectionLayer = CALayer()
    private let markersLayer = CAShapeLayer()
    private let leftDimLayer = CALayer()
    private let rightDimLayer = CALayer()
    private let bracketLayer = CALayer()
    private let leftHandleBar = CALayer()
    private let rightHandleBar = CALayer()
    private let playheadLayer = CALayer()

    private struct WaveKey: Equatable {
        var size: CGSize
        var scale: CGFloat
        var revision: Int
    }

    private var lastWaveKey: WaveKey?
    private var visible: Range<Double> = 0..<1
    private var waveformRevision = -1
    private var selection: Range<Int>?
    private var markers: [SliceMarker] = []
    private var isDeckPlaying = false

    private enum DragMode {
        case none
        case panning(offsetFrames: Double)
        case resizingLeft(fixedUpper: Double)
        case resizingRight(fixedLower: Double)
    }

    private var dragMode: DragMode = .none
    private var trackingArea: NSTrackingArea?
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: WeakDisplayLinkProxy?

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
        setAccessibilityLabel(String(localized: "全曲概览导航条"))

        viewportToken = viewport.subscribe { [weak self] range in
            self?.visible = range
            self?.layoutBracket()
        }
        visible = DeckViewportCoordinator.clamped(session.deck.visible, totalFrames: session.deck.frameCount)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func configureLayers() {
        guard let root = layer else { return }

        waveformLayer.contentsGravity = .resize
        selectionLayer.backgroundColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.18).cgColor
        selectionLayer.borderColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.6).cgColor
        selectionLayer.borderWidth = 1
        selectionLayer.isHidden = true

        markersLayer.strokeColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.45).cgColor
        markersLayer.lineWidth = 1

        let dimColor = NSColor.black.withAlphaComponent(0.54).cgColor
        leftDimLayer.backgroundColor = dimColor
        rightDimLayer.backgroundColor = dimColor

        bracketLayer.borderColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.75).cgColor
        bracketLayer.borderWidth = 1
        bracketLayer.backgroundColor = NSColor.white.withAlphaComponent(0.03).cgColor

        let handleColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.9).cgColor
        leftHandleBar.backgroundColor = handleColor
        rightHandleBar.backgroundColor = handleColor
        bracketLayer.addSublayer(leftHandleBar)
        bracketLayer.addSublayer(rightHandleBar)

        playheadLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.isHidden = true

        for sub in [waveformLayer, selectionLayer, markersLayer, leftDimLayer, rightDimLayer,
                    bracketLayer, playheadLayer] {
            root.addSublayer(sub)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ensureDisplayLink()
            updateDisplayLinkActivity()
            refreshOverview()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            displayLink?.invalidate()
            displayLink = nil
            displayLinkProxy = nil
            if let token = viewportToken {
                viewport.unsubscribe(token)
                viewportToken = nil
            }
        } else if viewportToken == nil {
            viewportToken = viewport.subscribe { [weak self] range in
                self?.visible = range
                self?.layoutBracket()
            }
        }
    }

    private func ensureDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let proxy = WeakDisplayLinkProxy { [weak self] in
            MainActor.assumeIsolated { self?.updatePlayhead() }
        }
        displayLinkProxy = proxy
        let link = self.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    private func updateDisplayLinkActivity() {
        ensureDisplayLink()
        let active = isDeckPlaying || session.engine.status().deckFrame >= 0
        if let link = displayLink, link.isPaused == active {
            link.isPaused = !active
        }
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
        waveformLayer.frame = bounds
        markersLayer.frame = bounds
        CATransaction.commit()
        refreshOverview()
    }

    func apply(waveformRevision: Int, selection: Range<Int>?, markers: [SliceMarker], isDeckPlaying: Bool) {
        let revChanged = self.waveformRevision != waveformRevision
        self.waveformRevision = waveformRevision
        self.selection = selection
        self.markers = markers
        self.isDeckPlaying = isDeckPlaying
        if revChanged {
            visible = DeckViewportCoordinator.clamped(session.deck.visible, totalFrames: session.deck.frameCount)
        }
        refreshOverview()
        updatePlayhead()
        updateDisplayLinkActivity()
    }

    private var backingScale: CGFloat { max(window?.backingScaleFactor ?? 1, 1) }

    private func refreshOverview() {
        guard bounds.width > 1, bounds.height > 1 else { return }
        let scale = backingScale
        let wKey = WaveKey(size: bounds.size, scale: scale, revision: waveformRevision)
        if wKey != lastWaveKey {
            lastWaveKey = wKey
            let img = session.deck.waveform.flatMap {
                WaveformRenderer.renderOverview(waveform: $0, size: bounds.size, scale: scale)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            waveformLayer.contentsScale = scale
            waveformLayer.contents = img
            CATransaction.commit()
        }
        layoutSelectionAndMarkers()
        layoutBracket()
    }

    private func layoutSelectionAndMarkers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        let total = Double(session.deck.frameCount)
        guard total > 0 else {
            selectionLayer.isHidden = true
            markersLayer.path = nil
            return
        }

        if let selection {
            let x0 = CGFloat(Double(selection.lowerBound) / total) * bounds.width
            let x1 = CGFloat(Double(selection.upperBound) / total) * bounds.width
            selectionLayer.isHidden = false
            selectionLayer.frame = CGRect(x: x0, y: 0, width: max(x1 - x0, 1), height: bounds.height)
        } else {
            selectionLayer.isHidden = true
        }

        let scale = backingScale
        let path = CGMutablePath()
        for marker in markers {
            let x = DeckFormatting.snapPixel(CGFloat(Double(marker.frame) / total) * bounds.width, scale: scale)
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: 5))
        }
        markersLayer.path = path
        markersLayer.lineWidth = 1 / scale
    }

    private func bracketRect() -> CGRect {
        let total = Double(max(session.deck.frameCount, 1))
        let x0 = CGFloat(visible.lowerBound / total) * bounds.width
        let x1 = CGFloat(visible.upperBound / total) * bounds.width
        let minW: CGFloat = 14
        let rawW = x1 - x0
        if rawW < minW {
            let center = (x0 + x1) * 0.5
            let clampedX = min(max(center - minW * 0.5, 0), max(bounds.width - minW, 0))
            return CGRect(x: clampedX, y: 0, width: min(minW, bounds.width), height: bounds.height)
        }
        return CGRect(x: max(x0, 0), y: 0, width: min(rawW, bounds.width - max(x0, 0)), height: bounds.height)
    }

    private func layoutBracket() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard session.deck.frameCount > 0 else {
            leftDimLayer.isHidden = true
            rightDimLayer.isHidden = true
            bracketLayer.isHidden = true
            return
        }
        let scale = backingScale
        let snap: (CGFloat) -> CGFloat = { DeckFormatting.snapPixel($0, scale: scale) }
        let rect = bracketRect()
        let bx0 = snap(rect.minX)
        let bx1 = snap(rect.maxX)
        let bw = max(bx1 - bx0, 1)

        leftDimLayer.isHidden = false
        rightDimLayer.isHidden = false
        bracketLayer.isHidden = false

        leftDimLayer.frame = CGRect(x: 0, y: 0, width: bx0, height: bounds.height)
        rightDimLayer.frame = CGRect(x: bx1, y: 0, width: max(bounds.width - bx1, 0), height: bounds.height)
        bracketLayer.frame = CGRect(x: bx0, y: 0, width: bw, height: bounds.height)
        bracketLayer.borderWidth = 1 / scale

        let barH = max(bounds.height - 8, 6)
        let barY = snap((bounds.height - barH) * 0.5)
        let barW = max(2 / scale, 2)
        leftHandleBar.frame = CGRect(x: 1, y: barY, width: barW, height: barH)
        rightHandleBar.frame = CGRect(x: max(bw - barW - 1, 0), y: barY, width: barW, height: barH)

        let pct = Int(((visible.upperBound - visible.lowerBound) / Double(max(session.deck.frameCount, 1)) * 100).rounded())
        setAccessibilityValue(String(localized: "显示全曲的 \(pct)%"))
    }

    private func updatePlayhead() {
        let deckFrame = session.engine.status().deckFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        guard deckFrame >= 0, session.deck.frameCount > 0 else {
            playheadLayer.isHidden = true
            if !isDeckPlaying { displayLink?.isPaused = true }
            return
        }
        let scale = backingScale
        let x = DeckFormatting.snapPixel(CGFloat(deckFrame / Double(session.deck.frameCount)) * bounds.width, scale: scale)
        playheadLayer.isHidden = false
        playheadLayer.frame = CGRect(x: x, y: 0, width: max(1 / scale, 1), height: bounds.height)
    }

    // MARK: - Mouse & Scroll Interactions

    private func xToFrame(_ x: CGFloat) -> Double {
        let total = Double(max(session.deck.frameCount, 1))
        return Double(min(max(x / max(bounds.width, 1), 0), 1)) * total
    }

    private func hitZone(at point: CGPoint) -> Int {
        let rect = bracketRect()
        let edgeSlop: CGFloat = 6
        if abs(point.x - rect.minX) <= edgeSlop { return -1 }
        if abs(point.x - rect.maxX) <= edgeSlop { return 1 }
        if rect.contains(point) { return 0 }
        return 2 // outside
    }

    override func mouseMoved(with event: NSEvent) {
        guard session.deck.isReady else { NSCursor.arrow.set(); return }
        let pt = convert(event.locationInWindow, from: nil)
        switch hitZone(at: pt) {
        case -1, 1: NSCursor.resizeLeftRight.set()
        case 0: NSCursor.openHand.set()
        default: NSCursor.pointingHand.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard session.deck.isReady else { return }
        if event.clickCount == 2 {
            viewport.zoomToWholeSong(in: session.deck)
            dragMode = .none
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let frame = xToFrame(pt.x)
        let span = visible.upperBound - visible.lowerBound
        let total = Double(session.deck.frameCount)

        switch hitZone(at: pt) {
        case -1:
            dragMode = .resizingLeft(fixedUpper: visible.upperBound)
            NSCursor.resizeLeftRight.set()
        case 1:
            dragMode = .resizingRight(fixedLower: visible.lowerBound)
            NSCursor.resizeLeftRight.set()
        case 0:
            if span >= total - 1 {
                // Already zoomed out completely: click jumps cursor.
                session.deck.cursor = min(max(Int(frame.rounded()), 0), session.deck.frameCount)
                dragMode = .none
            } else {
                dragMode = .panning(offsetFrames: frame - visible.lowerBound)
                NSCursor.closedHand.set()
            }
        default:
            // Click outside bracket: jump visible window centred here and allow scrubbing.
            let targetLower = frame - span * 0.5
            viewport.setVisible(targetLower..<(targetLower + span), in: session.deck)
            dragMode = .panning(offsetFrames: span * 0.5)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard session.deck.isReady else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let frame = xToFrame(pt.x)
        let deck = session.deck
        let minSpan = min(DeckViewportCoordinator.minimumVisibleFrames, Double(max(deck.frameCount, 1)))

        switch dragMode {
        case .none:
            break
        case .panning(let offset):
            let span = visible.upperBound - visible.lowerBound
            let newLower = frame - offset
            viewport.setVisible(newLower..<(newLower + span), in: deck)
        case .resizingLeft(let fixedUpper):
            let clampedLower = min(max(frame, 0), fixedUpper - minSpan)
            viewport.setVisible(clampedLower..<fixedUpper, in: deck)
        case .resizingRight(let fixedLower):
            let clampedUpper = max(min(frame, Double(deck.frameCount)), fixedLower + minSpan)
            viewport.setVisible(fixedLower..<clampedUpper, in: deck)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard session.deck.isReady, bounds.width > 1 else {
            super.scrollWheel(with: event)
            return
        }
        let deck = session.deck
        let span = visible.upperBound - visible.lowerBound
        if event.modifierFlags.contains(.shift) || abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX : event.scrollingDeltaY
            guard delta != 0 else { return }
            let scaleFactor = event.hasPreciseScrollingDeltas ? Double(-delta) / Double(bounds.width) : Double(-delta) * 0.1
            let shift = scaleFactor * span
            viewport.setVisible((visible.lowerBound + shift)..<(visible.upperBound + shift), in: deck)
        } else if event.scrollingDeltaY != 0 {
            if event.hasPreciseScrollingDeltas, !event.momentumPhase.isEmpty { return }
            let pt = convert(event.locationInWindow, from: nil)
            let frame = xToFrame(pt.x)
            let anchor = visible.contains(frame)
                ? (frame - visible.lowerBound) / max(span, 1)
                : 0.5
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.0085 : 0.14
            let factor = exp(-Double(event.scrollingDeltaY) * sensitivity)
            let next = DeckViewportCoordinator.zoomed(from: visible, factor: factor,
                                                      anchorFraction: anchor,
                                                      totalFrames: deck.frameCount)
            viewport.setVisible(next, in: deck)
        }
    }

    // MARK: - Audio File Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        DeckFormatting.firstImportableAudioURL(from: sender) != nil ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        DeckFormatting.firstImportableAudioURL(from: sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let url = DeckFormatting.firstImportableAudioURL(from: sender) else { return false }
        onDropFile?(url)
        return true
    }
}
