import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Snapshot of the selected pad's melodic data for the AppKit piano roll so static layers only
/// redraw when the pattern, pad, or view settings change—never on 60 fps playhead ticks.
struct PianoRollModel: Equatable {
    var pattern: SamplerCore.Pattern
    var grid: StepGrid
    var pad: Int
    var padName: String
    var padColorIndex: Int
    var isPadEmpty: Bool
    var isSilenced: Bool
    var isMono: Bool
    var chokeGroup: Int
    var startTick: Int
    var zoomScale: CGFloat
    var isPlaying: Bool
    var isSongMode: Bool
    var showVelocityLane: Bool
    var scaleHighlight: MusicalKey?
    var isKeyboardInputOn: Bool
    var pianoOctaveOffset: Int

    var notes: [NoteEvent] {
        pattern.events.filter { $0.pad == pad }
    }
}

/// Native 60 fps AppKit piano roll for sequencing One-Shot, Gate, and Loop pads melodically
/// and polyphonically across 4 octaves (-24...+24 semitones, C1...C5 with C3 = native pitch).
struct PianoRollCanvas: NSViewRepresentable {
    let session: SamplerSession
    let model: PianoRollModel
    var onZoomChange: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> PianoRollHostView {
        let view = PianoRollHostView(session: session)
        view.onZoomChange = onZoomChange
        view.apply(model)
        return view
    }

    func updateNSView(_ nsView: PianoRollHostView, context: Context) {
        nsView.onZoomChange = onZoomChange
        nsView.apply(model)
    }
}

// MARK: - Pitch & Scale Helpers

enum PianoRollPitch {
    static let minSemitone = -24
    static let maxSemitone = 24
    static let rowCount = maxSemitone - minSemitone + 1 // 49 rows: C5 (+24) down to C1 (-24)

    private static let sharpNames = ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
    private static let blackClasses: Set<Int> = [1, 3, 6, 8, 10]
    private static let majorIntervals: Set<Int> = [0, 2, 4, 5, 7, 9, 11]
    private static let minorIntervals: Set<Int> = [0, 2, 3, 5, 7, 8, 10]
    private static let keyboardHints: [Int: String] = [
        0: "A", 1: "W", 2: "S", 3: "E", 4: "D", 5: "F", 6: "T",
        7: "G", 8: "Y", 9: "H", 10: "U", 11: "J", 12: "K", 13: "O", 14: "L",
    ]

    enum ScaleRole {
        case none, tonic, inScale, outOfScale
    }

    static func semitone(forRow row: Int) -> Int {
        maxSemitone - min(max(row, 0), rowCount - 1)
    }

    static func row(forSemitone semitone: Int) -> Int {
        maxSemitone - min(max(semitone, minSemitone), maxSemitone)
    }

    static func pitchClass(_ semitone: Int) -> Int {
        ((semitone % 12) + 12) % 12
    }

    static func isBlackKey(_ semitone: Int) -> Bool {
        blackClasses.contains(pitchClass(semitone))
    }

    /// Names `0 st` as `C3` (MIDI 60 convention used by MPC / Ableton / Logic).
    static func noteName(_ semitone: Int) -> String {
        let midi = 60 + semitone
        let pc = ((midi % 12) + 12) % 12
        let octave = Int(floor(Double(midi) / 12.0)) - 2
        return "\(sharpNames[pc])\(octave)"
    }

    static func scaleRole(_ semitone: Int, key: MusicalKey?) -> ScaleRole {
        guard let key else { return .none }
        let interval = (pitchClass(semitone) - key.tonic + 12) % 12
        if interval == 0 { return .tonic }
        let intervals = key.isMinor ? minorIntervals : majorIntervals
        return intervals.contains(interval) ? .inScale : .outOfScale
    }

    static func computerKeyLabel(forSemitone semitone: Int, octaveOffset: Int) -> String? {
        let relative = semitone - octaveOffset * 12
        return keyboardHints[relative]
    }
}

// MARK: - Continuous Tick Geometry

struct PianoRollMetrics {
    let lengthTicks: Int
    let gridTicks: Int
    let pixelsPerTick: CGFloat
    let leftInset: CGFloat = 6
    let rightInset: CGFloat = 12
    let rowHeight: CGFloat = 17

    init(pattern: SamplerCore.Pattern, grid: StepGrid, visibleWidth: CGFloat, zoomScale: CGFloat) {
        self.lengthTicks = max(pattern.lengthTicks, SamplerConstants.ticksPerBar)
        self.gridTicks = max(grid.ticks, 60)

        let usableW = max(visibleWidth - leftInset - rightInset, 220)
        // Fit 1 bar nicely at 1.0x zoom; zoom range 0.5x...2.5x covers multi-bar overview to 1/32 detail.
        let basePixelsPerBar = min(max(usableW, 288), 640)
        let clampedZoom = min(max(zoomScale, 0.5), 2.5)
        let pixelsPerBar = min(max(basePixelsPerBar * clampedZoom, 144), 1440)
        self.pixelsPerTick = pixelsPerBar / CGFloat(SamplerConstants.ticksPerBar)
    }

    var contentWidth: CGFloat {
        leftInset + CGFloat(lengthTicks) * pixelsPerTick + rightInset
    }

    var contentHeight: CGFloat {
        CGFloat(PianoRollPitch.rowCount) * rowHeight
    }

    func xForTick(_ tick: Double) -> CGFloat {
        leftInset + CGFloat(tick) * pixelsPerTick
    }

    func tickForX(_ x: CGFloat) -> Double {
        Double((x - leftInset) / max(pixelsPerTick, 0.0001))
    }

    func yForSemitone(_ semitone: Int) -> CGFloat {
        CGFloat(PianoRollPitch.row(forSemitone: semitone)) * rowHeight
    }

    func semitoneAt(y: CGFloat) -> Int? {
        let row = Int(floor(y / rowHeight))
        guard (0..<PianoRollPitch.rowCount).contains(row) else { return nil }
        return PianoRollPitch.semitone(forRow: row)
    }

    func rectForNote(_ note: NoteEvent) -> CGRect {
        let x = xForTick(Double(note.tick))
        let width = max(CGFloat(max(note.duration, 30)) * pixelsPerTick, 8)
        let y = yForSemitone(Int(note.semitones.rounded())) + 1.5
        return CGRect(x: x, y: y, width: width, height: rowHeight - 3)
    }

    func snappedTick(forX x: CGFloat, free: Bool) -> Int {
        let raw = tickForX(x)
        let clamped = min(max(raw, 0), Double(max(lengthTicks - 1, 0)))
        if free {
            return Int(clamped.rounded())
        }
        let step = Int(floor(clamped / Double(gridTicks)))
        return min(max(step * gridTicks, 0), max(lengthTicks - 1, 0))
    }
}

// MARK: - Host View (Coordinates Keyboard, Ruler, Overview, Note Grid, Velocity Lane)

@MainActor
final class PianoRollHostView: NSView {
    private let session: SamplerSession
    private var model: PianoRollModel?
    var onZoomChange: ((CGFloat) -> Void)?

    private let cornerHeader = PianoRollCornerHeaderView()
    private let overviewView = PianoRollOverviewView()
    private let rulerView = PianoRollRulerView()
    private let keyScrollView = NSScrollView()
    private let keyboardView = PianoRollKeyboardView()
    private let gridScrollView = NSScrollView()
    private let gridDocView: PianoRollDocumentView
    private let velocityHeader = PianoRollVelocityHeaderView()
    private let velocityScrollView = NSScrollView()
    private let velocityDocView: PianoRollVelocityDocumentView

    private var driver: DisplayLinkDriver?
    private var hitToken: UUID?
    private var isSyncingScroll = false
    private var isObservingBounds = false
    private var hasCenteredVertically = false
    private var lastCenteredPad: Int?
    private var popover: NSPopover?

    init(session: SamplerSession) {
        self.session = session
        self.gridDocView = PianoRollDocumentView(session: session)
        self.velocityDocView = PianoRollVelocityDocumentView(session: session)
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
        keyScrollView.drawsBackground = false
        keyScrollView.hasVerticalScroller = false
        keyScrollView.hasHorizontalScroller = false
        keyScrollView.borderType = .noBorder
        keyScrollView.documentView = keyboardView
        keyScrollView.contentView.postsBoundsChangedNotifications = true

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

        cornerHeader.onCenterPitch = { [weak self] in
            self?.centerVerticalScroll(preferNotes: true)
        }

        keyboardView.onAuditionDown = { [weak self] semitone in
            guard let self, let model = self.model else { return }
            self.session.playbackFocus = .sequencer
            self.session.hitPad(model.pad, velocity: 0.85, semitones: Double(semitone))
        }
        keyboardView.onAuditionUp = { [weak self] semitone in
            guard let self, let model = self.model else { return }
            self.session.releasePad(model.pad, semitones: Double(semitone))
        }
        keyboardView.onScrollForward = { [weak self] event in
            self?.gridScrollView.scrollWheel(with: event)
        }

        overviewView.onJumpToFraction = { [weak self] frac in
            self?.scrollHorizontally(toCenterFraction: frac)
        }

        rulerView.onLocateTick = { [weak self] tick in
            self?.session.setSequencerStart(tick: tick)
        }

        gridDocView.onInspectNote = { [weak self] note, rect in
            self?.presentNoteInspector(note: note, in: rect)
        }
        gridDocView.onZoomDelta = { [weak self] factor, anchorContentX in
            self?.applyZoom(factor: factor, anchorContentX: anchorContentX)
        }
        gridDocView.onSelectionChange = { [weak self] noteID in
            self?.velocityDocView.selectedNoteID = noteID
        }
        gridDocView.onAuditionPitch = { [weak self] semitone, active in
            self?.keyboardView.setAuditionPitch(active ? semitone : nil)
        }

        velocityDocView.onSelectNote = { [weak self] noteID in
            self?.gridDocView.selectedNoteID = noteID
            self?.velocityDocView.selectedNoteID = noteID
        }

        for sub in [cornerHeader, overviewView, rulerView, keyScrollView, gridScrollView, velocityHeader, velocityScrollView] as [NSView] {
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
            guard let self, let model = self.model, hit.pad == model.pad else { return }
            let semi = Int(hit.semitones.rounded())
            if hit.isRelease {
                self.keyboardView.noteOff(semitone: semi)
            } else {
                self.keyboardView.noteOn(semitone: semi, isSequencer: hit.source == .sequencer)
                if hit.source == .sequencer {
                    self.gridDocView.flashHit(tick: hit.tick, semitone: semi)
                }
                if self.driver?.isRunning == false {
                    self.driver?.setRunning(true)
                }
            }
        }
    }

    private func unsubscribeHits() {
        if let hitToken { session.removeHitHandler(hitToken) }
        hitToken = nil
    }

    func apply(_ next: PianoRollModel) {
        let prev = model
        model = next

        let padChanged = prev?.pad != next.pad
        let layoutChanged = prev == nil
            || prev?.pattern.bars != next.pattern.bars
            || prev?.grid != next.grid
            || prev?.showVelocityLane != next.showVelocityLane
            || abs((prev?.zoomScale ?? 1.0) - next.zoomScale) > 0.001

        let bank = next.pad / SamplerConstants.padsPerBank
        let local = next.pad % SamplerConstants.padsPerBank + 1
        let badge = "\(SamplerConstants.bankNames[bank % SamplerConstants.bankNames.count])\(local)"
        cornerHeader.apply(badge: badge, color: SK.padNSColor(next.padColorIndex))
        keyboardView.apply(next)
        overviewView.apply(next)
        rulerView.apply(next)
        gridDocView.apply(next)
        velocityDocView.apply(next)
        velocityHeader.apply(color: SK.padNSColor(next.padColorIndex))

        if padChanged {
            gridDocView.selectedNoteID = nil
            velocityDocView.selectedNoteID = nil
            keyboardView.clearLiveNotes()
        }

        if layoutChanged {
            needsLayout = true
            layout()
        }
        if padChanged || !hasCenteredVertically {
            centerVerticalScroll(preferNotes: true)
        }

        updateDisplayLink()
        if !next.isPlaying {
            gridDocView.clearPlayhead()
            rulerView.clearPlayhead()
            overviewView.clearPlayhead()
        }
    }

    private func updateDisplayLink() {
        let shouldRun = (model?.isPlaying == true) || gridDocView.hasActiveFlashes || keyboardView.hasActiveFlashes
        driver?.setRunning(shouldRun)
    }

    override func layout() {
        super.layout()
        guard let model else { return }
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }

        let keyColWidth: CGFloat = 56
        let gridAreaWidth = max(width - keyColWidth, 120)
        let metrics = PianoRollMetrics(
            pattern: model.pattern,
            grid: model.grid,
            visibleWidth: gridAreaWidth,
            zoomScale: model.zoomScale
        )
        let showOverview = model.pattern.bars > 1 || metrics.contentWidth > gridAreaWidth + 2
        let overviewH: CGFloat = showOverview ? 18 : 0
        let rulerH: CGFloat = 20
        let velocityH: CGFloat = model.showVelocityLane ? 60 : 0
        let topH = overviewH + rulerH
        let gridH = max(height - topH - velocityH, 60)

        cornerHeader.frame = CGRect(x: 0, y: 0, width: keyColWidth, height: topH)
        overviewView.isHidden = !showOverview
        overviewView.frame = CGRect(x: keyColWidth, y: 0, width: gridAreaWidth, height: overviewH)
        rulerView.frame = CGRect(x: keyColWidth, y: overviewH, width: gridAreaWidth, height: rulerH)

        keyScrollView.frame = CGRect(x: 0, y: topH, width: keyColWidth, height: gridH)
        gridScrollView.frame = CGRect(x: keyColWidth, y: topH, width: gridAreaWidth, height: gridH)

        velocityHeader.isHidden = !model.showVelocityLane
        velocityScrollView.isHidden = !model.showVelocityLane
        if model.showVelocityLane {
            velocityHeader.frame = CGRect(x: 0, y: topH + gridH, width: keyColWidth, height: velocityH)
            velocityScrollView.frame = CGRect(x: keyColWidth, y: topH + gridH, width: gridAreaWidth, height: velocityH)
        }

        keyboardView.rowHeight = metrics.rowHeight
        keyboardView.frame = CGRect(x: 0, y: 0, width: keyColWidth, height: metrics.contentHeight)

        let docWidth = max(metrics.contentWidth, gridAreaWidth)
        gridDocView.updateMetrics(metrics)
        gridDocView.frame = CGRect(x: 0, y: 0, width: docWidth, height: metrics.contentHeight)
        rulerView.updateMetrics(metrics)
        velocityDocView.updateMetrics(metrics)
        velocityDocView.frame = CGRect(x: 0, y: 0, width: docWidth, height: max(velocityH, 1))

        if !hasCenteredVertically || lastCenteredPad != model.pad {
            centerVerticalScroll(preferNotes: true)
        }
        syncScrollPositions()
    }

    private func centerVerticalScroll(preferNotes: Bool) {
        guard let model else { return }
        let visibleH = gridScrollView.contentView.bounds.height
        let contentH = gridDocView.bounds.height
        guard visibleH > 20, contentH > visibleH else { return }

        let targetSemitone: Double
        if preferNotes, !model.notes.isEmpty {
            let pitches = model.notes.map(\.semitones)
            let lo = pitches.min() ?? 0
            let hi = pitches.max() ?? 0
            targetSemitone = (lo + hi) * 0.5
        } else {
            targetSemitone = 0 // C3 native pitch
        }
        let rowHeight: CGFloat = 17
        let targetRow = CGFloat(PianoRollPitch.maxSemitone) - CGFloat(targetSemitone)
        let targetCenterY = (targetRow + 0.5) * rowHeight
        let maxScrollY = max(contentH - visibleH, 0)
        let targetY = min(max(targetCenterY - visibleH * 0.5, 0), maxScrollY)
        let currentX = gridScrollView.contentView.bounds.origin.x
        gridScrollView.contentView.scroll(to: NSPoint(x: currentX, y: targetY))
        gridScrollView.reflectScrolledClipView(gridScrollView.contentView)
        hasCenteredVertically = true
        lastCenteredPad = model.pad
        syncScrollPositions()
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
        keyScrollView.contentView.scroll(to: NSPoint(x: 0, y: clipBounds.origin.y))
        keyScrollView.reflectScrolledClipView(keyScrollView.contentView)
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
        keyboardView.stepFlashes()
        if !model.isPlaying && !gridDocView.hasActiveFlashes && !keyboardView.hasActiveFlashes {
            driver?.setRunning(false)
        }
    }

    private func presentNoteInspector(note: NoteEvent, in rect: CGRect) {
        popover?.performClose(nil)
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = !SequencerFormat.reduceMotion
        let color = SK.padColor(session.project.pads[note.pad].colorIndex)
        let name = session.padName(note.pad)
        let stepIndex = max(note.tick / max(session.grid.ticks, 1), 0)
        let root = StepInspectorPopoverView(
            session: session,
            eventID: note.id,
            stepIndex: stepIndex,
            padName: name,
            padColor: color,
            onClose: { [weak pop] in pop?.performClose(nil) }
        )
        pop.contentViewController = NSHostingController(rootView: root)
        pop.show(relativeTo: rect, of: gridDocView, preferredEdge: .maxY)
        popover = pop
    }
}

// MARK: - Top-Left Corner Header

private final class PianoRollCornerHeaderView: NSView {
    var onCenterPitch: (() -> Void)?
    private var badge = "A1"
    private var color = SK.padNSColor(0)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func apply(badge: String, color: NSColor) {
        self.badge = badge
        self.color = color
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        onCenterPitch?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x1A1817).cgColor)
        ctx.fill(bounds)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.fill(CGRect(x: 0, y: (bounds.height - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
        ctx.fill(CGRect(x: (bounds.width - 1).pixelAligned(scale: scale), y: 0, width: 1, height: bounds.height))

        let dotY = ((bounds.height - 6) * 0.5).pixelAligned(scale: scale)
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: 9, y: dotY, width: 6, height: 6))

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.75),
        ]
        let attr = NSAttributedString(string: badge, attributes: attrs)
        let size = attr.size()
        attr.draw(at: NSPoint(x: 20, y: ((bounds.height - size.height) * 0.5).pixelAligned(scale: scale)))
    }
}

// MARK: - Overview Strip

private final class PianoRollOverviewView: NSView {
    var onJumpToFraction: ((CGFloat) -> Void)?
    private var model: PianoRollModel?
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

    func apply(_ model: PianoRollModel) {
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

        let vx = (viewportStart * bounds.width).pixelAligned(scale: scale)
        let vw = max((viewportSpan * bounds.width).pixelAligned(scale: scale), 14)
        let viewRect = CGRect(x: vx + 1, y: 1, width: max(vw - 2, 10), height: bounds.height - 3)
        ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.09).cgColor)
        ctx.fill(viewRect)
        ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.32).cgColor)
        ctx.fill(CGRect(x: viewRect.minX, y: viewRect.minY, width: viewRect.width, height: 1))

        // Miniature melodic preview of the selected pad's notes (drawn behind bar labels)
        let notes = model.notes
        if !notes.isEmpty {
            let color = SK.padNSColor(model.padColorIndex)
            let span = CGFloat(PianoRollPitch.maxSemitone - PianoRollPitch.minSemitone)
            ctx.setFillColor(color.withAlphaComponent(0.85).cgColor)
            for note in notes {
                let nx = (CGFloat(Double(note.tick) / length) * bounds.width).pixelAligned(scale: scale)
                let nw = max((CGFloat(Double(note.duration) / length) * bounds.width).pixelAligned(scale: scale), 2)
                let normPitch = CGFloat(Double(PianoRollPitch.maxSemitone) - note.semitones) / max(span, 1)
                let ny = (3.5 + min(max(normPitch, 0), 1) * (bounds.height - 7)).pixelAligned(scale: scale)
                ctx.fill(CGRect(x: nx, y: ny, width: nw, height: 1.5))
            }
        }

        for bar in 0..<bars {
            let x = (CGFloat(bar) * barW).pixelAligned(scale: scale)
            if bar > 0 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.12).cgColor)
                ctx.fill(CGRect(x: x, y: 0, width: 1, height: bounds.height))
            }
            let label = NSAttributedString(string: "\(bar + 1)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.62),
            ])
            label.draw(at: NSPoint(x: x + 6, y: 2))
        }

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

private final class PianoRollRulerView: NSView {
    var onLocateTick: ((Int) -> Void)?
    private var model: PianoRollModel?
    private var metrics: PianoRollMetrics?
    var scrollOffsetX: CGFloat = 0 {
        didSet {
            if abs(scrollOffsetX - oldValue) > 0.25 {
                needsDisplay = true
                updatePlayheadLayer()
            }
        }
    }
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
        let rawTick = metrics.tickForX(contentX)
        let snapUnit = event.modifierFlags.contains(.shift) ? SamplerConstants.ppq : model.grid.ticks
        let snapped = Int(floor(max(rawTick, 0) / Double(snapUnit))) * snapUnit
        let clamped = min(max(snapped, 0), max(model.pattern.lengthTicks - 1, 0))
        onLocateTick?(clamped)
    }

    func apply(_ model: PianoRollModel) {
        self.model = model
        needsDisplay = true
    }

    func updateMetrics(_ metrics: PianoRollMetrics) {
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
        guard let tick = currentTick, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        let x = (metrics.xForTick(tick) - scrollOffsetX).pixelAligned(scale: scale)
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

        let ppq = SamplerConstants.ppq
        let totalBeats = max(model.pattern.lengthTicks / ppq, 1)

        for beatIndex in 0..<totalBeats {
            let tick = beatIndex * ppq
            let x = (metrics.xForTick(Double(tick)) - scrollOffsetX).pixelAligned(scale: scale)
            guard x >= -40 && x <= bounds.width + 20 else { continue }
            let bar = beatIndex / 4 + 1
            let beat = beatIndex % 4 + 1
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

        let startX = (metrics.xForTick(Double(model.startTick)) - scrollOffsetX).pixelAligned(scale: scale)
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

// MARK: - Left Interactive Piano Keyboard

private final class PianoRollKeyboardView: NSView {
    var onAuditionDown: ((Int) -> Void)?
    var onAuditionUp: ((Int) -> Void)?
    var onScrollForward: ((NSEvent) -> Void)?

    var rowHeight: CGFloat = 17
    private var model: PianoRollModel?
    private var heldKeySemitone: Int?
    private var auditionPitch: Int?
    private var heldLiveNotes: Set<Int> = []
    private var flashDeadlines: [Int: CFTimeInterval] = [:]

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var hasActiveFlashes: Bool {
        let now = CACurrentMediaTime()
        return flashDeadlines.values.contains { $0 > now }
    }

    func apply(_ model: PianoRollModel) {
        self.model = model
        needsDisplay = true
    }

    func setAuditionPitch(_ semitone: Int?) {
        guard auditionPitch != semitone else { return }
        auditionPitch = semitone
        needsDisplay = true
    }

    func noteOn(semitone: Int, isSequencer: Bool) {
        if isSequencer {
            flashDeadlines[semitone] = CACurrentMediaTime() + 0.16
        } else {
            heldLiveNotes.insert(semitone)
        }
        needsDisplay = true
    }

    func noteOff(semitone: Int) {
        if heldLiveNotes.remove(semitone) != nil {
            needsDisplay = true
        }
    }

    func clearLiveNotes() {
        heldLiveNotes.removeAll()
        flashDeadlines.removeAll()
        auditionPitch = nil
        needsDisplay = true
    }

    func stepFlashes() {
        guard !flashDeadlines.isEmpty else { return }
        let now = CACurrentMediaTime()
        let before = flashDeadlines.count
        flashDeadlines = flashDeadlines.filter { $0.value > now }
        if flashDeadlines.count != before || !flashDeadlines.isEmpty {
            needsDisplay = true
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollForward?(event)
    }

    private func semitone(at event: NSEvent) -> Int? {
        let pt = convert(event.locationInWindow, from: nil)
        let row = Int(floor(pt.y / rowHeight))
        guard (0..<PianoRollPitch.rowCount).contains(row) else { return nil }
        return PianoRollPitch.semitone(forRow: row)
    }

    override func mouseDown(with event: NSEvent) {
        guard let semi = semitone(at: event) else { return }
        heldKeySemitone = semi
        onAuditionDown?(semi)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let semi = semitone(at: event), semi != heldKeySemitone else { return }
        if let prev = heldKeySemitone {
            onAuditionUp?(prev)
        }
        heldKeySemitone = semi
        onAuditionDown?(semi)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if let prev = heldKeySemitone {
            heldKeySemitone = nil
            onAuditionUp?(prev)
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model else { return }
        let scale = window?.backingScaleFactor ?? 1
        let now = CACurrentMediaTime()
        let padColor = SK.padNSColor(model.padColorIndex)

        ctx.setFillColor(NSColor(hex: 0x181615).cgColor)
        ctx.fill(dirtyRect)

        for row in 0..<PianoRollPitch.rowCount {
            let y = CGFloat(row) * rowHeight
            let rowRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)
            guard rowRect.intersects(dirtyRect) else { continue }

            let semi = PianoRollPitch.semitone(forRow: row)
            let isBlack = PianoRollPitch.isBlackKey(semi)
            let pc = PianoRollPitch.pitchClass(semi)
            let isRootOrigin = semi == 0
            let scaleRole = PianoRollPitch.scaleRole(semi, key: model.scaleHighlight)

            let isPressed = heldKeySemitone == semi
                || auditionPitch == semi
                || heldLiveNotes.contains(semi)
                || (flashDeadlines[semi].map { $0 > now } ?? false)

            // Base white-key strip (all rows span full width so black keys visually overlay the left 58%)
            let whiteFill: NSColor = isPressed
                ? padColor.withAlphaComponent(0.55)
                : (isRootOrigin
                   ? NSColor(hex: 0x352E27)
                   : (isBlack ? NSColor(hex: 0x24211F) : NSColor(hex: 0x2F2B28)))
            ctx.setFillColor(whiteFill.cgColor)
            ctx.fill(rowRect)

            if isBlack {
                let capW = floor(bounds.width * 0.56)
                let capRect = CGRect(x: 0, y: y + 1, width: capW, height: rowHeight - 2)
                let blackFill: NSColor = isPressed
                    ? padColor.withAlphaComponent(0.88)
                    : NSColor(hex: 0x131110)
                let capPath = CGPath(roundedRect: capRect, cornerWidth: 2, cornerHeight: 2, transform: nil)
                ctx.setFillColor(blackFill.cgColor)
                ctx.addPath(capPath)
                ctx.fillPath()
                ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.65).cgColor)
                ctx.setLineWidth(0.75)
                ctx.addPath(capPath)
                ctx.strokePath()
            } else if !isPressed {
                // Subtle top specular on white key
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
                ctx.fill(CGRect(x: 0, y: y, width: bounds.width - 1, height: 1))
            }

            // Scale guide dot on the left margin when scale highlighting is active
            if scaleRole == .tonic {
                ctx.setFillColor(NSColor(hex: 0xF2A65A).cgColor)
                ctx.fillEllipse(in: CGRect(x: 3.5, y: y + (rowHeight - 4.5) * 0.5, width: 4.5, height: 4.5))
            } else if scaleRole == .inScale {
                ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.32).cgColor)
                ctx.fillEllipse(in: CGRect(x: 4.5, y: y + (rowHeight - 3) * 0.5, width: 3, height: 3))
            }

            // Octave labels (C1..C5) + computer keyboard hint when keyboard input is active
            if pc == 0 {
                let label = PianoRollPitch.noteName(semi)
                let textColor: NSColor
                if isPressed {
                    textColor = NSColor.white
                } else if isRootOrigin {
                    textColor = NSColor(hex: 0xF2A65A)
                } else {
                    textColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.65)
                }
                let attr = NSAttributedString(string: label, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: isRootOrigin ? .bold : .semibold),
                    .foregroundColor: textColor,
                ])
                let size = attr.size()
                let tx = (bounds.width - size.width - 5).pixelAligned(scale: scale)
                let ty = (y + (rowHeight - size.height) * 0.5).pixelAligned(scale: scale)
                attr.draw(at: NSPoint(x: tx, y: ty))
            } else if model.isKeyboardInputOn,
                      let hint = PianoRollPitch.computerKeyLabel(forSemitone: semi, octaveOffset: model.pianoOctaveOffset) {
                let attr = NSAttributedString(string: hint, attributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 8.5, weight: .semibold),
                    .foregroundColor: isPressed ? NSColor.white : NSColor(hex: 0xF2A65A).withAlphaComponent(0.75),
                ])
                let size = attr.size()
                let tx = (bounds.width - size.width - 6).pixelAligned(scale: scale)
                let ty = (y + (rowHeight - size.height) * 0.5).pixelAligned(scale: scale)
                attr.draw(at: NSPoint(x: tx, y: ty))
            }

            // Stronger divider right below C (between C and B of lower octave)
            let sepColor = pc == 0
                ? NSColor.white.withAlphaComponent(0.16)
                : NSColor.black.withAlphaComponent(0.42)
            ctx.setFillColor(sepColor.cgColor)
            ctx.fill(CGRect(x: 0, y: (y + rowHeight - 1).pixelAligned(scale: scale), width: bounds.width, height: 1))
        }

        // Right seam
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fill(CGRect(x: (bounds.width - 1).pixelAligned(scale: scale), y: dirtyRect.minY, width: 1, height: dirtyRect.height))
    }
}

// MARK: - Main Piano Roll Grid Document View

@MainActor
final class PianoRollDocumentView: NSView {
    private let session: SamplerSession
    private var model: PianoRollModel?
    private var metrics: PianoRollMetrics?

    var onInspectNote: ((NoteEvent, CGRect) -> Void)?
    var onZoomDelta: ((CGFloat, CGFloat) -> Void)?
    var onSelectionChange: ((UUID?) -> Void)?
    var onAuditionPitch: ((Int, Bool) -> Void)?

    var selectedNoteID: UUID? {
        didSet {
            if selectedNoteID != oldValue {
                needsDisplay = true
            }
        }
    }

    private var hoveredNoteID: UUID?
    private var hoveredResizeEdge = false
    private var lastNoteDuration: Int?
    private var trackingArea: NSTrackingArea?

    // GPU layers for 60 fps playhead & chord flashes
    private let playheadLineLayer = CALayer()
    private var flashLayers: [CALayer] = []
    private var flashDeadlines: [CFTimeInterval] = []
    private var nextFlashIndex = 0
    private let flashPoolCount = 12

    private enum DragMode {
        case none
        case create(noteID: UUID, anchorTick: Int, semitone: Int)
        case move(noteID: UUID, initialTick: Int, initialSemi: Int, anchorX: CGFloat, lastAuditionedSemi: Int)
        case resize(noteID: UUID, noteTick: Int)
        case velocity(noteID: UUID, startY: CGFloat, startVelocity: Double)
    }

    private var dragMode: DragMode = .none
    private var dragHUD: (rect: CGRect, text: String)?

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
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupOverlayLayers() {
        for _ in 0..<flashPoolCount {
            let flash = CALayer()
            flash.cornerRadius = 3
            flash.cornerCurve = .continuous
            flash.opacity = 0
            flash.zPosition = 8
            layer?.addSublayer(flash)
            flashLayers.append(flash)
            flashDeadlines.append(0)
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

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func apply(_ next: PianoRollModel) {
        model = next
        if let sel = selectedNoteID, !next.notes.contains(where: { $0.id == sel }) {
            selectedNoteID = nil
            onSelectionChange?(nil)
        }
        needsDisplay = true
    }

    func updateMetrics(_ metrics: PianoRollMetrics) {
        self.metrics = metrics
        needsDisplay = true
    }

    // MARK: - Dynamic Playhead & Flashes

    var hasActiveFlashes: Bool {
        let now = CACurrentMediaTime()
        return flashDeadlines.contains { $0 > now }
    }

    func updatePlayhead(tick: Double) {
        guard let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        let x = metrics.xForTick(tick).pixelAligned(scale: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLineLayer.isHidden = false
        playheadLineLayer.frame = CGRect(x: x, y: 0, width: 2, height: bounds.height)
        CATransaction.commit()
    }

    func clearPlayhead() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLineLayer.isHidden = true
        CATransaction.commit()
    }

    func flashHit(tick: Double, semitone: Int) {
        guard let model, let metrics else { return }
        let notes = model.notes
        let matching = notes.min { a, b in
            let da = abs(Double(a.tick) - tick) + abs(a.semitones - Double(semitone)) * 800
            let db = abs(Double(b.tick) - tick) + abs(b.semitones - Double(semitone)) * 800
            return da < db
        }
        let rect: CGRect
        if let matching, abs(matching.semitones - Double(semitone)) < 0.5,
           abs(Double(matching.tick) - tick) < Double(max(model.grid.ticks, 240)) {
            rect = metrics.rectForNote(matching)
        } else {
            rect = CGRect(
                x: metrics.xForTick(tick),
                y: metrics.yForSemitone(semitone) + 1.5,
                width: max(CGFloat(model.grid.ticks) * metrics.pixelsPerTick, 10),
                height: metrics.rowHeight - 3
            )
        }

        let idx = nextFlashIndex % flashPoolCount
        nextFlashIndex = (nextFlashIndex + 1) % flashPoolCount
        let flash = flashLayers[idx]
        let color = SK.padNSColor(model.padColorIndex)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        flash.frame = rect
        flash.backgroundColor = color.blended(withFraction: 0.5, of: .white)?.cgColor ?? color.cgColor
        flash.opacity = 0.85
        CATransaction.commit()
        flashDeadlines[idx] = CACurrentMediaTime() + 0.16
    }

    func stepFlashes() {
        let now = CACurrentMediaTime()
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

    // MARK: - Hit Testing & Cursor

    private func hitTestNote(at pt: CGPoint) -> (note: NoteEvent, rect: CGRect, onRightEdge: Bool)? {
        guard let model, let metrics else { return nil }
        let notes = model.notes
        // Check selected note first so overlapping notes stay controllable.
        let ordered = notes.sorted { lhs, rhs in
            if lhs.id == selectedNoteID { return true }
            if rhs.id == selectedNoteID { return false }
            return lhs.tick > rhs.tick
        }
        for note in ordered {
            let rect = metrics.rectForNote(note)
            if rect.insetBy(dx: -2, dy: -1).contains(pt) {
                let edgeZone = min(max(rect.width * 0.28, 5), 8)
                let onEdge = rect.width >= 12 && pt.x >= rect.maxX - edgeZone
                return (note, rect, onEdge)
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hit = hitTestNote(at: pt) {
            let changed = hoveredNoteID != hit.note.id || hoveredResizeEdge != hit.onRightEdge
            hoveredNoteID = hit.note.id
            hoveredResizeEdge = hit.onRightEdge
            if hit.onRightEdge {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.openHand.set()
            }
            if changed { needsDisplay = true }
        } else {
            if hoveredNoteID != nil || hoveredResizeEdge {
                hoveredNoteID = nil
                hoveredResizeEdge = false
                needsDisplay = true
            }
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoveredNoteID != nil || hoveredResizeEdge {
            hoveredNoteID = nil
            hoveredResizeEdge = false
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    // MARK: - Mouse Editing (Draw, Move, Resize, Velocity, Double-Click Delete, Right-Click Inspect)

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let model, let metrics else { return }
        session.playbackFocus = .sequencer
        let pt = convert(event.locationInWindow, from: nil)

        if let hit = hitTestNote(at: pt) {
            selectedNoteID = hit.note.id
            onSelectionChange?(hit.note.id)

            if event.modifierFlags.contains(.control) {
                onInspectNote?(hit.note, hit.rect)
                return
            }
            if event.clickCount == 2 {
                session.removePianoNote(hit.note.id)
                syncLocalModel()
                selectedNoteID = nil
                onSelectionChange?(nil)
                needsDisplay = true
                return
            }
            if event.modifierFlags.contains(.option) {
                dragMode = .velocity(noteID: hit.note.id, startY: pt.y, startVelocity: hit.note.velocity)
                dragHUD = (hit.rect, String(format: "%d%%", Int((hit.note.velocity * 100).rounded())))
                needsDisplay = true
                return
            }
            if hit.onRightEdge {
                dragMode = .resize(noteID: hit.note.id, noteTick: hit.note.tick)
                NSCursor.resizeLeftRight.set()
                dragHUD = (hit.rect, durationBadge(hit.note.duration, gridTicks: model.grid.ticks))
                needsDisplay = true
                return
            }

            let semi = Int(hit.note.semitones.rounded())
            dragMode = .move(
                noteID: hit.note.id,
                initialTick: hit.note.tick,
                initialSemi: semi,
                anchorX: pt.x,
                lastAuditionedSemi: semi
            )
            NSCursor.closedHand.set()
            auditionDown(semi)
            dragHUD = (hit.rect, PianoRollPitch.noteName(semi))
            needsDisplay = true
            return
        }

        // Empty canvas click: insert a new melodic note and allow dragging right to set length.
        guard let semi = metrics.semitoneAt(y: pt.y) else { return }
        let free = event.modifierFlags.contains(.command)
        let tick = metrics.snappedTick(forX: pt.x, free: free)
        let duration = min(lastNoteDuration ?? model.grid.ticks, max(model.pattern.lengthTicks - tick, model.grid.ticks))
        if let newID = session.addPianoNote(
            pad: model.pad,
            tick: tick,
            semitones: Double(semi),
            duration: max(duration, 30),
            velocity: 0.85
        ) {
            selectedNoteID = newID
            onSelectionChange?(newID)
            syncLocalModel()
            dragMode = .create(noteID: newID, anchorTick: tick, semitone: semi)
            auditionDown(semi)
            if let note = self.model?.notes.first(where: { $0.id == newID }) {
                dragHUD = (metrics.rectForNote(note), PianoRollPitch.noteName(semi))
            }
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model, let metrics else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let free = event.modifierFlags.contains(.command)

        switch dragMode {
        case .none:
            return

        case .create(let noteID, let anchorTick, let semi):
            let rawEnd = metrics.tickForX(pt.x)
            let rawDur = rawEnd - Double(anchorTick)
            let nextDur: Int
            if free {
                nextDur = max(Int(rawDur.rounded()), 30)
            } else {
                let steps = max(Int(ceil(rawDur / Double(model.grid.ticks))), 1)
                nextDur = steps * model.grid.ticks
            }
            let clampedDur = min(max(nextDur, 30), max(model.pattern.lengthTicks - anchorTick, 30))
            lastNoteDuration = clampedDur
            session.resizePianoNote(noteID, duration: clampedDur)
            syncLocalModel()
            if let note = self.model?.notes.first(where: { $0.id == noteID }) {
                let text = "\(PianoRollPitch.noteName(semi)) · \(durationBadge(clampedDur, gridTicks: model.grid.ticks))"
                dragHUD = (metrics.rectForNote(note), text)
            }
            needsDisplay = true

        case .resize(let noteID, let noteTick):
            let rawEnd = metrics.tickForX(pt.x)
            let rawDur = rawEnd - Double(noteTick)
            let nextDur: Int
            if free {
                nextDur = max(Int(rawDur.rounded()), 30)
            } else {
                let steps = max(Int((rawDur / Double(model.grid.ticks)).rounded()), 1)
                nextDur = steps * model.grid.ticks
            }
            let clampedDur = min(max(nextDur, 30), max(model.pattern.lengthTicks - noteTick, 30))
            lastNoteDuration = clampedDur
            session.resizePianoNote(noteID, duration: clampedDur)
            syncLocalModel()
            if let note = self.model?.notes.first(where: { $0.id == noteID }) {
                dragHUD = (metrics.rectForNote(note), durationBadge(clampedDur, gridTicks: model.grid.ticks))
            }
            needsDisplay = true

        case .move(let noteID, let initialTick, let initialSemi, let anchorX, let lastAuditionedSemi):
            let deltaTicks = Double((pt.x - anchorX) / max(metrics.pixelsPerTick, 0.0001))
            let rawTick = Double(initialTick) + deltaTicks
            let nextTick: Int
            if free {
                nextTick = min(max(Int(rawTick.rounded()), 0), max(model.pattern.lengthTicks - 1, 0))
            } else {
                let snapped = Int((rawTick / Double(model.grid.ticks)).rounded()) * model.grid.ticks
                nextTick = min(max(snapped, 0), max(model.pattern.lengthTicks - 1, 0))
            }
            let nextSemi = metrics.semitoneAt(y: pt.y) ?? initialSemi
            session.movePianoNote(noteID, toTick: nextTick, semitones: Double(nextSemi))
            syncLocalModel()
            if nextSemi != lastAuditionedSemi {
                auditionUp(lastAuditionedSemi)
                auditionDown(nextSemi)
                dragMode = .move(
                    noteID: noteID,
                    initialTick: initialTick,
                    initialSemi: initialSemi,
                    anchorX: anchorX,
                    lastAuditionedSemi: nextSemi
                )
            }
            if let note = self.model?.notes.first(where: { $0.id == noteID }) {
                dragHUD = (metrics.rectForNote(note), PianoRollPitch.noteName(nextSemi))
            }
            needsDisplay = true

        case .velocity(let noteID, let startY, let startVelocity):
            let fine = event.modifierFlags.contains(.shift) ? 0.25 : 1.0
            let delta = Double(startY - pt.y) / 90.0 * fine
            let nextVel = min(max(startVelocity + delta, 0.05), 1.0)
            session.editEvent(noteID, coalesce: "vel") { $0.velocity = nextVel }
            syncLocalModel()
            if let note = self.model?.notes.first(where: { $0.id == noteID }) {
                dragHUD = (metrics.rectForNote(note), String(format: "%d%%", Int((nextVel * 100).rounded())))
            }
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .create(_, _, let semi):
            auditionUp(semi)
        case .move(_, _, _, _, let lastSemi):
            auditionUp(lastSemi)
        case .none, .resize, .velocity:
            break
        }
        dragMode = .none
        session.endGesture()
        NSCursor.arrow.set()
        if dragHUD != nil {
            dragHUD = nil
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let hit = hitTestNote(at: pt) else { return }
        selectedNoteID = hit.note.id
        onSelectionChange?(hit.note.id)
        needsDisplay = true
        onInspectNote?(hit.note, hit.rect)
    }

    override func keyDown(with event: NSEvent) {
        guard let model, let noteID = selectedNoteID,
              let note = model.notes.first(where: { $0.id == noteID }) else {
            super.keyDown(with: event)
            return
        }
        let step = event.modifierFlags.contains(.shift) ? 12 : 1
        switch event.keyCode {
        case 51, 117: // Delete / Forward Delete
            session.removePianoNote(noteID)
            selectedNoteID = nil
            onSelectionChange?(nil)
            syncLocalModel()
            needsDisplay = true
        case 126: // Up arrow -> transpose selected note up
            let nextSemi = min(Int(note.semitones.rounded()) + step, PianoRollPitch.maxSemitone)
            session.movePianoNote(noteID, toTick: note.tick, semitones: Double(nextSemi))
            session.endGesture()
            auditionPulse(nextSemi)
            syncLocalModel()
            needsDisplay = true
        case 125: // Down arrow -> transpose selected note down
            let nextSemi = max(Int(note.semitones.rounded()) - step, PianoRollPitch.minSemitone)
            session.movePianoNote(noteID, toTick: note.tick, semitones: Double(nextSemi))
            session.endGesture()
            auditionPulse(nextSemi)
            syncLocalModel()
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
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

    private func auditionDown(_ semitone: Int) {
        guard let model, !model.isPadEmpty else { return }
        session.hitPad(model.pad, velocity: 0.85, semitones: Double(semitone))
        onAuditionPitch?(semitone, true)
    }

    private func auditionUp(_ semitone: Int) {
        guard let model else { return }
        session.releasePad(model.pad, semitones: Double(semitone))
        onAuditionPitch?(semitone, false)
    }

    private func auditionPulse(_ semitone: Int) {
        guard let model, !model.isPadEmpty else { return }
        session.hitPad(model.pad, velocity: 0.85, semitones: Double(semitone))
        session.releasePad(model.pad, semitones: Double(semitone))
    }

    private func syncLocalModel() {
        if var updated = model {
            updated.pattern = session.selectedPattern
            model = updated
        }
    }

    private func durationBadge(_ ticks: Int, gridTicks: Int) -> String {
        let beats = Double(ticks) / Double(SamplerConstants.ppq)
        if beats >= 1.0 && abs(beats - beats.rounded()) < 0.05 {
            return String(localized: "\(Int(beats.rounded())) 拍")
        }
        let steps = Double(ticks) / Double(max(gridTicks, 1))
        if abs(steps - steps.rounded()) < 0.08 && steps >= 1 {
            return String(localized: "\(Int(steps.rounded())) 格")
        }
        return String(format: "%.2f 拍", beats)
    }

    // MARK: - Static Rendering

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1

        ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
        ctx.fill(dirtyRect)

        // 1. Pitch lane rows
        for row in 0..<PianoRollPitch.rowCount {
            let y = CGFloat(row) * metrics.rowHeight
            let rowRect = CGRect(x: dirtyRect.minX, y: y, width: dirtyRect.width, height: metrics.rowHeight)
            guard rowRect.intersects(dirtyRect) else { continue }

            let semi = PianoRollPitch.semitone(forRow: row)
            let isBlack = PianoRollPitch.isBlackKey(semi)
            let pc = PianoRollPitch.pitchClass(semi)
            let scaleRole = PianoRollPitch.scaleRole(semi, key: model.scaleHighlight)

            let bg: NSColor
            if semi == 0 {
                bg = NSColor(hex: 0xF2A65A).withAlphaComponent(0.075)
            } else if scaleRole == .tonic {
                bg = NSColor(hex: 0xF2A65A).withAlphaComponent(0.06)
            } else if scaleRole == .outOfScale {
                bg = NSColor(hex: 0x0E0D0C)
            } else if isBlack {
                bg = NSColor(hex: 0x11100F)
            } else {
                bg = NSColor(hex: 0x181615)
            }
            ctx.setFillColor(bg.cgColor)
            ctx.fill(rowRect)

            let lineColor = pc == 0
                ? NSColor.white.withAlphaComponent(0.11)
                : NSColor.black.withAlphaComponent(0.35)
            ctx.setFillColor(lineColor.cgColor)
            ctx.fill(CGRect(x: dirtyRect.minX, y: (y + metrics.rowHeight - 1).pixelAligned(scale: scale), width: dirtyRect.width, height: 1))
        }

        // 2. Vertical beat & grid subdivisions
        let gridTicks = max(model.grid.ticks, 60)
        let ppq = SamplerConstants.ppq
        let barTicks = SamplerConstants.ticksPerBar
        var tick = 0
        while tick <= model.pattern.lengthTicks {
            let x = metrics.xForTick(Double(tick)).pixelAligned(scale: scale)
            if x >= dirtyRect.minX - 2 && x <= dirtyRect.maxX + 2 {
                let isBar = tick % barTicks == 0
                let isBeat = tick % ppq == 0
                let lineAlpha: CGFloat = isBar ? 0.16 : (isBeat ? 0.08 : 0.032)
                ctx.setFillColor(NSColor.white.withAlphaComponent(lineAlpha).cgColor)
                ctx.fill(CGRect(x: x, y: dirtyRect.minY, width: 1, height: dirtyRect.height))
            }
            tick += gridTicks
        }

        // 3. Start locator vertical line (amber)
        if model.startTick > 0 {
            let sx = metrics.xForTick(Double(model.startTick)).pixelAligned(scale: scale)
            if sx >= dirtyRect.minX - 2 && sx <= dirtyRect.maxX + 2 {
                ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.55).cgColor)
                ctx.fill(CGRect(x: sx, y: dirtyRect.minY, width: 1.5, height: dirtyRect.height))
            }
        }

        // 4. Melodic note bars
        let padColor = SK.padNSColor(model.padColorIndex)
        let notes = model.notes.sorted { lhs, rhs in
            if lhs.id == selectedNoteID { return false }
            if rhs.id == selectedNoteID { return true }
            return lhs.tick < rhs.tick
        }
        for note in notes {
            let rect = metrics.rectForNote(note)
            guard rect.intersects(dirtyRect) else { continue }
            drawNote(
                ctx: ctx,
                rect: rect,
                note: note,
                padColor: padColor,
                isSelected: note.id == selectedNoteID,
                isHovered: note.id == hoveredNoteID,
                isSilenced: model.isSilenced,
                scale: scale
            )
        }

        // 5. Floating HUD while dragging pitch / length / velocity
        if let hud = dragHUD {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xF3EBDC),
            ]
            let attr = NSAttributedString(string: hud.text, attributes: attrs)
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

    private func drawNote(ctx: CGContext, rect: CGRect, note: NoteEvent, padColor: NSColor,
                          isSelected: Bool, isHovered: Bool, isSilenced: Bool, scale: CGFloat) {
        let velocity = CGFloat(min(max(note.velocity, 0.05), 1))
        let isProbabilistic = note.probability < 0.995
        let ratchet = min(max(note.ratchet, 1), 8)
        let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)

        // Base body tinted by velocity
        let bodyAlpha = (isSilenced ? 0.34 : (0.48 + 0.50 * velocity)) * (isProbabilistic ? 0.65 : 1.0)
        ctx.setFillColor(padColor.withAlphaComponent(bodyAlpha).cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        // Bright top highlight cap
        if !isSilenced {
            let capColor = padColor.blended(withFraction: 0.45, of: .white) ?? padColor
            ctx.setFillColor(capColor.withAlphaComponent(0.9).cgColor)
            ctx.fill(CGRect(x: rect.minX + 1.5, y: rect.minY + 0.5, width: max(rect.width - 3, 1), height: 1.5))
        }

        // Left velocity gauge accent inside bar
        if rect.width >= 10 {
            let velH = max((rect.height - 4) * velocity, 2)
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.82).cgColor)
            ctx.fill(CGRect(x: rect.minX + 2, y: rect.maxY - 2 - velH, width: 2, height: velH))
        }

        // Ratchet divisions
        if ratchet > 1, rect.width >= 12 {
            let stepW = rect.width / CGFloat(ratchet)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            for idx in 1..<ratchet {
                let rx = (rect.minX + CGFloat(idx) * stepW).pixelAligned(scale: scale)
                ctx.fill(CGRect(x: rx, y: rect.minY + 2, width: 1, height: rect.height - 4))
            }
        }

        // Pitch label inside bar when wide enough
        if rect.width >= 26 {
            let label = PianoRollPitch.noteName(Int(note.semitones.rounded()))
            let attr = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0x0E0D0C).withAlphaComponent(0.9),
            ])
            let size = attr.size()
            if size.width + 8 <= rect.width {
                attr.draw(at: NSPoint(
                    x: (rect.minX + 6).pixelAligned(scale: scale),
                    y: (rect.minY + (rect.height - size.height) * 0.5).pixelAligned(scale: scale)
                ))
            }
        }

        // Resize edge grip on hover or selection
        if (isHovered || isSelected), rect.width >= 14 {
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.75).cgColor)
            ctx.fill(CGRect(x: (rect.maxX - 3).pixelAligned(scale: scale), y: rect.minY + 3, width: 1.5, height: rect.height - 6))
        }

        // Selection / probabilistic outline
        ctx.saveGState()
        if isSelected {
            ctx.setStrokeColor(NSColor(hex: 0xF3EBDC).cgColor)
            ctx.setLineWidth(1.4)
        } else if isProbabilistic {
            ctx.setStrokeColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1)
            ctx.setLineDash(phase: 0, lengths: [2, 2])
        } else {
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(0.9)
        }
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 2.5, cornerHeight: 2.5, transform: nil))
        ctx.strokePath()
        ctx.restoreGState()
    }
}

// MARK: - Piano Roll Velocity Lane

private final class PianoRollVelocityHeaderView: NSView {
    private var color = SK.padNSColor(0)

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func apply(color: NSColor) {
        self.color = color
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

        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: 8, y: 12, width: 5, height: 5))

        let title = NSAttributedString(string: String(localized: "力度"), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.65),
        ])
        title.draw(at: NSPoint(x: 17, y: 8))
    }
}

@MainActor
final class PianoRollVelocityDocumentView: NSView {
    private let session: SamplerSession
    private var model: PianoRollModel?
    private var metrics: PianoRollMetrics?
    var selectedNoteID: UUID? { didSet { if selectedNoteID != oldValue { needsDisplay = true } } }
    var onSelectNote: ((UUID) -> Void)?

    private var activeNoteID: UUID?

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

    func apply(_ model: PianoRollModel) {
        self.model = model
        needsDisplay = true
    }

    func updateMetrics(_ metrics: PianoRollMetrics) {
        self.metrics = metrics
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        activeNoteID = nearestNote(toX: pt.x)?.id
        if let activeNoteID {
            onSelectNote?(activeNoteID)
            applyVelocity(at: pt, to: activeNoteID)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let activeNoteID {
            applyVelocity(at: pt, to: activeNoteID)
        } else if let note = nearestNote(toX: pt.x) {
            onSelectNote?(note.id)
            applyVelocity(at: pt, to: note.id)
        }
    }

    override func mouseUp(with event: NSEvent) {
        activeNoteID = nil
        session.endGesture()
    }

    private func nearestNote(toX x: CGFloat) -> NoteEvent? {
        guard let model, let metrics else { return nil }
        let notes = model.notes
        guard !notes.isEmpty else { return nil }
        // Prefer currently selected note when multiple notes share a chord tick.
        let candidates = notes.filter { abs(metrics.xForTick(Double($0.tick)) - x) <= 14 }
        if let selected = candidates.first(where: { $0.id == selectedNoteID }) {
            return selected
        }
        return candidates.min {
            abs(metrics.xForTick(Double($0.tick)) - x) < abs(metrics.xForTick(Double($1.tick)) - x)
        }
    }

    private func applyVelocity(at pt: CGPoint, to noteID: UUID) {
        let usableH = max(bounds.height - 14, 1)
        let normalized = min(max(1.0 - Double((pt.y - 7) / usableH), 0.05), 1.0)
        session.editEvent(noteID, coalesce: "vel") { $0.velocity = normalized }
        if var updated = model {
            updated.pattern = session.selectedPattern
            model = updated
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model, let metrics else { return }
        let scale = window?.backingScaleFactor ?? 1
        ctx.setFillColor(NSColor(hex: 0x0F0E0D).cgColor)
        ctx.fill(dirtyRect)

        ctx.setFillColor(NSColor.white.withAlphaComponent(0.10).cgColor)
        ctx.fill(CGRect(x: dirtyRect.minX, y: 0, width: dirtyRect.width, height: 1))
        let midY = (bounds.height * 0.5).pixelAligned(scale: scale)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.05).cgColor)
        ctx.fill(CGRect(x: dirtyRect.minX, y: midY, width: dirtyRect.width, height: 1))

        let padColor = SK.padNSColor(model.padColorIndex)
        let padTop: CGFloat = 8
        let padBottom: CGFloat = 6
        let maxBarH = max(bounds.height - padTop - padBottom, 4)

        for note in model.notes {
            let x = (metrics.xForTick(Double(note.tick)) + 2).pixelAligned(scale: scale)
            guard x >= dirtyRect.minX - 8 && x <= dirtyRect.maxX + 8 else { continue }
            let isSelected = note.id == selectedNoteID
            let barH = max((CGFloat(note.velocity) * maxBarH).pixelAligned(scale: scale), 3)
            let topY = (bounds.height - padBottom - barH).pixelAligned(scale: scale)

            ctx.setFillColor((isSelected ? NSColor(hex: 0xF3EBDC) : padColor).withAlphaComponent(isSelected ? 0.95 : 0.82).cgColor)
            ctx.fill(CGRect(x: x - 1, y: topY, width: 2.5, height: barH))

            // Lollipop head
            let capR: CGFloat = isSelected ? 3.5 : 3
            ctx.fillEllipse(in: CGRect(x: x + 0.25 - capR, y: topY - capR * 0.5, width: capR * 2, height: capR * 2))
        }
    }
}
