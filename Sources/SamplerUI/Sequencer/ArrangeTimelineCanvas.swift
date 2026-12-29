import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Snapshot of song arrangement state for the AppKit timeline canvas.
struct ArrangeTimelineModel: Equatable {
    struct BlockInfo: Equatable {
        var section: SongSection
        var pattern: SamplerCore.Pattern
        var startBar: Int
        var totalBars: Int
        var padColors: [Int]
    }

    var blocks: [BlockInfo]
    var totalBars: Int
    var selectedSectionID: UUID?
    var pixelsPerBar: CGFloat
    var isPlaying: Bool
    var isSongMode: Bool
}

/// AppKit drag source card for a pattern in the left palette. Renders the pattern's name,
/// bar length, color strip, and miniature note map, and drags cleanly onto the timeline.
struct ArrangePatternCard: NSViewRepresentable {
    let pattern: SamplerCore.Pattern
    let padColors: [Int]
    let isCurrentPattern: Bool
    let onAppend: () -> Void
    let onSelectPattern: () -> Void

    final class CardView: NSView, NSDraggingSource {
        private var pattern: SamplerCore.Pattern?
        private var padColors: [Int] = []
        private var isCurrentPattern = false
        private var onAppend: (() -> Void)?
        private var onSelectPattern: (() -> Void)?
        private var mouseDownPoint: CGPoint?
        private var didStartDrag = false
        private var isHovered = false
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func apply(pattern: SamplerCore.Pattern, padColors: [Int], isCurrentPattern: Bool,
                   onAppend: @escaping () -> Void, onSelectPattern: @escaping () -> Void) {
            self.pattern = pattern
            self.padColors = padColors
            self.isCurrentPattern = isCurrentPattern
            self.onAppend = onAppend
            self.onSelectPattern = onSelectPattern
            needsDisplay = true
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            needsDisplay = true
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            needsDisplay = true
        }

        private var appendButtonRect: CGRect {
            CGRect(x: bounds.width - 26, y: 6, width: 20, height: 18)
        }

        override func mouseDown(with event: NSEvent) {
            let pt = convert(event.locationInWindow, from: nil)
            if appendButtonRect.contains(pt) {
                onAppend?()
                return
            }
            if event.clickCount == 2 {
                onAppend?()
                return
            }
            mouseDownPoint = pt
            didStartDrag = false
            onSelectPattern?()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let pattern, !didStartDrag, let start = mouseDownPoint else { return }
            let pt = convert(event.locationInWindow, from: nil)
            guard hypot(pt.x - start.x, pt.y - start.y) >= 4 else { return }
            didStartDrag = true

            let item = NSPasteboardItem()
            item.setString(pattern.id.uuidString, forType: SequencerPasteboard.pattern)
            let dragItem = NSDraggingItem(pasteboardWriter: item)
            dragItem.setDraggingFrame(bounds, contents: snapshotImage())
            beginDraggingSession(with: [dragItem], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            mouseDownPoint = nil
            didStartDrag = false
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }

        private func snapshotImage() -> NSImage? {
            guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
            cacheDisplay(in: bounds, to: rep)
            let img = NSImage(size: bounds.size)
            img.addRepresentation(rep)
            return img
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext, let pattern else { return }
            let scale = window?.backingScaleFactor ?? 1
            let color = SK.padNSColor(pattern.colorIndex)
            let cardRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let path = CGPath(roundedRect: cardRect, cornerWidth: 7, cornerHeight: 7, transform: nil)

            ctx.setFillColor((isHovered ? NSColor(hex: 0x302D2A) : NSColor(hex: 0x252220)).cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            // Top color strip
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            ctx.setFillColor(color.withAlphaComponent(0.9).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: bounds.height))
            ctx.restoreGState()

            // Border
            ctx.setStrokeColor((isCurrentPattern ? color.withAlphaComponent(0.6) : NSColor.black.withAlphaComponent(0.65)).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(path)
            ctx.strokePath()

            // Title + bar count
            let nameAttr = NSAttributedString(string: pattern.name, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xEFEAE1),
            ])
            nameAttr.draw(at: NSPoint(x: 11, y: 6))

            let barText = String(localized: "\(pattern.bars) 小节")
            let barAttr = NSAttributedString(string: barText, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.55),
            ])
            let barSize = barAttr.size()
            barAttr.draw(at: NSPoint(x: appendButtonRect.minX - barSize.width - 6, y: 8))

            // Quick append "+" key
            let btnRect = appendButtonRect
            let btnPath = CGPath(roundedRect: btnRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.setFillColor((isHovered ? NSColor(hex: 0x3F3B37) : NSColor(hex: 0x2D2A27)).cgColor)
            ctx.addPath(btnPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.55).cgColor)
            ctx.addPath(btnPath)
            ctx.strokePath()
            let plusPara = NSMutableParagraphStyle()
            plusPara.alignment = .center
            let plusAttr = NSAttributedString(string: "+", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(isHovered ? 0.95 : 0.65),
                .paragraphStyle: plusPara,
            ])
            let plusSize = plusAttr.size()
            let plusY = (btnRect.minY + (btnRect.height - plusSize.height) * 0.5 - 0.5).pixelAligned(scale: scale)
            plusAttr.draw(in: CGRect(x: btnRect.minX, y: plusY, width: btnRect.width, height: ceil(plusSize.height)))

            // Miniature note map inside a dark screen well
            let mapRect = CGRect(x: 11, y: 27, width: max(bounds.width - 19, 20), height: max(bounds.height - 34, 14))
            let mapPath = CGPath(roundedRect: mapRect, cornerWidth: 4, cornerHeight: 4, transform: nil)
            ctx.setFillColor(NSColor(hex: 0x100F0E).cgColor)
            ctx.addPath(mapPath)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.06).cgColor)
            ctx.addPath(mapPath)
            ctx.strokePath()

            // Bar lines inside note map
            if pattern.bars > 1 {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
                for bar in 1..<pattern.bars {
                    let x = (mapRect.minX + mapRect.width * CGFloat(bar) / CGFloat(pattern.bars)).pixelAligned(scale: scale)
                    ctx.fill(CGRect(x: x, y: mapRect.minY + 1, width: 1, height: mapRect.height - 2))
                }
            }

            // Miniature notes
            let length = Double(max(pattern.lengthTicks, 1))
            let usedPads = Array(Set(pattern.events.map(\.pad))).sorted()
            let rowCount = max(usedPads.count, 1)
            let padRowIndex = Dictionary(uniqueKeysWithValues: usedPads.enumerated().map { ($1, $0) })
            let innerH = max(mapRect.height - 6, 6)
            let noteH = min(max(floor(innerH / CGFloat(rowCount)) - 1, 1.5), 3.5)

            for event in pattern.events {
                let row = padRowIndex[event.pad] ?? 0
                let nx = (mapRect.minX + 2 + CGFloat(Double(event.tick) / length) * (mapRect.width - 4)).pixelAligned(scale: scale)
                let nw = max(CGFloat(Double(max(event.duration, 120)) / length) * (mapRect.width - 4), 2.5)
                let ny = (mapRect.minY + 3 + (CGFloat(row) + 0.5) / CGFloat(rowCount) * innerH - noteH * 0.5).pixelAligned(scale: scale)
                let padColor = SK.padNSColor(padColors[safe: event.pad] ?? pattern.colorIndex)
                ctx.setFillColor(padColor.withAlphaComponent(0.55 + 0.45 * CGFloat(event.velocity)).cgColor)
                ctx.fill(CGRect(x: nx, y: ny, width: min(nw, mapRect.maxX - nx - 1), height: noteH))
            }
        }
    }

    func makeNSView(context: Context) -> CardView {
        let view = CardView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.button)
        view.setAccessibilityLabel(String(localized: "节奏型 \(pattern.name)，\(pattern.bars) 小节，拖入时间轴或双击添加"))
        view.apply(pattern: pattern, padColors: padColors, isCurrentPattern: isCurrentPattern,
                   onAppend: onAppend, onSelectPattern: onSelectPattern)
        return view
    }

    func updateNSView(_ nsView: CardView, context: Context) {
        nsView.apply(pattern: pattern, padColors: padColors, isCurrentPattern: isCurrentPattern,
                     onAppend: onAppend, onSelectPattern: onSelectPattern)
    }
}

/// Drop target wrapper for the Arrange page's empty state so dragging a pattern directly
/// onto the empty timeline works immediately.
struct ArrangeEmptyDropTarget: NSViewRepresentable {
    let onDropPattern: (UUID) -> Void

    final class DropView: NSView {
        var onDropPattern: ((UUID) -> Void)?
        private var isDropActive = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([SequencerPasteboard.pattern])
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard sender.draggingPasteboard.string(forType: SequencerPasteboard.pattern) != nil else { return [] }
            isDropActive = true
            needsDisplay = true
            return .copy
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            isDropActive = false
            needsDisplay = true
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            isDropActive = false
            needsDisplay = true
            guard let text = sender.draggingPasteboard.string(forType: SequencerPasteboard.pattern),
                  let id = UUID(uuidString: text) else { return false }
            onDropPattern?(id)
            return true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard isDropActive, let ctx = NSGraphicsContext.current?.cgContext else { return }
            let rect = bounds.insetBy(dx: 2, dy: 2)
            let path = CGPath(roundedRect: rect, cornerWidth: 8, cornerHeight: 8, transform: nil)
            ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.08).cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.setStrokeColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.75).cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        view.onDropPattern = onDropPattern
        return view
    }

    func updateNSView(_ nsView: DropView, context: Context) {
        nsView.onDropPattern = onDropPattern
    }
}

// MARK: - Main Arrange Timeline Canvas

struct ArrangeTimelineCanvas: NSViewRepresentable {
    let session: SamplerSession
    let model: ArrangeTimelineModel
    let onSelectSection: (UUID?) -> Void
    let onZoomChange: (CGFloat) -> Void
    let onDeleteSelected: () -> Void

    func makeNSView(context: Context) -> ArrangeTimelineHostView {
        let view = ArrangeTimelineHostView(session: session)
        view.onSelectSection = onSelectSection
        view.onZoomChange = onZoomChange
        view.onDeleteSelected = onDeleteSelected
        view.apply(model)
        return view
    }

    func updateNSView(_ nsView: ArrangeTimelineHostView, context: Context) {
        nsView.onSelectSection = onSelectSection
        nsView.onZoomChange = onZoomChange
        nsView.onDeleteSelected = onDeleteSelected
        nsView.apply(model)
    }
}

@MainActor
final class ArrangeTimelineHostView: NSView {
    private let session: SamplerSession
    private var model: ArrangeTimelineModel?

    var onSelectSection: ((UUID?) -> Void)?
    var onZoomChange: ((CGFloat) -> Void)?
    var onDeleteSelected: (() -> Void)?

    private let scrollView = NSScrollView()
    private let docView: ArrangeTimelineDocumentView
    private var driver: DisplayLinkDriver?
    private var keyMonitor: Any?

    init(session: SamplerSession) {
        self.session = session
        self.docView = ArrangeTimelineDocumentView(session: session)
        super.init(frame: .zero)
        wantsLayer = true

        scrollView.drawsBackground = false
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.documentView = docView
        addSubview(scrollView)

        docView.onSelectSection = { [weak self] id in self?.onSelectSection?(id) }
        docView.onZoomChange = { [weak self] next in self?.onZoomChange?(next) }
        docView.onDeleteSelected = { [weak self] in self?.onDeleteSelected?() }

        driver = DisplayLinkDriver { [weak self] in
            self?.tickPlayhead()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            driver?.attach(to: self)
            driver?.setRunning(model?.isPlaying == true)
            installDeleteMonitor()
        } else {
            driver?.detach()
            removeDeleteMonitor()
        }
    }

    deinit {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    private func installDeleteMonitor() {
        removeDeleteMonitor()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 51 || event.keyCode == 117,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            let isTyping = NSApp.keyWindow?.firstResponder is NSText
            guard !isTyping, self.session.page == .arrange, self.model?.selectedSectionID != nil else {
                return event
            }
            MainActor.assumeIsolated { self.onDeleteSelected?() }
            return nil
        }
    }

    private func removeDeleteMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    func apply(_ next: ArrangeTimelineModel) {
        model = next
        docView.apply(next)
        updateDocumentSize()
        driver?.setRunning(next.isPlaying)
        if !next.isPlaying {
            docView.clearPlayhead()
        } else {
            tickPlayhead()
        }
    }

    override func layout() {
        super.layout()
        scrollView.frame = bounds
        updateDocumentSize()
    }

    private func updateDocumentSize() {
        guard let model else { return }
        let barsWidth = CGFloat(max(model.totalBars, 8)) * model.pixelsPerBar + 120
        let width = max(barsWidth, scrollView.contentView.bounds.width)
        let height = max(bounds.height, 120)
        docView.frame = CGRect(x: 0, y: 0, width: width, height: height)
    }

    private func tickPlayhead() {
        guard let model, !model.blocks.isEmpty else {
            docView.clearPlayhead()
            return
        }
        let status = session.engine.status()
        guard status.playing else {
            docView.clearPlayhead()
            return
        }

        let sectionIdx = min(max(Int(status.sectionIndex), 0), model.blocks.count - 1)
        let block = model.blocks[sectionIdx]
        let repeatIdx = min(max(Int(status.sectionRepeat), 0), max(block.section.repeats - 1, 0))
        let patternBars = Double(max(block.pattern.bars, 1))
        let patternLength = Double(max(block.pattern.lengthTicks, 1))
        let localBars = (status.tick.truncatingRemainder(dividingBy: patternLength)) / Double(SamplerConstants.ticksPerBar)
        let absoluteBar = Double(block.startBar) + Double(repeatIdx) * patternBars + min(max(localBars, 0), patternBars)
        let x = docView.xForBar(CGFloat(absoluteBar))

        docView.updatePlayhead(x: x)

        // Smoothly follow the playhead unless the user is actively dragging/resizing.
        if !docView.isUserDragging {
            let visible = scrollView.contentView.bounds
            let leadMargin: CGFloat = 44
            let trailMargin: CGFloat = 72
            if x > visible.maxX - trailMargin || x < visible.minX + leadMargin {
                let maxScrollX = max(docView.bounds.width - visible.width, 0)
                let targetX = min(max(x - visible.width * 0.25, 0), maxScrollX)
                scrollView.contentView.scroll(to: NSPoint(x: targetX, y: 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }
}

// MARK: - Timeline Document View (Static Blocks + Ruler + Drag/Resize/Reorder + GPU Playhead)

@MainActor
final class ArrangeTimelineDocumentView: NSView {
    private let session: SamplerSession
    private var model: ArrangeTimelineModel?

    var onSelectSection: ((UUID?) -> Void)?
    var onZoomChange: ((CGFloat) -> Void)?
    var onDeleteSelected: (() -> Void)?

    private let rulerHeight: CGFloat = 28
    private let leftPadding: CGFloat = 14
    private let blockTopInset: CGFloat = 10
    private let blockBottomInset: CGFloat = 12
    private let resizeHandleWidth: CGFloat = 10

    // Separate GPU playhead layers updated at 60 fps without redrawing timeline blocks.
    private let playheadLineLayer = CALayer()
    private let playheadCapLayer = CAShapeLayer()
    private let insertionLayer = CALayer()
    private let insertionBadgeLayer = CALayer()

    private enum Interaction {
        case none
        case resizeRepeats(sectionIndex: Int, sectionID: UUID, patternBars: Int, initialRepeats: Int, startX: CGFloat)
        case moveOrDuplicate(sourceIndex: Int, sectionID: UUID, startPoint: CGPoint, currentX: CGFloat, isDuplicate: Bool, isDragging: Bool)
    }

    private var interaction: Interaction = .none
    private var insertionIndex: Int?
    private var insertionIsCopy = false
    private var hoverResizeIndex: Int?
    private var trackingArea: NSTrackingArea?
    private var cachedBlockElements: [NSAccessibilityElement]?

    var isUserDragging: Bool {
        switch interaction {
        case .none: return false
        case .resizeRepeats, .moveOrDuplicate: return true
        }
    }

    init(session: SamplerSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        registerForDraggedTypes([SequencerPasteboard.pattern])
        setupOverlayLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setupOverlayLayers() {
        insertionLayer.backgroundColor = NSColor(hex: 0xF2A65A).cgColor
        insertionLayer.shadowColor = NSColor(hex: 0xF2A65A).cgColor
        insertionLayer.shadowOpacity = 0.85
        insertionLayer.shadowRadius = 4
        insertionLayer.shadowOffset = .zero
        insertionLayer.isHidden = true
        insertionLayer.zPosition = 20
        layer?.addSublayer(insertionLayer)

        insertionBadgeLayer.backgroundColor = NSColor(hex: 0xF2A65A).cgColor
        insertionBadgeLayer.cornerRadius = 4
        insertionBadgeLayer.isHidden = true
        insertionBadgeLayer.zPosition = 21
        layer?.addSublayer(insertionBadgeLayer)

        playheadLineLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLineLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        playheadLineLayer.shadowOpacity = 0.75
        playheadLineLayer.shadowRadius = 4
        playheadLineLayer.shadowOffset = .zero
        playheadLineLayer.isHidden = true
        playheadLineLayer.zPosition = 15
        layer?.addSublayer(playheadLineLayer)

        playheadCapLayer.fillColor = NSColor(hex: 0xEC4949).cgColor
        playheadCapLayer.isHidden = true
        playheadCapLayer.zPosition = 16
        layer?.addSublayer(playheadCapLayer)
    }

    func apply(_ next: ArrangeTimelineModel) {
        model = next
        cachedBlockElements = nil
        needsDisplay = true
    }

    func xForBar(_ bar: CGFloat) -> CGFloat {
        let ppb = model?.pixelsPerBar ?? 38
        return leftPadding + bar * ppb
    }

    private func rectForBlock(_ block: ArrangeTimelineModel.BlockInfo) -> CGRect {
        let x = xForBar(CGFloat(block.startBar))
        let w = max(CGFloat(block.totalBars) * (model?.pixelsPerBar ?? 38) - 2, 16)
        let y = rulerHeight + blockTopInset
        let h = max(bounds.height - rulerHeight - blockTopInset - blockBottomInset, 56)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    // MARK: - GPU Playhead

    func updatePlayhead(x: CGFloat) {
        let scale = window?.backingScaleFactor ?? 1
        let alignedX = x.pixelAligned(scale: scale)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLineLayer.isHidden = false
        playheadLineLayer.frame = CGRect(x: alignedX, y: rulerHeight - 4, width: 2, height: max(bounds.height - rulerHeight + 4, 1))
        playheadCapLayer.isHidden = false
        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: alignedX - 4, y: rulerHeight - 9))
        tri.addLine(to: CGPoint(x: alignedX + 6, y: rulerHeight - 9))
        tri.addLine(to: CGPoint(x: alignedX + 1, y: rulerHeight - 2))
        tri.closeSubpath()
        playheadCapLayer.path = tri
        CATransaction.commit()
    }

    func clearPlayhead() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLineLayer.isHidden = true
        playheadCapLayer.isHidden = true
        CATransaction.commit()
    }

    private func updateInsertionIndicator(index: Int?, isCopy: Bool) {
        insertionIndex = index
        insertionIsCopy = isCopy
        guard let index, let model else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            insertionLayer.isHidden = true
            insertionBadgeLayer.isHidden = true
            CATransaction.commit()
            return
        }
        let bar: Int
        if index < model.blocks.count {
            bar = model.blocks[index].startBar
        } else {
            bar = model.totalBars
        }
        let scale = window?.backingScaleFactor ?? 1
        let x = (xForBar(CGFloat(bar)) - 1).pixelAligned(scale: scale)
        let color = isCopy ? NSColor(hex: 0x8FBF7F) : NSColor(hex: 0xF2A65A)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        insertionLayer.backgroundColor = color.cgColor
        insertionLayer.shadowColor = color.cgColor
        insertionLayer.isHidden = false
        insertionLayer.frame = CGRect(x: x, y: rulerHeight + 4, width: 2, height: max(bounds.height - rulerHeight - 8, 20))
        insertionBadgeLayer.backgroundColor = color.cgColor
        insertionBadgeLayer.isHidden = false
        insertionBadgeLayer.frame = CGRect(x: x - 3, y: rulerHeight + 2, width: 8, height: 8)
        CATransaction.commit()
    }

    // MARK: - Tracking & Cursors

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard let model else { return }
        let pt = convert(event.locationInWindow, from: nil)
        var nextHover: Int?
        if pt.y >= rulerHeight {
            for (index, block) in model.blocks.enumerated() {
                let rect = rectForBlock(block)
                if pt.y >= rect.minY && pt.y <= rect.maxY && abs(pt.x - rect.maxX) <= resizeHandleWidth {
                    nextHover = index
                    break
                }
            }
        }
        if nextHover != hoverResizeIndex {
            hoverResizeIndex = nextHover
            needsDisplay = true
            if nextHover != nil {
                NSCursor.resizeLeftRight.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverResizeIndex != nil {
            hoverResizeIndex = nil
            needsDisplay = true
            NSCursor.arrow.set()
        }
    }

    // MARK: - Mouse Interactions (Locate, Select, Resize Repeats, Reorder, Option-Duplicate)

    override func mouseDown(with event: NSEvent) {
        guard let model else { return }
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)

        // Click on the bar ruler locates the engine to the section covering that bar.
        if pt.y <= rulerHeight {
            let bar = max(Int(floor((pt.x - leftPadding) / max(model.pixelsPerBar, 1))), 0)
            if let index = sectionIndex(atBar: bar, in: model) {
                session.engine.locate(section: index)
                onSelectSection?(model.blocks[index].section.id)
            }
            return
        }

        // Hit-test section blocks (right-edge resize takes precedence)
        for (index, block) in model.blocks.enumerated() {
            let rect = rectForBlock(block)
            guard pt.y >= rect.minY && pt.y <= rect.maxY else { continue }
            if abs(pt.x - rect.maxX) <= resizeHandleWidth {
                onSelectSection?(block.section.id)
                interaction = .resizeRepeats(
                    sectionIndex: index,
                    sectionID: block.section.id,
                    patternBars: max(block.pattern.bars, 1),
                    initialRepeats: max(block.section.repeats, 1),
                    startX: pt.x
                )
                NSCursor.resizeLeftRight.set()
                return
            }
            if rect.contains(pt) {
                onSelectSection?(block.section.id)
                if event.clickCount == 2 {
                    session.engine.locate(section: index)
                    return
                }
                interaction = .moveOrDuplicate(
                    sourceIndex: index,
                    sectionID: block.section.id,
                    startPoint: pt,
                    currentX: pt.x,
                    isDuplicate: event.modifierFlags.contains(.option),
                    isDragging: false
                )
                return
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let model else { return }
        let pt = convert(event.locationInWindow, from: nil)

        switch interaction {
        case .none:
            return
        case .resizeRepeats(let index, let sectionID, let patternBars, let initialRepeats, let startX):
            let patternWidth = max(CGFloat(patternBars) * model.pixelsPerBar, 12)
            let deltaRepeats = Int(((pt.x - startX) / patternWidth).rounded())
            let nextRepeats = min(max(initialRepeats + deltaRepeats, 1), 16)
            if model.blocks.indices.contains(index), model.blocks[index].section.repeats != nextRepeats {
                session.edit(coalesce: "arrange.repeats.\(sectionID.uuidString)") { project in
                    if let idx = project.arrangement.firstIndex(where: { $0.id == sectionID }) {
                        project.arrangement[idx].repeats = nextRepeats
                    }
                }
            }
        case .moveOrDuplicate(let sourceIndex, let sectionID, let startPoint, _, _, let alreadyDragging):
            let moved = alreadyDragging || abs(pt.x - startPoint.x) >= 6
            let isCopy = event.modifierFlags.contains(.option)
            interaction = .moveOrDuplicate(
                sourceIndex: sourceIndex,
                sectionID: sectionID,
                startPoint: startPoint,
                currentX: pt.x,
                isDuplicate: isCopy,
                isDragging: moved
            )
            if moved {
                let targetIdx = insertionSlot(forX: pt.x, in: model)
                updateInsertionIndicator(index: targetIdx, isCopy: isCopy)
                if isCopy { NSCursor.dragCopy.set() } else { NSCursor.closedHand.set() }
                needsDisplay = true
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            interaction = .none
            session.endGesture()
            updateInsertionIndicator(index: nil, isCopy: false)
            NSCursor.arrow.set()
            needsDisplay = true
        }
        guard let model else { return }

        if case .moveOrDuplicate(let sourceIndex, _, _, let currentX, let isDuplicate, let isDragging) = interaction,
           isDragging, model.blocks.indices.contains(sourceIndex) {
            let targetIndex = insertionSlot(forX: currentX, in: model)
            if isDuplicate {
                let source = model.blocks[sourceIndex].section
                let copy = SongSection(patternID: source.patternID, repeats: source.repeats, mutedPads: source.mutedPads)
                session.edit { project in
                    let clamped = min(max(targetIndex, 0), project.arrangement.count)
                    project.arrangement.insert(copy, at: clamped)
                }
                onSelectSection?(copy.id)
            } else {
                guard targetIndex != sourceIndex && targetIndex != sourceIndex + 1 else { return }
                let movedID = model.blocks[sourceIndex].section.id
                session.edit { project in
                    guard project.arrangement.indices.contains(sourceIndex) else { return }
                    let item = project.arrangement.remove(at: sourceIndex)
                    let adjusted = targetIndex > sourceIndex ? targetIndex - 1 : targetIndex
                    let clamped = min(max(adjusted, 0), project.arrangement.count)
                    project.arrangement.insert(item, at: clamped)
                }
                onSelectSection?(movedID)
            }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {
            onDeleteSelected?()
            return
        }
        super.keyDown(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard let model else { return }
        let next = min(max(model.pixelsPerBar * (1 + event.magnification), 14), 96)
        onZoomChange?(next)
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.option), let model {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.25 : event.scrollingDeltaY * 3
            let next = min(max(model.pixelsPerBar + delta, 14), 96)
            onZoomChange?(next)
            return
        }
        super.scrollWheel(with: event)
    }

    // MARK: - External Pattern Drag & Drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateExternalDrop(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateExternalDrop(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        updateInsertionIndicator(index: nil, isCopy: false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { updateInsertionIndicator(index: nil, isCopy: false) }
        guard let model,
              let text = sender.draggingPasteboard.string(forType: SequencerPasteboard.pattern),
              let patternID = UUID(uuidString: text),
              session.project.patternIndex(patternID) != nil else {
            return false
        }
        let pt = convert(sender.draggingLocation, from: nil)
        let targetIndex = insertionSlot(forX: pt.x, in: model)
        let newSection = SongSection(patternID: patternID, repeats: 1)
        session.edit { project in
            let clamped = min(max(targetIndex, 0), project.arrangement.count)
            project.arrangement.insert(newSection, at: clamped)
        }
        onSelectSection?(newSection.id)
        return true
    }

    private func updateExternalDrop(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let model,
              sender.draggingPasteboard.string(forType: SequencerPasteboard.pattern) != nil else {
            return []
        }
        let pt = convert(sender.draggingLocation, from: nil)
        let idx = insertionSlot(forX: pt.x, in: model)
        updateInsertionIndicator(index: idx, isCopy: true)
        return .copy
    }

    private func insertionSlot(forX x: CGFloat, in model: ArrangeTimelineModel) -> Int {
        for (index, block) in model.blocks.enumerated() {
            let rect = rectForBlock(block)
            if x < rect.midX { return index }
        }
        return model.blocks.count
    }

    private func sectionIndex(atBar bar: Int, in model: ArrangeTimelineModel) -> Int? {
        for (index, block) in model.blocks.enumerated() {
            if bar >= block.startBar && bar < block.startBar + block.totalBars {
                return index
            }
        }
        return model.blocks.isEmpty ? nil : model.blocks.count - 1
    }

    // MARK: - Static Timeline Rendering

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let model else { return }
        let scale = window?.backingScaleFactor ?? 1

        // Sunken background
        ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
        ctx.fill(dirtyRect)

        // Ruler band
        let rulerRect = CGRect(x: dirtyRect.minX, y: 0, width: dirtyRect.width, height: rulerHeight)
        ctx.setFillColor(NSColor(hex: 0x1B1917).cgColor)
        ctx.fill(rulerRect)

        // Bar grid lines + ruler ticks
        let ppb = max(model.pixelsPerBar, 10)
        let barLabelStep: Int
        if ppb >= 32 { barLabelStep = 1 }
        else if ppb >= 18 { barLabelStep = 2 }
        else { barLabelStep = 4 }

        let visibleBars = max(Int(ceil((bounds.width - leftPadding) / ppb)) + 1, model.totalBars + 4)
        for bar in 0...visibleBars {
            let x = xForBar(CGFloat(bar)).pixelAligned(scale: scale)
            guard x >= dirtyRect.minX - 40 && x <= dirtyRect.maxX + 40 else { continue }
            let isMajor = bar % 4 == 0

            // Vertical timeline guide line
            ctx.setFillColor(NSColor.white.withAlphaComponent(isMajor ? 0.065 : 0.025).cgColor)
            ctx.fill(CGRect(x: x, y: rulerHeight, width: 1, height: bounds.height - rulerHeight))

            // Ruler tick
            let tickH: CGFloat = isMajor ? 10 : 6
            ctx.setFillColor(NSColor(hex: 0xEFEAE1).withAlphaComponent(isMajor ? 0.35 : 0.16).cgColor)
            ctx.fill(CGRect(x: x, y: rulerHeight - tickH, width: 1, height: tickH))

            if bar % barLabelStep == 0 {
                let label = NSAttributedString(string: "\(bar + 1)", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: isMajor ? .semibold : .regular),
                    .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(isMajor ? 0.72 : 0.42),
                ])
                label.draw(at: NSPoint(x: x + 4, y: 6))
            }
        }

        // Ruler bottom seam
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.09).cgColor)
        ctx.fill(CGRect(x: dirtyRect.minX, y: (rulerHeight - 1).pixelAligned(scale: scale), width: dirtyRect.width, height: 1))

        // Draw every section block
        for (index, block) in model.blocks.enumerated() {
            let rect = rectForBlock(block)
            guard rect.intersects(dirtyRect) else { continue }
            let isSelected = model.selectedSectionID == block.section.id
            let isDraggingThis: Bool
            if case .moveOrDuplicate(let src, _, _, _, _, true) = interaction, src == index {
                isDraggingThis = true
            } else {
                isDraggingThis = false
            }
            drawBlock(
                ctx: ctx,
                rect: rect,
                block: block,
                index: index,
                isSelected: isSelected,
                isDraggingSource: isDraggingThis,
                isHoverResize: hoverResizeIndex == index,
                scale: scale
            )
        }
    }

    private func drawBlock(ctx: CGContext, rect: CGRect, block: ArrangeTimelineModel.BlockInfo,
                           index: Int, isSelected: Bool, isDraggingSource: Bool,
                           isHoverResize: Bool, scale: CGFloat) {
        let color = SK.padNSColor(block.pattern.colorIndex)
        let repeats = max(block.section.repeats, 1)
        let repeatW = rect.width / CGFloat(repeats)
        let headerH: CGFloat = 26
        let path = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)

        ctx.saveGState()
        if isDraggingSource { ctx.setAlpha(0.45) }

        // Block base & clip
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()

        // First repeat body vs ghost repeats body
        let firstRect = CGRect(x: rect.minX, y: rect.minY, width: repeatW, height: rect.height)
        ctx.setFillColor(color.withAlphaComponent(isSelected ? 0.22 : 0.16).cgColor)
        ctx.fill(firstRect)

        if repeats > 1 {
            let ghostRect = CGRect(x: rect.minX + repeatW, y: rect.minY, width: rect.width - repeatW, height: rect.height)
            ctx.setFillColor(color.withAlphaComponent(isSelected ? 0.12 : 0.085).cgColor)
            ctx.fill(ghostRect)
        }

        // Top header band
        ctx.setFillColor(color.withAlphaComponent(isSelected ? 0.42 : 0.30).cgColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: repeatW, height: headerH))
        if repeats > 1 {
            ctx.setFillColor(color.withAlphaComponent(isSelected ? 0.24 : 0.17).cgColor)
            ctx.fill(CGRect(x: rect.minX + repeatW, y: rect.minY, width: rect.width - repeatW, height: headerH))
        }

        // Bright top lip in pattern color
        ctx.setFillColor(color.withAlphaComponent(0.95).cgColor)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 3))

        // Ghost division lines & miniature note map for each repeat
        let noteAreaTop = rect.minY + headerH + 6
        let noteAreaH = max(rect.height - headerH - 14, 16)
        let patternLength = Double(max(block.pattern.lengthTicks, 1))
        let usedPads = Array(Set(block.pattern.events.map(\.pad))).sorted()
        let rowCount = max(usedPads.count, 1)
        let padRowIndex = Dictionary(uniqueKeysWithValues: usedPads.enumerated().map { ($1, $0) })
        let noteH = min(max(floor(noteAreaH / CGFloat(rowCount)) - 2, 2), 6)

        for rep in 0..<repeats {
            let repX = rect.minX + CGFloat(rep) * repeatW
            let isGhost = rep > 0

            if isGhost {
                let divX = repX.pixelAligned(scale: scale)
                ctx.saveGState()
                ctx.setStrokeColor(NSColor(hex: 0xEFEAE1).withAlphaComponent(0.22).cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: CGPoint(x: divX + 0.5, y: rect.minY + 4))
                ctx.addLine(to: CGPoint(x: divX + 0.5, y: rect.maxY - 4))
                ctx.strokePath()
                ctx.restoreGState()

                if repeatW >= 32 {
                    let repLabel = NSAttributedString(string: "×\(rep + 1)", attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                        .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.38),
                    ])
                    repLabel.draw(at: NSPoint(x: repX + 6, y: rect.minY + 7))
                }
            }

            // Miniature notes for this repeat
            for event in block.pattern.events {
                let row = padRowIndex[event.pad] ?? 0
                let isMutedPad = block.section.mutedPads.contains(event.pad)
                let nx = (repX + 3 + CGFloat(Double(event.tick) / patternLength) * max(repeatW - 6, 4)).pixelAligned(scale: scale)
                let nw = max(CGFloat(Double(max(event.duration, 180)) / patternLength) * max(repeatW - 6, 4), 3)
                let ny = (noteAreaTop + (CGFloat(row) + 0.5) / CGFloat(rowCount) * noteAreaH - noteH * 0.5).pixelAligned(scale: scale)
                let noteColor = SK.padNSColor(block.padColors[safe: event.pad] ?? block.pattern.colorIndex)
                let baseAlpha: CGFloat = isMutedPad ? 0.16 : (isGhost ? 0.48 : 0.90)
                ctx.setFillColor(noteColor.withAlphaComponent(baseAlpha).cgColor)
                ctx.fill(CGRect(x: nx, y: ny, width: min(nw, repX + repeatW - nx - 2), height: noteH))
            }
        }

        // Header text (name, repeat badge, mute badge)
        let titleText = repeats > 1 ? "\(block.pattern.name)  ×\(repeats)" : block.pattern.name
        let titlePara = NSMutableParagraphStyle()
        titlePara.lineBreakMode = .byTruncatingTail
        let titleAttr = NSAttributedString(string: titleText, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor(hex: 0xF3EBDC),
            .paragraphStyle: titlePara,
        ])
        titleAttr.draw(in: CGRect(x: rect.minX + 8, y: rect.minY + 6, width: max(rect.width - 16, 12), height: 16))

        if !block.section.mutedPads.isEmpty, rect.width >= 76 {
            let muteText = String(localized: "静音 \(block.section.mutedPads.count)")
            let muteAttr = NSAttributedString(string: muteText, attributes: [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor(hex: 0xEC4949),
            ])
            let mSize = muteAttr.size()
            let badgeRect = CGRect(x: rect.maxX - mSize.width - 14, y: rect.minY + 5, width: mSize.width + 8, height: 16)
            ctx.setFillColor(NSColor(hex: 0x141211).withAlphaComponent(0.75).cgColor)
            ctx.addPath(CGPath(roundedRect: badgeRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
            ctx.fillPath()
            muteAttr.draw(at: NSPoint(x: badgeRect.minX + 4, y: badgeRect.minY + 1))
        }

        // Right-edge resize grip indicator
        if isHoverResize || isSelected {
            let gripX = (rect.maxX - 5).pixelAligned(scale: scale)
            let gripY = (rect.midY - 10).pixelAligned(scale: scale)
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(isHoverResize ? 0.85 : 0.35).cgColor)
            ctx.fill(CGRect(x: gripX, y: gripY, width: 2, height: 20))
        }

        ctx.restoreGState()

        // Outer border
        ctx.setStrokeColor((isSelected ? NSColor(hex: 0xF3EBDC) : NSColor.black.withAlphaComponent(0.75)).cgColor)
        ctx.setLineWidth(isSelected ? 1.5 : 1)
        ctx.addPath(path)
        ctx.strokePath()

        ctx.restoreGState()
    }

    // MARK: - Accessibility

    override func isAccessibilityElement() -> Bool { false }

    override func accessibilityChildren() -> [Any]? {
        if let cachedBlockElements { return cachedBlockElements }
        guard let model else { return [] }
        let items: [NSAccessibilityElement] = model.blocks.enumerated().map { index, block in
            let rect = rectForBlock(block)
            let label = String(localized: "第 \(index + 1) 段，节奏型 \(block.pattern.name)，重复 \(block.section.repeats) 次，共 \(block.totalBars) 小节")
            return ArrangeBlockAccessibilityElement(
                parent: self,
                frameInParent: rect,
                label: label,
                isSelected: model.selectedSectionID == block.section.id,
                onSelect: { [weak self] in
                    self?.onSelectSection?(block.section.id)
                    self?.session.engine.locate(section: index)
                }
            )
        }
        cachedBlockElements = items
        return items
    }
}

private final class ArrangeBlockAccessibilityElement: NSAccessibilityElement {
    private weak var parentView: NSView?
    private let frameInParent: CGRect
    private let onSelect: () -> Void

    init(parent: NSView, frameInParent: CGRect, label: String, isSelected: Bool, onSelect: @escaping () -> Void) {
        self.parentView = parent
        self.frameInParent = frameInParent
        self.onSelect = onSelect
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityParent(parent)
        setAccessibilityLabel(label)
        setAccessibilitySelected(isSelected)
    }

    override func accessibilityFrame() -> NSRect {
        guard let parentView, let window = parentView.window else { return .zero }
        let inWindow = parentView.convert(frameInParent, to: nil)
        return window.convertToScreen(inWindow)
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect()
        return true
    }
}
