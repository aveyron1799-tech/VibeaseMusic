import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Snapshot of the sequencer data consumed by the AppKit step grid so static layers only
/// redraw when document or UI selection changes, never on playback ticks.
struct StepGridModel: Equatable {
    struct RowInfo: Equatable {
        var pad: Int
        var name: String
        var colorIndex: Int
        var isEmpty: Bool
        var isMuted: Bool
        var isSolo: Bool
        var isSilenced: Bool
        var isSelected: Bool
        var hasNotes: Bool
    }

    var pattern: SamplerCore.Pattern
    var grid: StepGrid
    var bank: Int
    var selectedPad: Int
    var startTick: Int
    var zoomScale: CGFloat
    var isPlaying: Bool
    var isSongMode: Bool
    var showVelocityLane: Bool
    var rows: [RowInfo]

    var totalSteps: Int {
        max(pattern.lengthTicks / grid.ticks, 1)
    }
}

/// Unified AppKit step-sequencer canvas:
/// - Fixed left pad column (name, color, M/S, click to select + audition)
/// - Horizontally & vertically scrollable hardware step grid with static draw + GPU playhead layer
/// - Bar overview navigator for multi-bar / scrollable patterns
/// - Optional velocity lane synced horizontally with the step grid for the selected pad
struct StepGridCanvas: NSViewRepresentable {
    let session: SamplerSession
    let model: StepGridModel
    var onZoomChange: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> StepSequencerHostView {
        let view = StepSequencerHostView(session: session)
        view.onZoomChange = onZoomChange
        view.apply(model)
        return view
    }

    func updateNSView(_ nsView: StepSequencerHostView, context: Context) {
        nsView.onZoomChange = onZoomChange
        nsView.apply(model)
    }
}

// MARK: - Geometry Layout Helper

struct StepGridLayoutMetrics {
    let totalSteps: Int
    let stepsPerBar: Int
    let groupSize: Int
    let stepWidth: CGFloat
    let innerGap: CGFloat = 2
    let groupGap: CGFloat = 6
    let barExtraGap: CGFloat = 4
    let leftInset: CGFloat = 8
    let rightInset: CGFloat = 8
    let rowHeight: CGFloat = 24

    init(totalSteps: Int, grid: StepGrid, visibleWidth: CGFloat, zoomScale: CGFloat = 1.0) {
        self.totalSteps = max(totalSteps, 1)
        self.stepsPerBar = max(grid.stepsPerBar, 1)
        switch grid {
        case .eighth: self.groupSize = 4
        case .sixteenth: self.groupSize = 4
        case .sixteenthTriplet: self.groupSize = 3
        case .thirtySecond: self.groupSize = 4
        }

        // Fit 1 bar (up to 16 steps) comfortably at 1.0x, then apply user zoom scale (0.5x...2.5x).
        let referenceSteps = min(self.totalSteps, max(min(self.stepsPerBar, 16), 8))
        let groupsInRef = max((referenceSteps - 1) / groupSize, 0)
        let innerInRef = max(referenceSteps - 1 - groupsInRef, 0)
        let overhead = leftInset + rightInset + CGFloat(groupsInRef) * groupGap + CGFloat(innerInRef) * innerGap
        let fitted = floor((max(visibleWidth, 240) - overhead) / CGFloat(referenceSteps))
        let baseWidth = min(max(fitted, 18), 38)
        let clampedZoom = min(max(zoomScale, 0.5), 2.5)
        self.stepWidth = min(max(floor(baseWidth * clampedZoom), 9), 72)
    }

    func xForStep(_ step: Int) -> CGFloat {
        let clamped = max(step, 0)
        let completedGroups = clamped / groupSize
        let completedBars = clamped / stepsPerBar
        let innerGaps = clamped - completedGroups
        return leftInset
            + CGFloat(clamped) * stepWidth
            + CGFloat(innerGaps) * innerGap
            + CGFloat(completedGroups) * groupGap
            + CGFloat(completedBars) * barExtraGap
    }

    func rectForCell(row: Int, step: Int) -> CGRect {
        let x = xForStep(step)
        let y = CGFloat(row) * rowHeight + 3
        return CGRect(x: x, y: y, width: stepWidth, height: rowHeight - 6)
    }

    var contentWidth: CGFloat {
        guard totalSteps > 0 else { return 200 }
        return xForStep(totalSteps - 1) + stepWidth + rightInset
    }

    var contentHeight: CGFloat {
        CGFloat(SamplerConstants.padsPerBank) * rowHeight + 12
    }

    func stepAt(x: CGFloat) -> Int? {
        guard totalSteps > 0 else { return nil }
        for step in 0..<totalSteps {
            let sx = xForStep(step)
            if x >= sx - innerGap * 0.5 && x <= sx + stepWidth + innerGap * 0.5 {
                return step
            }
        }
        // Fallback to nearest step within grid bounds so drags across beat gaps stay continuous.
        if x < leftInset { return 0 }
        if x > contentWidth - rightInset { return totalSteps - 1 }
        var best = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for step in 0..<totalSteps {
            let center = xForStep(step) + stepWidth * 0.5
            let dist = abs(x - center)
            if dist < bestDist {
                bestDist = dist
                best = step
            }
        }
        return best
    }

    func rowAt(y: CGFloat) -> Int? {
        let row = Int(floor(y / rowHeight))
        guard (0..<SamplerConstants.padsPerBank).contains(row) else { return nil }
        return row
    }

    func xForTick(_ tick: Double, grid: StepGrid) -> CGFloat {
        let exactStep = tick / Double(grid.ticks)
        let stepIndex = min(max(Int(floor(exactStep)), 0), totalSteps - 1)
        let frac = exactStep - Double(stepIndex)
        let startX = xForStep(stepIndex)
        let nextX: CGFloat
        if stepIndex + 1 < totalSteps {
            nextX = xForStep(stepIndex + 1)
        } else {
            nextX = startX + stepWidth + innerGap
        }
        return startX + CGFloat(frac) * (nextX - startX)
    }
}

// MARK: - Host View (Coordinating Fixed Pad Column, Ruler, Overview, Grid, Velocity Lane)

@MainActor
final class StepSequencerHostView: NSView {
    private let session: SamplerSession
    private var model: StepGridModel?
    var onZoomChange: ((CGFloat) -> Void)?

    private let cornerHeader = StepCornerHeaderView()
    private let overviewView = StepBarOverviewView()
    private let rulerView = StepBeatRulerView()
    private let padScrollView = NSScrollView()
    private let padColumnView = StepPadColumnView()
    private let gridScrollView = NSScrollView()
    private let gridDocView: StepGridDocumentView
    private let velocityHeader = StepVelocityHeaderView()
    private let velocityScrollView = NSScrollView()
    private let velocityDocView: StepVelocityDocumentView

    private var driver: DisplayLinkDriver?
    private var hitToken: UUID?
    private var isSyncingScroll = false
    private var lastLayoutWidth: CGFloat = 0
    private var isObservingBounds = false
    private var popover: NSPopover?

    init(session: SamplerSession) {
        self.session = session
        self.gridDocView = StepGridDocumentView(session: session)
        self.velocityDocView = StepVelocityDocumentView(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        setupSubviews()
        driver = DisplayLinkDriver { [weak self] in
            self?.tickDisplay()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private func setupSubviews() {
        padScrollView.drawsBackground = false
        padScrollView.hasVerticalScroller = false
        padScrollView.hasHorizontalScroller = false
        padScrollView.borderType = .noBorder
        padScrollView.documentView = padColumnView
        padScrollView.contentView.postsBoundsChangedNotifications = true

        gridScrollView.drawsBackground = false
        gridScrollView.hasVerticalScroller = true
        gridScrollView.hasHorizontalScroller = true
        gridScrollView.autohidesScrollers = true
        gridScrollView.scrollerStyle = .overlay
        gridScrollView.borderType = .noBorder
        gridScrollView.documentView = gridDocView
        gridScrollView.contentView.postsBoundsChangedNotifications = true

        velocityScrollView.drawsBackground = false
        velocityScrollView.hasVerticalScroller = false
        velocityScrollView.hasHorizontalScroller = false
        velocityScrollView.borderType = .noBorder
        velocityScrollView.documentView = velocityDocView
        velocityScrollView.contentView.postsBoundsChangedNotifications = true

        padColumnView.onSelectAndHit = { [weak self] pad in
            guard let self else { return }
            self.session.selectPad(pad)
            self.session.hitPad(pad)
        }
        padColumnView.onOpenPianoRoll = { [weak self] pad in
            guard let self else { return }
            self.session.selectPad(pad)
            self.session.playbackFocus = .sequencer
            self.session.sequencerMode = .pianoRoll
        }
        padColumnView.onReleasePad = { [weak self] pad in
            self?.session.releasePad(pad)
        }
        padColumnView.onToggleMute = { [weak self] pad in
            self?.session.editPad(pad) { $0.mute.toggle() }
        }
        padColumnView.onToggleSolo = { [weak self] pad in
            self?.session.editPad(pad) { $0.solo.toggle() }
        }
        padColumnView.onScrollForward = { [weak self] event in
            self?.gridScrollView.scrollWheel(with: event)
        }

        overviewView.onJumpToFraction = { [weak self] frac in
            self?.scrollHorizontally(toCenterFraction: frac)
        }

        rulerView.onLocateTick = { [weak self] tick in
            self?.session.setSequencerStart(tick: tick)
        }

        gridDocView.onInspectStep = { [weak self] eventID, stepIndex, pad, cellRect in
            self?.presentStepInspector(eventID: eventID, stepIndex: stepIndex, pad: pad, in: cellRect)
        }
        gridDocView.onZoomDelta = { [weak self] factor, anchorContentX in
            self?.applyZoom(factor: factor, anchorContentX: anchorContentX)
        }

        for sub in [cornerHeader, overviewView, rulerView, padScrollView, gridScrollView, velocityHeader, velocityScrollView] as [NSView] {
            addSubview(sub)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            if !isObservingBounds {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(gridBoundsChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: gridScrollView.contentView
                )
                NotificationCenter.default.addObserver(
                    self, selector: #selector(velocityBoundsChanged(_:)),
                    name: NSView.boundsDidChangeNotification, object: velocityScrollView.contentView
                )
                isObservingBounds = true
            }
            subscribeHits()
            driver?.attach(to: self)
            updateDisplayLink()
        } else {
            if isObservingBounds {
                NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
                isObservingBounds = false
            }
            unsubscribeHits()
            driver?.detach()
            popover?.performClose(nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func subscribeHits() {
        unsubscribeHits()
        hitToken = session.onHit { [weak self] hit in
            guard let self, hit.source == .sequencer, !hit.isRelease else { return }
            self.gridDocView.flashHit(pad: hit.pad, tick: hit.tick)
            if self.driver?.isRunning == false {
                self.driver?.setRunning(true)
            }
        }
    }

    private func unsubscribeHits() {
        if let hitToken { session.removeHitHandler(hitToken) }
        hitToken = nil
    }

    func apply(_ next: StepGridModel) {
        let prev = model
        model = next

        let layoutChanged = prev == nil
            || prev?.pattern.bars != next.pattern.bars
            || prev?.grid != next.grid
            || prev?.showVelocityLane != next.showVelocityLane
            || abs((prev?.zoomScale ?? 1.0) - next.zoomScale) > 0.001

        cornerHeader.bankName = SamplerConstants.bankNames[next.bank % SamplerConstants.bankNames.count]
        padColumnView.apply(next)
        overviewView.apply(next)
        rulerView.apply(next)
        gridDocView.apply(next)
        velocityDocView.apply(next)
        if let selectedRow = next.rows.first(where: { $0.isSelected }) {
            velocityHeader.apply(padName: selectedRow.name, color: SK.padNSColor(selectedRow.colorIndex))
        }

        if layoutChanged {
            self.needsLayout = true
            layout()
        }
        updateDisplayLink()
        if !next.isPlaying {
            gridDocView.clearPlayhead()
            rulerView.clearPlayhead()
            overviewView.clearPlayhead()
        }
    }

    private func updateDisplayLink() {
        let shouldRun = (model?.isPlaying == true) || gridDocView.hasActiveFlashes
        driver?.setRunning(shouldRun)
    }

    override func layout() {
        super.layout()
        guard let model else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let padColWidth: CGFloat = width >= 500 ? 124 : 102
        let gridAreaWidth = max(width - padColWidth, 120)
        let metrics = StepGridLayoutMetrics(totalSteps: model.totalSteps, grid: model.grid,
                                            visibleWidth: gridAreaWidth, zoomScale: model.zoomScale)
        let showOverview = model.pattern.bars > 1 || metrics.contentWidth > gridAreaWidth + 2
        let overviewH: CGFloat = showOverview ? 18 : 0
        let rulerH: CGFloat = 20
        let velocityH: CGFloat = model.showVelocityLane ? 66 : 0
        let topH = overviewH + rulerH
        let gridH = max(height - topH - velocityH, 40)

        cornerHeader.frame = CGRect(x: 0, y: 0, width: padColWidth, height: topH)
        overviewView.isHidden = !showOverview
        overviewView.frame = CGRect(x: padColWidth, y: 0, width: gridAreaWidth, height: overviewH)
        rulerView.frame = CGRect(x: padColWidth, y: overviewH, width: gridAreaWidth, height: rulerH)

        padScrollView.frame = CGRect(x: 0, y: topH, width: padColWidth, height: gridH)
        gridScrollView.frame = CGRect(x: padColWidth, y: topH, width: gridAreaWidth, height: gridH)

        velocityHeader.isHidden = !model.showVelocityLane
        velocityScrollView.isHidden = !model.showVelocityLane
        if model.showVelocityLane {
            velocityHeader.frame = CGRect(x: 0, y: topH + gridH, width: padColWidth, height: velocityH)
            velocityScrollView.frame = CGRect(x: padColWidth, y: topH + gridH, width: gridAreaWidth, height: velocityH)
        }

        padColumnView.frame = CGRect(x: 0, y: 0, width: padColWidth, height: metrics.contentHeight)
        let docWidth = max(metrics.contentWidth, gridAreaWidth)
        gridDocView.updateMetrics(metrics)
        gridDocView.frame = CGRect(x: 0, y: 0, width: docWidth, height: metrics.contentHeight)
        rulerView.updateMetrics(metrics)
        velocityDocView.updateMetrics(metrics)
        velocityDocView.frame = CGRect(x: 0, y: 0, width: docWidth, height: max(velocityH, 1))

        syncScrollPositions()
        lastLayoutWidth = width
    }

    @objc private func gridBoundsChanged(_ note: Notification) {
        syncScrollPositions()
    }

    @objc private func velocityBoundsChanged(_ note: Notification) {
        guard !isSyncingScroll else { return }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        let vx = velocityScrollView.contentView.bounds.origin.x
        let currentY = gridScrollView.contentView.bounds.origin.y
        gridScrollView.contentView.scroll(to: NSPoint(x: vx, y: currentY))
        gridScrollView.reflectScrolledClipView(gridScrollView.contentView)
        rulerView.scrollOffsetX = vx
        overviewView.updateViewport(
            offsetX: vx,
            visibleWidth: gridScrollView.contentView.bounds.width,
            contentWidth: gridDocView.bounds.width
        )
    }

    private func syncScrollPositions() {
        guard !isSyncingScroll else { return }
        isSyncingScroll = true
        defer { isSyncingScroll = false }
        let clipBounds = gridScrollView.contentView.bounds
        padScrollView.contentView.scroll(to: NSPoint(x: 0, y: clipBounds.origin.y))
        padScrollView.reflectScrolledClipView(padScrollView.contentView)
        rulerView.scrollOffsetX = clipBounds.origin.x
        if !velocityScrollView.isHidden {
            velocityScrollView.contentView.scroll(to: NSPoint(x: clipBounds.origin.x, y: 0))
            velocityScrollView.reflectScrolledClipView(velocityScrollView.contentView)
        }
        overviewView.updateViewport(
            offsetX: clipBounds.origin.x,
            visibleWidth: clipBounds.width,
            contentWidth: gridDocView.bounds.width
        )
    }

    private func scrollHorizontally(toCenterFraction frac: CGFloat) {
        let contentW = gridDocView.bounds.width
        let visibleW = gridScrollView.contentView.bounds.width
        guard contentW > visibleW else { return }
        let targetX = min(max(frac * contentW - visibleW * 0.5, 0), contentW - visibleW)
        let currentY = gridScrollView.contentView.bounds.origin.y
        gridScrollView.contentView.scroll(to: NSPoint(x: targetX, y: currentY))
        gridScrollView.reflectScrolledClipView(gridScrollView.contentView)
        syncScrollPositions()
    }

    private func applyZoom(factor: CGFloat, anchorContentX: CGFloat) {
        guard let model else { return }
        let oldWidth = max(gridDocView.bounds.width, 1)
        let clipBounds = gridScrollView.contentView.bounds
        let anchorInView = anchorContentX - clipBounds.origin.x
        let anchorFrac = min(max(anchorContentX / oldWidth, 0), 1)
        let nextZoom = min(max(model.zoomScale * factor, 0.5), 2.5)
        guard abs(nextZoom - model.zoomScale) > 0.002 else { return }
        onZoomChange?(nextZoom)
        var updated = model
        updated.zoomScale = nextZoom
        self.model = updated
        layout()
        let newWidth = max(gridDocView.bounds.width, 1)
        let maxScroll = max(newWidth - clipBounds.width, 0)
        let targetX = min(max(anchorFrac * newWidth - anchorInView, 0), maxScroll)
        gridScrollView.contentView.scroll(to: NSPoint(x: targetX, y: clipBounds.origin.y))
        gridScrollView.reflectScrolledClipView(gridScrollView.contentView)
        syncScrollPositions()
    }

    private func tickDisplay() {
        guard let model else { return }
        let status = session.engine.status()
        let selectedSlot = session.project.patternIndex(model.pattern.id) ?? 0
        let showingActive = status.playing && (Int(status.patternSlot) == selectedSlot || status.patternSlot < 0)

        if showingActive {
            let tick = status.tick.truncatingRemainder(dividingBy: Double(max(model.pattern.lengthTicks, 1)))
            gridDocView.updatePlayhead(tick: tick)
            rulerView.updatePlayhead(tick: tick)
            let frac = CGFloat(tick / Double(max(model.pattern.lengthTicks, 1)))
            overviewView.updatePlayhead(fraction: frac)
        } else {
            gridDocView.clearPlayhead()
            rulerView.clearPlayhead()
            overviewView.clearPlayhead()
        }

        gridDocView.stepFlashes()
        if !model.isPlaying && !gridDocView.hasActiveFlashes {
            driver?.setRunning(false)
        }
    }

    private func presentStepInspector(eventID: UUID, stepIndex: Int, pad: Int, in cellRect: CGRect) {
        popover?.performClose(nil)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !SequencerFormat.reduceMotion
        let color = SK.padColor(session.project.pads[pad].colorIndex)
        let name = session.padName(pad)
        let root = StepInspectorPopoverView(
            session: session,
            eventID: eventID,
            stepIndex: stepIndex,
            padName: name,
            padColor: color,
            onClose: { [weak pop] in pop?.performClose(nil) }
        )
        pop.contentViewController = NSHostingController(rootView: root)
        pop.show(relativeTo: cellRect, of: gridDocView, preferredEdge: .maxY)
        popover = pop
    }
}

// MARK: - Top-Left Corner Header

private final class StepCornerHeaderView: NSView {
    var bankName = "A" { didSet { if bankName != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x1A1817).cgColor)
        ctx.fill(bounds)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: 0, y: (bounds.height - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
        ctx.fill(CGRect(x: (bounds.width - 1).pixelAligned(scale: scale), y: 0, width: 1, height: bounds.height))

        let text = String(localized: "打击垫 · 库 \(bankName)")
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.55),
        ]
        let attr = NSAttributedString(string: text, attributes: attrs)
        let size = attr.size()
        attr.draw(at: NSPoint(x: 8, y: ((bounds.height - size.height) * 0.5).pixelAligned(scale: scale)))
    }
}

// MARK: - Bar Overview Strip

private final class StepBarOverviewView: NSView {
    var onJumpToFraction: ((CGFloat) -> Void)?
    private var model: StepGridModel?
    private var viewportStart: CGFloat = 0
    private var viewportSpan: CGFloat = 1
    private var playheadFraction: CGFloat?
    private let playheadLayer = CALayer()
    private var lastPlayheadX: CGFloat = .nan

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playheadLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.isHidden = true
        layer?.addSublayer(playheadLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        updatePlayheadLayer(force: true)
    }

    func apply(_ model: StepGridModel) {
        self.model = model
        needsDisplay = true
    }

    func updateViewport(offsetX: CGFloat, visibleWidth: CGFloat, contentWidth: CGFloat) {
        guard contentWidth > 0 else { return }
        let nextStart = min(max(offsetX / contentWidth, 0), 1)
        let nextSpan = min(max(visibleWidth / contentWidth, 0.05), 1)
        if abs(nextStart - viewportStart) > 0.002 || abs(nextSpan - viewportSpan) > 0.002 {
            viewportStart = nextStart
            viewportSpan = nextSpan
            needsDisplay = true
        }
    }

    func updatePlayhead(fraction: CGFloat) {
        guard !isHidden else { return }
        playheadFraction = fraction
        updatePlayheadLayer(force: false)
    }

    func clearPlayhead() {
        guard playheadFraction != nil || !playheadLayer.isHidden else { return }
        playheadFraction = nil
        lastPlayheadX = .nan
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLayer.isHidden = true
        CATransaction.commit()
    }

    private func updatePlayheadLayer(force: Bool) {
        guard let frac = playheadFraction, !isHidden, bounds.width > 1 else {
            if !playheadLayer.isHidden {
                lastPlayheadX = .nan
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                playheadLayer.isHidden = true
                CATransaction.commit()
            }
            return
        }
        let scale = window?.backingScaleFactor ?? 1
        let px = (frac * bounds.width).pixelAligned(scale: scale)
        guard force || playheadLayer.isHidden || px != lastPlayheadX || playheadLayer.bounds.height != bounds.height else {
            return
        }
        lastPlayheadX = px
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLayer.isHidden = false
        playheadLayer.frame = CGRect(x: px, y: 0, width: 2, height: bounds.height)
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) { jump(with: event) }
    override func mouseDragged(with event: NSEvent) { jump(with: event) }

    private func jump(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let frac = min(max(p.x / max(bounds.width, 1), 0), 1)
        onJumpToFraction?(frac)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x0E0D0C).cgColor)
        ctx.fill(bounds)

        let bars = max(model.pattern.bars, 1)
        let barW = bounds.width / CGFloat(bars)
        let length = Double(max(model.pattern.lengthTicks, 1))

        // Viewport highlight window drawn behind bar numbers and note dots so digits stay crisp
        let vx = (viewportStart * bounds.width).pixelAligned(scale: scale)
        let vw = max((viewportSpan * bounds.width).pixelAligned(scale: scale), 14)
        let viewRect = CGRect(x: vx + 1, y: 1, width: max(vw - 2, 10), height: bounds.height - 3)
        ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.09).cgColor)
        ctx.fill(viewRect)
        ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.32).cgColor)
        ctx.fill(CGRect(x: viewRect.minX, y: viewRect.minY, width: viewRect.width, height: 1))

        // Bar divisions and bar numbers
        for bar in 0..<bars {
            let x = (CGFloat(bar) * barW).pixelAligned(scale: scale)
            if bar > 0 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
                ctx.fill(CGRect(x: x, y: 0, width: 1, height: bounds.height))
            }
            let label = NSAttributedString(string: "\(bar + 1)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.55),
            ])
            label.draw(at: NSPoint(x: x + 6, y: 2))
        }

        // Miniature note dots across the bank
        let bankStart = model.bank * SamplerConstants.padsPerBank
        let bankEnd = bankStart + SamplerConstants.padsPerBank
        for event in model.pattern.events where event.pad >= bankStart && event.pad < bankEnd {
            let localRow = event.pad - bankStart
            let nx = (CGFloat(Double(event.tick) / length) * bounds.width).pixelAligned(scale: scale)
            let ny = (3 + CGFloat(localRow) / 16.0 * (bounds.height - 6)).pixelAligned(scale: scale)
            let colorIdx = model.rows[safe: localRow]?.colorIndex ?? 0
            ctx.setFillColor(SK.padNSColor(colorIdx).withAlphaComponent(0.8).cgColor)
            ctx.fill(CGRect(x: nx, y: ny, width: 2, height: 1.5))
        }

        // Start locator indicator
        if model.startTick > 0 {
            let sx = (CGFloat(Double(model.startTick) / length) * bounds.width).pixelAligned(scale: scale)
            ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.92).cgColor)
            ctx.fill(CGRect(x: sx, y: 0, width: 1.5, height: bounds.height))
        }

        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: 0, y: (bounds.height - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
    }
}

// MARK: - Beat Ruler

private final class StepBeatRulerView: NSView {
    var onLocateTick: ((Int) -> Void)?
    private var model: StepGridModel?
    private var metrics: StepGridLayoutMetrics?
    var scrollOffsetX: CGFloat = 0 { didSet { if abs(scrollOffsetX - oldValue) > 0.25 { needsDisplay = true; updatePlayheadLayer() } } }
    private var currentTick: Double?
    private let playheadCap = CALayer()
    private var trackingArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playheadCap.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadCap.cornerRadius = 1
        playheadCap.isHidden = true
        layer?.addSublayer(playheadCap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onLocateTick?(0)
            return
        }
        locate(at: event)
    }

    override func mouseDragged(with event: NSEvent) {
        locate(at: event)
    }

    private func locate(at event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let contentX = pt.x + scrollOffsetX
        guard let step = metrics.stepAt(x: contentX) else { return }
        let tick: Int
        if event.modifierFlags.contains(.shift) {
            let stepsPerBeat = max(SamplerConstants.ppq / model.grid.ticks, 1)
            let beatStep = (step / stepsPerBeat) * stepsPerBeat
            tick = beatStep * model.grid.ticks
        } else {
            tick = step * model.grid.ticks
        }
        onLocateTick?(tick)
    }

    func apply(_ model: StepGridModel) {
        self.model = model
        needsDisplay = true
    }

    func updateMetrics(_ metrics: StepGridLayoutMetrics) {
        self.metrics = metrics
        needsDisplay = true
        updatePlayheadLayer()
    }

    func updatePlayhead(tick: Double) {
        currentTick = tick
        updatePlayheadLayer()
    }

    func clearPlayhead() {
        currentTick = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadCap.isHidden = true
        CATransaction.commit()
    }

    private func updatePlayheadLayer() {
        guard let tick = currentTick, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        let x = (metrics.xForTick(tick, grid: model.grid) - scrollOffsetX).pixelAligned(scale: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadCap.isHidden = false
        playheadCap.frame = CGRect(x: x - 2, y: bounds.height - 5, width: 6, height: 5)
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x1A1817).cgColor)
        ctx.fill(bounds)

        let stepsPerBeat = max(SamplerConstants.ppq / model.grid.ticks, 1)
        let stepsPerBar = max(model.grid.stepsPerBar, 1)

        for step in stride(from: 0, to: model.totalSteps, by: stepsPerBeat) {
            let x = (metrics.xForStep(step) - scrollOffsetX).pixelAligned(scale: scale)
            guard x >= -40 && x <= bounds.width + 20 else { continue }
            let bar = step / stepsPerBar + 1
            let beat = (step % stepsPerBar) / stepsPerBeat + 1
            let isBarStart = beat == 1

            let tickColor = isBarStart
                ? NSColor(hex: 0xEFEAE1).withAlphaComponent(0.35)
                : NSColor.white.withAlphaComponent(0.14)
            ctx.setFillColor(tickColor.cgColor)
            ctx.fill(CGRect(x: x, y: isBarStart ? 4 : 11, width: 1, height: bounds.height - (isBarStart ? 4 : 11)))

            let text = isBarStart ? "\(bar)" : "\(bar).\(beat)"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: isBarStart ? .semibold : .regular),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(isBarStart ? 0.78 : 0.40),
            ]
            NSAttributedString(string: text, attributes: attrs).draw(at: NSPoint(x: x + 4, y: 3))
        }

        // Draggable start-position locator caret (amber when > 0, subtle ivory at 0)
        let startX = (metrics.xForTick(Double(model.startTick), grid: model.grid) - scrollOffsetX).pixelAligned(scale: scale)
        if startX >= -8 && startX <= bounds.width + 8 {
            let tri = CGMutablePath()
            tri.move(to: CGPoint(x: startX - 4.5, y: 1))
            tri.addLine(to: CGPoint(x: startX + 4.5, y: 1))
            tri.addLine(to: CGPoint(x: startX, y: 7))
            tri.closeSubpath()
            ctx.addPath(tri)
            ctx.setFillColor((model.startTick > 0 ? NSColor(hex: 0xF2A65A) : NSColor(hex: 0xF3EBDC).withAlphaComponent(0.55)).cgColor)
            ctx.fillPath()
            if model.startTick > 0 {
                ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.85).cgColor)
                ctx.fill(CGRect(x: startX, y: 7, width: 1.5, height: max(bounds.height - 8, 1)))
            }
        }

        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: 0, y: (bounds.height - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
    }
}

// MARK: - Fixed Pad Column (16 Rows)

private final class StepPadColumnView: NSView {
    var onSelectAndHit: ((Int) -> Void)?
    var onOpenPianoRoll: ((Int) -> Void)?
    var onReleasePad: ((Int) -> Void)?
    var onToggleMute: ((Int) -> Void)?
    var onToggleSolo: ((Int) -> Void)?
    var onScrollForward: ((NSEvent) -> Void)?

    private var model: StepGridModel?
    private let rowHeight: CGFloat = 24
    private var heldPad: Int?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ model: StepGridModel) {
        self.model = model
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollForward?(event)
    }

    private func muteRect(for row: Int) -> CGRect {
        let y = CGFloat(row) * rowHeight + 4
        return CGRect(x: bounds.width - 38, y: y, width: 16, height: 16)
    }

    private func soloRect(for row: Int) -> CGRect {
        let y = CGFloat(row) * rowHeight + 4
        return CGRect(x: bounds.width - 20, y: y, width: 16, height: 16)
    }

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let row = Int(floor(pt.y / rowHeight))
        guard model.rows.indices.contains(row) else { return }
        let info = model.rows[row]

        if muteRect(for: row).contains(pt) {
            onToggleMute?(info.pad)
            return
        }
        if soloRect(for: row).contains(pt) {
            onToggleSolo?(info.pad)
            return
        }
        if event.clickCount == 2 {
            onOpenPianoRoll?(info.pad)
            return
        }
        heldPad = info.pad
        onSelectAndHit?(info.pad)
    }

    override func mouseUp(with event: NSEvent) {
        if let pad = heldPad {
            heldPad = nil
            onReleasePad?(pad)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x191716).cgColor)
        ctx.fill(dirtyRect)

        for (rowIndex, info) in model.rows.enumerated() {
            let y = CGFloat(rowIndex) * rowHeight
            let rowRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            guard rowRect.intersects(dirtyRect) else { continue }

            let dimmed = info.isEmpty && !info.hasNotes
            let padColor = SK.padNSColor(info.colorIndex)

            if info.isSelected {
                ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.08).cgColor)
                ctx.fill(rowRect)
            } else if rowIndex % 2 == 1 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.018).cgColor)
                ctx.fill(rowRect)
            }

            // Color bar on the left edge
            let stripeAlpha: CGFloat = dimmed ? 0.18 : (info.isSilenced ? 0.35 : 0.95)
            ctx.setFillColor(padColor.withAlphaComponent(stripeAlpha).cgColor)
            let stripeW: CGFloat = info.isSelected ? 4 : 3
            let stripeRect = CGRect(x: 4, y: y + 5, width: stripeW, height: rowHeight - 10)
            ctx.addPath(CGPath(roundedRect: stripeRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.fillPath()

            // Pad name
            let textColor: NSColor
            if dimmed {
                textColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.28)
            } else if info.isSilenced {
                textColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.45)
            } else if info.isSelected {
                textColor = NSColor(hex: 0xF3EBDC)
            } else {
                textColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.84)
            }

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: info.isSelected ? .semibold : .medium),
                .foregroundColor: textColor,
                .paragraphStyle: paragraph,
            ]
            let nameX: CGFloat = 12
            let nameW = max(bounds.width - nameX - 42, 20)
            let attr = NSAttributedString(string: info.name, attributes: attrs)
            let measured = attr.size()
            attr.draw(in: CGRect(x: nameX, y: (y + (rowHeight - measured.height) * 0.5).pixelAligned(scale: scale), width: nameW, height: ceil(measured.height)))

            // M & S micro keys
            drawMicroKey(
                ctx: ctx, rect: muteRect(for: rowIndex), title: "M",
                isOn: info.isMuted, light: NSColor(hex: 0xEC4949), dimmed: dimmed, scale: scale
            )
            drawMicroKey(
                ctx: ctx, rect: soloRect(for: rowIndex), title: "S",
                isOn: info.isSolo, light: NSColor(hex: 0xF2A65A), dimmed: dimmed, scale: scale
            )

            // Bottom subtle row separator
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.fill(CGRect(x: 0, y: (y + rowHeight - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
        }

        // Right boundary seam separating fixed pad column from scrollable step grid
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: (bounds.width - 1).pixelAligned(scale: scale), y: dirtyRect.minY, width: 1, height: dirtyRect.height))
    }

    private func drawMicroKey(ctx: CGContext, rect: CGRect, title: String, isOn: Bool, light: NSColor, dimmed: Bool, scale: CGFloat) {
        let path = CGPath(roundedRect: rect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        ctx.setFillColor((isOn ? light.withAlphaComponent(0.24) : NSColor(hex: 0x2B2825).withAlphaComponent(dimmed ? 0.45 : 0.9)).cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor((isOn ? light.withAlphaComponent(0.85) : NSColor.black.withAlphaComponent(0.55)).cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(path)
        ctx.strokePath()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let textColor = isOn ? light : NSColor(hex: 0xEFEAE1).withAlphaComponent(dimmed ? 0.22 : 0.48)
        let attr = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: textColor,
            .paragraphStyle: para,
        ])
        let size = attr.size()
        attr.draw(in: CGRect(x: rect.minX, y: (rect.minY + (rect.height - size.height) * 0.5).pixelAligned(scale: scale), width: rect.width, height: ceil(size.height)))
    }
}

// MARK: - Main Step Grid Document View (Static Drawing + GPU Playhead & Flash Layers)

@MainActor
final class StepGridDocumentView: NSView {
    private let session: SamplerSession
    private var model: StepGridModel?
    private var metrics: StepGridLayoutMetrics?

    var onInspectStep: ((UUID, Int, Int, CGRect) -> Void)?
    var onZoomDelta: ((CGFloat, CGFloat) -> Void)?

    // Separate GPU layers for 60 fps playback without invalidating static draw(_:)
    private let playheadStepLayer = CALayer()
    private let playheadLineLayer = CALayer()
    private var flashLayers: [CALayer] = []
    private var flashDeadlines: [CFTimeInterval] = Array(repeating: 0, count: SamplerConstants.padsPerBank)

    // Immediate mouse interaction state
    private enum DragMode {
        case none
        case paint(on: Bool)
        case optionVelocity(eventID: UUID, pad: Int, step: Int, startY: CGFloat, startVelocity: Double)
    }

    private struct CellKey: Hashable { var row: Int; var step: Int }
    private var dragMode: DragMode = .none
    private var visitedCells: Set<CellKey> = []
    private var lastDragPoint: CGPoint?
    private var velocityHUD: (rect: CGRect, value: Double)?

    // Cached accessibility step elements
    private var cachedStepElements: [NSAccessibilityElement]?

    init(session: SamplerSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setupOverlayLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupOverlayLayers() {
        playheadStepLayer.backgroundColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.06).cgColor
        playheadStepLayer.isHidden = true
        playheadStepLayer.zPosition = 5
        layer?.addSublayer(playheadStepLayer)

        for _ in 0..<SamplerConstants.padsPerBank {
            let flash = CALayer()
            flash.cornerRadius = 4
            flash.cornerCurve = .continuous
            flash.opacity = 0
            flash.zPosition = 8
            layer?.addSublayer(flash)
            flashLayers.append(flash)
        }

        playheadLineLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLineLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        playheadLineLayer.shadowOpacity = 0.75
        playheadLineLayer.shadowRadius = 4
        playheadLineLayer.shadowOffset = .zero
        playheadLineLayer.isHidden = true
        playheadLineLayer.zPosition = 12
        layer?.addSublayer(playheadLineLayer)
    }

    func apply(_ next: StepGridModel) {
        model = next
        cachedStepElements = nil
        needsDisplay = true
    }

    func updateMetrics(_ metrics: StepGridLayoutMetrics) {
        self.metrics = metrics
        cachedStepElements = nil
        needsDisplay = true
    }

    // MARK: - Dynamic Playhead & Flashes (Display Link Only)

    var hasActiveFlashes: Bool {
        let now = CACurrentMediaTime()
        return flashDeadlines.contains { $0 > now }
    }

    func updatePlayhead(tick: Double) {
        guard let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        let x = metrics.xForTick(tick, grid: model.grid).pixelAligned(scale: scale)
        let stepIndex = min(max(Int(floor(tick / Double(model.grid.ticks))), 0), model.totalSteps - 1)
        let stepX = metrics.xForStep(stepIndex)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadStepLayer.isHidden = false
        playheadStepLayer.frame = CGRect(x: stepX, y: 0, width: metrics.stepWidth, height: bounds.height)
        playheadLineLayer.isHidden = false
        playheadLineLayer.frame = CGRect(x: x, y: 0, width: 2, height: bounds.height)
        CATransaction.commit()
    }

    func clearPlayhead() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadStepLayer.isHidden = true
        playheadLineLayer.isHidden = true
        CATransaction.commit()
    }

    func flashHit(pad: Int, tick: Double) {
        guard let model, let metrics else { return }
        let bankStart = model.bank * SamplerConstants.padsPerBank
        let localRow = pad - bankStart
        guard (0..<SamplerConstants.padsPerBank).contains(localRow), flashLayers.indices.contains(localRow) else { return }
        let stepIndex = ((Int(tick.rounded()) + model.grid.ticks / 2) / model.grid.ticks) % max(model.totalSteps, 1)
        let cellRect = metrics.rectForCell(row: localRow, step: stepIndex)

        let flash = flashLayers[localRow]
        let color = SK.padNSColor(model.rows[safe: localRow]?.colorIndex ?? 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flash.frame = cellRect
        flash.backgroundColor = color.blended(withFraction: 0.45, of: .white)?.cgColor ?? color.cgColor
        flash.opacity = 0.85
        CATransaction.commit()
        flashDeadlines[localRow] = CACurrentMediaTime() + 0.16
    }

    func stepFlashes() {
        let now = CACurrentMediaTime()
        let needsWork = flashDeadlines.indices.contains { flashDeadlines[$0] > now || flashLayers[$0].opacity > 0 }
        guard needsWork else { return }
        let reduce = SequencerFormat.reduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for index in flashLayers.indices {
            let remaining = flashDeadlines[index] - now
            if remaining <= 0 {
                if flashLayers[index].opacity > 0 { flashLayers[index].opacity = 0 }
            } else {
                flashLayers[index].opacity = reduce ? 0.55 : Float(min(remaining / 0.16, 1) * 0.85)
            }
        }
        CATransaction.commit()
    }

    // MARK: - Immediate Mouse Painting, Option-Velocity Drag, Right-Click Inspector

    override func mouseDown(with event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard let row = metrics.rowAt(y: pt.y),
              let step = metrics.stepAt(x: pt.x),
              model.rows.indices.contains(row) else { return }

        let pad = model.rows[row].pad
        session.selectPad(pad)

        let existing = model.pattern.event(pad: pad, step: step, grid: model.grid)

        // Control-click opens step inspector on a lit step.
        if event.modifierFlags.contains(.control), let existing {
            onInspectStep?(existing.id, step, pad, metrics.rectForCell(row: row, step: step))
            return
        }

        // Option + drag on a lit step edits velocity vertically.
        if event.modifierFlags.contains(.option), let existing {
            dragMode = .optionVelocity(eventID: existing.id, pad: pad, step: step, startY: pt.y, startVelocity: existing.velocity)
            velocityHUD = (metrics.rectForCell(row: row, step: step), existing.velocity)
            needsDisplay = true
            return
        }

        // Immediate toggle on mouse down, followed by painting/erasing along drag stroke.
        let targetOn = existing == nil
        dragMode = .paint(on: targetOn)
        visitedCells = [CellKey(row: row, step: step)]
        lastDragPoint = pt
        applyStepImmediately(row: row, step: step, pad: pad, on: targetOn)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)

        switch dragMode {
        case .none:
            return
        case .optionVelocity(let eventID, _, let step, let startY, let startVelocity):
            let fine = event.modifierFlags.contains(.shift) ? 0.25 : 1.0
            let delta = Double(startY - pt.y) / 90.0 * fine
            let nextVel = min(max(startVelocity + delta, 0.05), 1.0)
            session.editEvent(eventID, coalesce: "vel") { $0.velocity = nextVel }
            // Reflect immediately in local snapshot so drag feedback is frame-instant.
            if var updated = self.model,
               let idx = updated.pattern.events.firstIndex(where: { $0.id == eventID }) {
                updated.pattern.events[idx].velocity = nextVel
                self.model = updated
            }
            if let row = metrics.rowAt(y: startY) {
                velocityHUD = (metrics.rectForCell(row: row, step: step), nextVel)
            }
            needsDisplay = true
        case .paint(let targetOn):
            let prev = lastDragPoint ?? pt
            let dist = hypot(pt.x - prev.x, pt.y - prev.y)
            let samples = max(Int(ceil(dist / 6.0)), 1)
            for s in 1...samples {
                let t = CGFloat(s) / CGFloat(samples)
                let samplePt = CGPoint(x: prev.x + (pt.x - prev.x) * t, y: prev.y + (pt.y - prev.y) * t)
                guard let row = metrics.rowAt(y: samplePt.y),
                      let step = metrics.stepAt(x: samplePt.x),
                      model.rows.indices.contains(row) else { continue }
                let key = CellKey(row: row, step: step)
                if visitedCells.insert(key).inserted {
                    let pad = model.rows[row].pad
                    applyStepImmediately(row: row, step: step, pad: pad, on: targetOn)
                }
            }
            lastDragPoint = pt
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
        session.endGesture()
        visitedCells.removeAll()
        lastDragPoint = nil
        if velocityHUD != nil {
            velocityHUD = nil
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard let row = metrics.rowAt(y: pt.y),
              let step = metrics.stepAt(x: pt.x),
              model.rows.indices.contains(row) else { return }
        let pad = model.rows[row].pad
        guard let existing = model.pattern.event(pad: pad, step: step, grid: model.grid) else { return }
        session.selectPad(pad)
        onInspectStep?(existing.id, step, pad, metrics.rectForCell(row: row, step: step))
    }

    override func magnify(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let factor = CGFloat(max(1.0 + event.magnification, 0.4))
        onZoomDelta?(factor, pt.x)
    }

    override func scrollWheel(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .option])
        if !mods.isEmpty, event.scrollingDeltaY != 0 {
            if event.hasPreciseScrollingDeltas, !event.momentumPhase.isEmpty { return }
            let pt = convert(event.locationInWindow, from: nil)
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.008 : 0.12
            let factor = CGFloat(exp(Double(event.scrollingDeltaY) * sensitivity))
            onZoomDelta?(factor, pt.x)
            return
        }
        super.scrollWheel(with: event)
    }

    private func applyStepImmediately(row: Int, step: Int, pad: Int, on: Bool) {
        session.setStep(pad: pad, step: step, on: on, velocity: 0.82)
        // Update local cached model synchronously so the key lights on this exact mouseDown frame.
        if var updated = model {
            updated.pattern = session.selectedPattern
            updated.rows[row].hasNotes = updated.pattern.events.contains { $0.pad == pad }
            model = updated
        }
        needsDisplay = true
    }

    // MARK: - Static Grid Rendering (Pixel-Aligned for 1x Displays)

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1

        ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
        ctx.fill(dirtyRect)

        // Index events by (localRow, step) once for O(1) cell lookup.
        let bankStart = model.bank * SamplerConstants.padsPerBank
        let bankEnd = bankStart + SamplerConstants.padsPerBank
        var eventMap: [CellKey: NoteEvent] = [:]
        for event in model.pattern.events where event.pad >= bankStart && event.pad < bankEnd {
            let localRow = event.pad - bankStart
            let step = model.pattern.step(of: event, grid: model.grid)
            let key = CellKey(row: localRow, step: step)
            if let current = eventMap[key] {
                if event.tick < current.tick { eventMap[key] = event }
            } else {
                eventMap[key] = event
            }
        }

        // Row backgrounds and horizontal hairlines
        for (rowIndex, info) in model.rows.enumerated() {
            let y = CGFloat(rowIndex) * metrics.rowHeight
            let rowRect = CGRect(x: dirtyRect.minX, y: y, width: dirtyRect.width, height: metrics.rowHeight)
            guard rowRect.intersects(dirtyRect) else { continue }
            if info.isSelected {
                ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.045).cgColor)
                ctx.fill(rowRect)
            } else if rowIndex % 2 == 1 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.012).cgColor)
                ctx.fill(rowRect)
            }
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.fill(CGRect(x: dirtyRect.minX, y: (y + metrics.rowHeight - 1).pixelAligned(scale: scale), width: dirtyRect.width, height: 1))
        }

        // Vertical bar separator lines
        for bar in 1..<model.pattern.bars {
            let step = bar * metrics.stepsPerBar
            let x = (metrics.xForStep(step) - (metrics.groupGap + metrics.barExtraGap) * 0.5).pixelAligned(scale: scale)
            if x >= dirtyRect.minX - 2 && x <= dirtyRect.maxX + 2 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.11).cgColor)
                ctx.fill(CGRect(x: x, y: dirtyRect.minY, width: 1, height: dirtyRect.height))
            }
        }

        // Start-position locator vertical line (amber)
        if model.startTick > 0 {
            let sx = metrics.xForTick(Double(model.startTick), grid: model.grid).pixelAligned(scale: scale)
            if sx >= dirtyRect.minX - 2 && sx <= dirtyRect.maxX + 2 {
                ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.55).cgColor)
                ctx.fill(CGRect(x: sx, y: dirtyRect.minY, width: 1.5, height: dirtyRect.height))
            }
        }

        // Draw step keys grouped in beats
        for (rowIndex, info) in model.rows.enumerated() {
            let rowY = CGFloat(rowIndex) * metrics.rowHeight
            guard rowY + metrics.rowHeight >= dirtyRect.minY && rowY <= dirtyRect.maxY else { continue }
            let dimmed = info.isEmpty && !info.hasNotes
            let padColor = SK.padNSColor(info.colorIndex)

            for step in 0..<model.totalSteps {
                let cellRect = metrics.rectForCell(row: rowIndex, step: step)
                guard cellRect.intersects(dirtyRect) else { continue }

                let groupIndex = step / metrics.groupSize
                let isOddGroup = (groupIndex % 2 == 0)

                // Hardware unlit key socket
                let keyPath = CGPath(roundedRect: cellRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                let baseTone: NSColor = isOddGroup ? NSColor(hex: 0x292623) : NSColor(hex: 0x22201E)
                ctx.setFillColor(baseTone.withAlphaComponent(dimmed ? 0.42 : 0.92).cgColor)
                ctx.addPath(keyPath)
                ctx.fillPath()

                // Top specular catchlight on key cap
                if !dimmed {
                    ctx.setFillColor(NSColor.white.withAlphaComponent(isOddGroup ? 0.065 : 0.04).cgColor)
                    ctx.fill(CGRect(x: cellRect.minX + 2, y: cellRect.minY + 1, width: max(cellRect.width - 4, 1), height: 1))
                }

                // Border seam
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(dimmed ? 0.35 : 0.65).cgColor)
                ctx.setLineWidth(1)
                ctx.addPath(keyPath)
                ctx.strokePath()

                guard let note = eventMap[CellKey(row: rowIndex, step: step)] else { continue }

                drawLitStep(
                    ctx: ctx,
                    cellRect: cellRect,
                    note: note,
                    step: step,
                    pattern: model.pattern,
                    grid: model.grid,
                    padColor: padColor,
                    isSilenced: info.isSilenced,
                    scale: scale
                )
            }
        }

        // Floating velocity value HUD during Option-drag
        if let hud = velocityHUD {
            let label = String(format: "%d%%", Int((hud.value * 100).rounded()))
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xF3EBDC),
            ]
            let attr = NSAttributedString(string: label, attributes: attrs)
            let size = attr.size()
            let boxW = size.width + 10
            let boxH = size.height + 4
            let boxX = min(max(hud.rect.midX - boxW * 0.5, 4), bounds.width - boxW - 4).pixelAligned(scale: scale)
            let boxY = max(hud.rect.minY - boxH - 4, 2).pixelAligned(scale: scale)
            let boxRect = CGRect(x: boxX, y: boxY, width: boxW, height: boxH)
            let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.setFillColor(NSColor(hex: 0x0C0B0A).withAlphaComponent(0.95).cgColor)
            ctx.addPath(boxPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor(hex: 0xF2A65A).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(boxPath)
            ctx.strokePath()
            attr.draw(at: NSPoint(x: boxRect.minX + 5, y: boxRect.minY + 2))
        }
    }

    private func drawLitStep(ctx: CGContext, cellRect: CGRect, note: NoteEvent, step: Int,
                             pattern: SamplerCore.Pattern, grid: StepGrid, padColor: NSColor,
                             isSilenced: Bool, scale: CGFloat) {
        let velocity = CGFloat(min(max(note.velocity, 0.05), 1))
        let prob = CGFloat(min(max(note.probability, 0.05), 1))
        let isProbabilistic = note.probability < 0.995
        let ratchet = min(max(note.ratchet, 1), 8)

        // Compute true micro-timing offset relative to the grid cell's nominal tick.
        let nominal = step * grid.ticks
        var deltaTick = note.tick - nominal
        if deltaTick > pattern.lengthTicks / 2 { deltaTick -= pattern.lengthTicks }
        if deltaTick < -pattern.lengthTicks / 2 { deltaTick += pattern.lengthTicks }
        let offsetFrac = CGFloat(deltaTick) / CGFloat(max(grid.ticks, 1))
        let shiftX = (offsetFrac * cellRect.width * 0.42).pixelAligned(scale: scale)

        let litRect = cellRect.insetBy(dx: 1, dy: 1).offsetBy(dx: shiftX, dy: 0)
        let clampedRect = litRect.intersection(cellRect.insetBy(dx: -3, dy: 0))

        // Dim background tint inside socket so partial velocity height still reads as an active key.
        let socketAlpha: CGFloat = isSilenced ? 0.14 : 0.24
        ctx.setFillColor(padColor.withAlphaComponent(socketAlpha).cgColor)
        ctx.addPath(CGPath(roundedRect: clampedRect, cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.fillPath()

        // Velocity expressed as BOTH lit height (24%...100%) and luminous intensity.
        let fillHeight = max((clampedRect.height * (0.24 + 0.76 * velocity)).pixelAligned(scale: scale), 4)
        let fillRect = CGRect(
            x: clampedRect.minX,
            y: clampedRect.maxY - fillHeight,
            width: clampedRect.width,
            height: fillHeight
        )
        let brightnessAlpha = (isSilenced ? 0.35 : (0.52 + 0.48 * velocity)) * (isProbabilistic ? (0.45 + 0.45 * prob) : 1)

        if ratchet > 1 {
            // Draw clearly separated vertical sub-strikes inside the key.
            let subGap: CGFloat = 1
            let subW = max((fillRect.width - CGFloat(ratchet - 1) * subGap) / CGFloat(ratchet), 1.5)
            ctx.setFillColor(padColor.withAlphaComponent(brightnessAlpha).cgColor)
            for idx in 0..<ratchet {
                let sx = (fillRect.minX + CGFloat(idx) * (subW + subGap)).pixelAligned(scale: scale)
                let sliceRect = CGRect(x: sx, y: fillRect.minY, width: max(subW, 1), height: fillRect.height)
                ctx.fill(sliceRect)
            }
        } else {
            ctx.setFillColor(padColor.withAlphaComponent(brightnessAlpha).cgColor)
            ctx.addPath(CGPath(roundedRect: fillRect, cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.fillPath()
        }

        // Bright top highlight cap on the velocity bar
        if !isSilenced {
            let capColor = padColor.blended(withFraction: 0.45, of: .white) ?? padColor
            ctx.setFillColor(capColor.withAlphaComponent(isProbabilistic ? 0.65 : 0.95).cgColor)
            ctx.fill(CGRect(x: fillRect.minX + 1, y: fillRect.minY, width: max(fillRect.width - 2, 1), height: 1.5))
        }

        // Probability < 100%: crisp dashed outline + corner probability dot so it reads at a glance.
        if isProbabilistic {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 2])
            ctx.addPath(CGPath(roundedRect: clampedRect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 2, cornerHeight: 2, transform: nil))
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Off-grid micro-timing indicator: crisp vertical anchor tick at exact onset edge
        if abs(deltaTick) > 3 {
            let tickX = (deltaTick > 0 ? clampedRect.minX : clampedRect.maxX - 1).pixelAligned(scale: scale)
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.9).cgColor)
            ctx.fill(CGRect(x: tickX, y: cellRect.minY + 1, width: 1.5, height: cellRect.height - 2))
        }

        // Non-zero pitch indicator: subtle amber micro-dot in top-left corner
        if abs(note.semitones) >= 0.5 {
            ctx.setFillColor(NSColor(hex: 0xF2A65A).cgColor)
            ctx.fill(CGRect(x: clampedRect.minX + 2, y: clampedRect.minY + 2, width: 3, height: 3))
        }
    }

    // MARK: - Accessibility (Each Step Exposed as Toggle)

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        if let cachedStepElements { return cachedStepElements }
        guard let model, let metrics else { return [] }
        var elements: [NSAccessibilityElement] = []
        let stepsPerBeat = max(SamplerConstants.ppq / model.grid.ticks, 1)
        let stepsPerBar = max(model.grid.stepsPerBar, 1)

        for (rowIndex, info) in model.rows.enumerated() where !info.isEmpty || info.hasNotes || info.isSelected {
            for step in 0..<model.totalSteps {
                let rect = metrics.rectForCell(row: rowIndex, step: step)
                let note = model.pattern.event(pad: info.pad, step: step, grid: model.grid)
                let bar = step / stepsPerBar + 1
                let beat = (step % stepsPerBar) / stepsPerBeat + 1
                let sub = (step % stepsPerBeat) + 1
                let label = String(localized: "\(info.name)，第 \(bar) 小节第 \(beat) 拍第 \(sub) 步")
                let element = StepAccessibilityElement(
                    parent: self,
                    frameInParent: rect,
                    label: label,
                    isOn: note != nil,
                    onToggle: { [weak self] in
                        self?.session.toggleStep(pad: info.pad, step: step)
                    }
                )
                elements.append(element)
            }
        }
        cachedStepElements = elements
        return elements
    }
}

private final class StepAccessibilityElement: NSAccessibilityElement {
    private weak var parentView: NSView?
    private let frameInParent: CGRect
    private let onToggle: () -> Void
    private var isOn: Bool

    init(parent: NSView, frameInParent: CGRect, label: String, isOn: Bool, onToggle: @escaping () -> Void) {
        self.parentView = parent
        self.frameInParent = frameInParent
        self.isOn = isOn
        self.onToggle = onToggle
        super.init()
        setAccessibilityRole(.checkBox)
        setAccessibilityParent(parent)
        setAccessibilityLabel(label)
        setAccessibilityValue(isOn ? 1 : 0)
    }

    override func accessibilityFrame() -> NSRect {
        guard let parentView, let window = parentView.window else { return .zero }
        let inWindow = parentView.convert(frameInParent, to: nil)
        return window.convertToScreen(inWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        onToggle()
        isOn.toggle()
        setAccessibilityValue(isOn ? 1 : 0)
        return true
    }
}

// MARK: - Velocity Lane (Selected Row, Horizontally Synced)

private final class StepVelocityHeaderView: NSView {
    private var padName = ""
    private var padColor = SK.padNSColor(0)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func apply(padName: String, color: NSColor) {
        self.padName = padName
        self.padColor = color
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x191716).cgColor)
        ctx.fill(bounds)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
        ctx.fill(CGRect(x: (bounds.width - 1).pixelAligned(scale: scale), y: 0, width: 1, height: bounds.height))

        let title = NSAttributedString(string: String(localized: "力度轨道"), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.55),
        ])
        title.draw(at: NSPoint(x: 8, y: 8))

        ctx.setFillColor(padColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: 8, y: 29, width: 6, height: 6))

        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let name = NSAttributedString(string: padName, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.85),
            .paragraphStyle: para,
        ])
        name.draw(in: CGRect(x: 18, y: 25, width: max(bounds.width - 24, 20), height: 16))
    }
}

@MainActor
final class StepVelocityDocumentView: NSView {
    private let session: SamplerSession
    private var model: StepGridModel?
    private var metrics: StepGridLayoutMetrics?

    init(session: SamplerSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(_ model: StepGridModel) {
        self.model = model
        needsDisplay = true
    }

    func updateMetrics(_ metrics: StepGridLayoutMetrics) {
        self.metrics = metrics
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) { editVelocity(at: event) }
    override func mouseDragged(with event: NSEvent) { editVelocity(at: event) }
    override func mouseUp(with event: NSEvent) { session.endGesture() }

    private func editVelocity(at event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard let step = metrics.stepAt(x: pt.x) else { return }
        let pad = model.selectedPad
        let usableH = max(bounds.height - 14, 1)
        let normalized = min(max(1.0 - Double((pt.y - 7) / usableH), 0.05), 1.0)

        if let existing = model.pattern.event(pad: pad, step: step, grid: model.grid) {
            session.editPattern(coalesce: "paint") { pattern in
                guard let index = pattern.events.firstIndex(where: { $0.id == existing.id }) else { return }
                pattern.events[index].velocity = normalized
            }
        } else {
            session.setStep(pad: pad, step: step, on: true, velocity: normalized)
        }
        if var updated = self.model {
            updated.pattern = session.selectedPattern
            self.model = updated
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x0F0E0D).cgColor)
        ctx.fill(dirtyRect)

        // Top separator and 50% guide line
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fill(CGRect(x: dirtyRect.minX, y: 0, width: dirtyRect.width, height: 1))
        let midY = (bounds.height * 0.5).pixelAligned(scale: scale)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
        ctx.fill(CGRect(x: dirtyRect.minX, y: midY, width: dirtyRect.width, height: 1))

        let pad = model.selectedPad
        let color = SK.padNSColor(session.project.pads[pad].colorIndex)
        let padTop: CGFloat = 8
        let padBottom: CGFloat = 6
        let maxBarH = max(bounds.height - padTop - padBottom, 4)

        for step in 0..<model.totalSteps {
            let x = metrics.xForStep(step)
            let slotRect = CGRect(x: x, y: padTop, width: metrics.stepWidth, height: maxBarH)
            guard slotRect.intersects(dirtyRect) else { continue }

            ctx.setFillColor(NSColor.white.withAlphaComponent(0.03).cgColor)
            ctx.fill(slotRect)

            guard let note = model.pattern.event(pad: pad, step: step, grid: model.grid) else { continue }
            let barH = max((CGFloat(note.velocity) * maxBarH).pixelAligned(scale: scale), 3)
            let barRect = CGRect(x: x + 2, y: bounds.height - padBottom - barH, width: max(metrics.stepWidth - 4, 2), height: barH)
            ctx.setFillColor(color.withAlphaComponent(0.85).cgColor)
            ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil))
            ctx.fillPath()

            // Crisp top handle cap
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.9).cgColor)
            ctx.fill(CGRect(x: barRect.minX, y: barRect.minY, width: barRect.width, height: 2))
        }
    }
}
