import AppKit
import SwiftUI

// MARK: - Style

struct LyricsStyle: Equatable {
    var fontSize: CGFloat
    var translationSize: CGFloat
    /// Gap between consecutive lyric lines.
    var lineSpacing: CGFloat
    var textColor: NSColor = .white
    /// Opacity of the line right after the active one; later lines fall off to `distantOpacity`.
    var upcomingOpacity: Float = 0.46
    var distantOpacity: Float = 0.22
    /// Where the active line rests, as a fraction of the viewport height.
    var anchor: CGFloat = 0.42
    var horizontalInset: CGFloat = 0
    /// Height of the top and bottom fades, as a fraction of the viewport height.
    var edgeFade: CGFloat = 0.16
}

// MARK: - SwiftUI entry point

/// Time-synced lyrics shared by the now-playing page, the side panel and the
/// full-screen stage.
struct SyncedLyricsView: View {
    let style: LyricsStyle

    @Environment(PlayerService.self) private var player
    @Environment(SettingsManager.self) private var settings
    @State private var isWindowVisible = true
    @State private var lyricToken: UUID?

    var body: some View {
        LyricsStage(
            trackID: player.currentTrack?.id,
            lines: player.lyrics?.lines ?? [],
            activeIndex: player.activeLyricIndex,
            showsTranslation: settings.showLyricsTranslation,
            style: style,
            onSelect: { player.seek(to: $0.time) }
        )
        .onWindowVisibilityChange { visible in
            isWindowVisible = visible
        }
        .onAppear { syncObservation() }
        .onChange(of: isWindowVisible) { syncObservation() }
        .onDisappear {
            if let token = lyricToken {
                player.endLyricObservation(token)
                lyricToken = nil
            }
        }
    }

    private func syncObservation() {
        if isWindowVisible {
            if lyricToken == nil {
                lyricToken = player.beginLyricObservation()
            }
        } else if let token = lyricToken {
            player.endLyricObservation(token)
            lyricToken = nil
        }
    }
}

private struct LyricsStage: NSViewRepresentable {
    let trackID: Int?
    let lines: [LyricLine]
    let activeIndex: Int?
    let showsTranslation: Bool
    let style: LyricsStyle
    let onSelect: (LyricLine) -> Void

    func makeNSView(context: Context) -> LyricsStageView {
        let view = LyricsStageView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: LyricsStageView, context: Context) {
        apply(to: view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LyricsStageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 400))
    }

    private func apply(to view: LyricsStageView) {
        view.onSelect = onSelect
        view.setContent(trackID: trackID, lines: lines, showsTranslation: showsTranslation, style: style)
        view.setActiveIndex(activeIndex)
    }
}

// MARK: - Stage

/// Lays out and rasterizes every lyric line once, then only ever moves and fades
/// those bitmaps.
///
/// Following a new line sets the real scroll offset immediately and gives each
/// row an additive spring that starts at the old position. The motion therefore
/// runs in the render server at the display's full refresh rate even while the
/// main thread is busy, and interrupted springs blend instead of jumping.
/// Emphasis is opacity only: animating font size re-wraps text every frame, and
/// scaling a cached bitmap softens it on non-Retina displays.
final class LyricsStageView: NSView {
    var onSelect: ((LyricLine) -> Void)?

    private let scrollView = LyricsScrollView()
    private let document = LyricsDocumentView()
    private let rowContainer = CALayer()
    private let fade = CAGradientLayer()

    private var trackID: Int?
    private var sourceLines: [LyricLine] = []
    /// Lines that get a row. Blank lines between verses are dropped unless the
    /// break is long enough to deserve its own "♪".
    private var lines: [LyricLine] = []
    /// For each source line, the row that stays active while it plays.
    private var rowForSourceLine: [Int?] = []
    private static let instrumentalBreak: TimeInterval = 6
    private var showsTranslation = true
    private var style = LyricsStyle(fontSize: 20, translationSize: 14, lineSpacing: 20)
    private var rows: [LyricRowLayer] = []

    private var activeIndex: Int?
    private var hoveredIndex: Int?
    private var laidOutSize: CGSize = .zero
    private var needsMeasure = true

    /// True while the listener scrolls through the lyrics by hand.
    private var isBrowsing = false
    private var lastManualScroll: CFTimeInterval = 0
    private var resumeScheduled = false
    private let resumeDelay: CFTimeInterval = 3

    private var boundsObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.mask = fade
        fade.colors = [NSColor.clear, .black, .black, .clear].map(\.cgColor)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = document
        scrollView.onManualScroll = { [weak self] in self?.manualScrollDidOccur() }
        addSubview(scrollView)

        document.wantsLayer = true
        document.layer?.addSublayer(rowContainer)
        document.onHover = { [weak self] in self?.setHovered(at: $0) }
        document.onClick = { [weak self] in self?.selectRow(at: $0) }
        document.lyricElements = { [weak self] in self?.lyricElements() ?? [] }

        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.prepareRowsNearViewport() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
    }

    // MARK: Content

    func setContent(trackID: Int?, lines: [LyricLine], showsTranslation: Bool, style: LyricsStyle) {
        let trackChanged = trackID != self.trackID
        let linesChanged = trackChanged || lines != sourceLines
        guard linesChanged || showsTranslation != self.showsTranslation || style != self.style else { return }
        self.trackID = trackID
        sourceLines = lines
        self.showsTranslation = showsTranslation
        self.style = style
        if linesChanged {
            activeIndex = nil
            hoveredIndex = nil
            isBrowsing = false
            assignRows()
        }
        rebuildRows()
        if trackChanged, window != nil { fadeInRows() }
    }

    private func assignRows() {
        lines = []
        rowForSourceLine = []
        for (index, line) in sourceLines.enumerated() {
            let next = index + 1 < sourceLines.count ? sourceLines[index + 1].time : .infinity
            let isShortBreak = line.text.isEmpty && next - line.time < Self.instrumentalBreak
            // Trailing blanks mark the end of the song, not another verse.
            let isTrailing = line.text.isEmpty && next == .infinity
            if !isShortBreak, !isTrailing { lines.append(line) }
            rowForSourceLine.append(lines.isEmpty ? nil : lines.count - 1)
        }
    }

    private func rebuildRows() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rows.forEach { $0.removeFromSuperlayer() }
        rows = lines.enumerated().map { index, line in
            let row = LyricRowLayer()
            row.text = attributedText(for: line)
            row.contentsScale = backingScale
            row.opacity = emphasis(for: index)
            rowContainer.addSublayer(row)
            return row
        }
        CATransaction.commit()
        needsMeasure = true
        needsLayout = true
    }

    private func attributedText(for line: LyricLine) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineBreakStrategy = [.pushOut, .hangulWordPriority]
        paragraph.lineSpacing = style.fontSize * 0.10

        let text = NSMutableAttributedString(string: line.text.isEmpty ? "♪" : line.text, attributes: [
            .font: NSFont.systemFont(ofSize: style.fontSize, weight: .bold),
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraph,
        ])
        if showsTranslation, let translation = line.translation, !translation.isEmpty {
            let secondary = NSMutableParagraphStyle()
            secondary.lineBreakMode = .byWordWrapping
            secondary.lineBreakStrategy = [.pushOut, .hangulWordPriority]
            secondary.paragraphSpacingBefore = style.fontSize * 0.20
            text.append(NSAttributedString(string: "\n" + translation, attributes: [
                .font: NSFont.systemFont(ofSize: style.translationSize, weight: .medium),
                .foregroundColor: Self.dimmed(style.textColor),
                .paragraphStyle: secondary,
            ]))
        }
        return text
    }

    /// `withAlphaComponent` freezes a semantic color to the appearance it is called
    /// under, so it has to be re-evaluated for whichever appearance is drawing.
    private static func dimmed(_ color: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            var result = color
            appearance.performAsCurrentDrawingAppearance { result = color.withAlphaComponent(0.72) }
            return result
        }
    }

    private func fadeInRows() {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = 0.45
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        rowContainer.add(animation, forKey: "appear")
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        guard bounds.width > 1, bounds.height > 1 else { return }
        guard needsMeasure || laidOutSize != bounds.size else { return }
        let widthChanged = laidOutSize.width != bounds.width
        laidOutSize = bounds.size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollView.frame = bounds
        fade.frame = bounds
        fade.locations = [0, style.edgeFade, 1 - style.edgeFade, 1].map { NSNumber(value: Double($0)) }

        let rowWidth = max(bounds.width - style.horizontalInset * 2, 40)
        if needsMeasure || widthChanged {
            for row in rows { row.measure(width: rowWidth) }
        }
        needsMeasure = false

        // Enough lead-in and lead-out for the first and last line to reach the anchor.
        var y = round(bounds.height * style.anchor - (rows.first?.bounds.height ?? 0) / 2)
        for row in rows {
            row.frame = CGRect(x: style.horizontalInset, y: y, width: rowWidth, height: row.bounds.height)
            y += row.bounds.height + style.lineSpacing
        }
        let tail = bounds.height * (1 - style.anchor) - (rows.last?.bounds.height ?? 0) / 2 - style.lineSpacing
        document.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(y + tail, bounds.height))
        rowContainer.frame = document.bounds
        // Rows are laid out top-down regardless of how AppKit orients the backing layer.
        rowContainer.isGeometryFlipped = !(document.layer?.contentsAreFlipped() ?? false)
        CATransaction.commit()

        if !isBrowsing { follow(animated: false) }
        prepareRowsNearViewport()
    }

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshBackingScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshBackingScale()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        discardBitmaps()
    }

    private func refreshBackingScale() {
        guard rows.contains(where: { $0.contentsScale != backingScale }) else { return }
        rows.forEach { $0.contentsScale = backingScale }
        discardBitmaps()
    }

    private func discardBitmaps() {
        rows.forEach { $0.contents = nil }
        prepareRowsNearViewport()
    }

    /// Rasterizes rows just before they can become visible and releases far ones,
    /// so a long song at full-screen size never holds a bitmap for every line.
    private func prepareRowsNearViewport() {
        guard !rows.isEmpty, window != nil else { return }
        let viewport = scrollView.contentView.bounds
        let near = viewport.insetBy(dx: 0, dy: -viewport.height * 0.6)
        let far = viewport.insetBy(dx: 0, dy: -viewport.height * 2.2)
        for row in rows {
            if row.contents == nil {
                if row.frame.intersects(near) {
                    row.appearance = effectiveAppearance
                    row.setNeedsDisplay()
                    row.displayIfNeeded()
                }
            } else if !row.frame.intersects(far) {
                row.contents = nil
            }
        }
    }

    // MARK: Following playback

    func setActiveIndex(_ index: Int?) {
        let index = index.flatMap { rowForSourceLine.indices.contains($0) ? rowForSourceLine[$0] : nil }
        guard index != activeIndex else { return }
        let isFirst = activeIndex == nil
        activeIndex = index
        updateEmphasis(animated: window != nil)
        guard !isBrowsing, !needsMeasure else { return }
        follow(animated: !isFirst || index == 0)
    }

    private func restingOffset() -> CGFloat {
        guard !rows.isEmpty else { return 0 }
        let row = rows[activeIndex ?? 0]
        let offset = row.frame.midY - bounds.height * style.anchor
        let limit = max(document.frame.height - bounds.height, 0)
        let scale = backingScale
        return (min(max(offset, 0), limit) * scale).rounded() / scale
    }

    private func follow(animated: Bool) {
        let clip = scrollView.contentView
        let start = clip.bounds.origin.y
        let target = restingOffset()
        let delta = target - start
        guard abs(delta) > 0.25 else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        clip.scroll(to: NSPoint(x: 0, y: target))
        scrollView.reflectScrolledClipView(clip)
        prepareRowsNearViewport()
        if animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            if abs(delta) > bounds.height * 1.2 {
                // Seeking across the song: a short settle reads better than a long sweep.
                fadeInRows()
                springRows(from: delta > 0 ? bounds.height * 0.12 : -bounds.height * 0.12,
                           oldOffset: target, newOffset: target)
            } else {
                springRows(from: delta, oldOffset: start, newOffset: target)
            }
        }
        CATransaction.commit()
    }

    private func springRows(from delta: CGFloat, oldOffset: CGFloat, newOffset: CGFloat) {
        // Quick lyrics get a tighter spring so motion settles before the next line.
        let gap = secondsUntilNextLine()
        let duration = min(max(gap * 0.85, 0.38), 0.78)
        let stagger = gap > 1.0 && delta > 0 ? 0.026 : 0
        let touched = CGRect(x: 0, y: min(oldOffset, newOffset) - bounds.height * 0.15, width: bounds.width,
                             height: bounds.height * 1.3 + abs(newOffset - oldOffset))
        let now = CACurrentMediaTime()
        let lead = max((activeIndex ?? 0) - 1, 0)

        for (index, row) in rows.enumerated() where row.frame.intersects(touched) {
            let spring = CASpringAnimation(perceptualDuration: duration, bounce: 0)
            spring.keyPath = "transform.translation.y"
            spring.isAdditive = true
            spring.fromValue = delta
            spring.toValue = 0
            spring.duration = spring.settlingDuration
            spring.fillMode = .backwards
            spring.beginTime = row.convertTime(now, from: nil) + Double(min(max(index - lead, 0), 9)) * stagger
            spring.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            row.add(spring, forKey: nil)
        }
    }

    private func secondsUntilNextLine() -> Double {
        guard let activeIndex, lines.indices.contains(activeIndex + 1) else { return 2 }
        return max(lines[activeIndex + 1].time - lines[activeIndex].time, 0)
    }

    // MARK: Emphasis

    private func emphasis(for index: Int) -> Float {
        if index == activeIndex { return 1 }
        if index == hoveredIndex { return 0.85 }
        if isBrowsing { return max(style.upcomingOpacity, 0.6) }
        guard let activeIndex else { return style.upcomingOpacity }
        let distance = index - activeIndex
        if distance < 0 { return style.distantOpacity }
        return max(style.upcomingOpacity - Float(distance - 1) * 0.06, style.distantOpacity)
    }

    private func updateEmphasis(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, row) in rows.enumerated() {
            let target = emphasis(for: index)
            guard row.opacity != target else { continue }
            if animated, row.contents != nil {
                let change = CABasicAnimation(keyPath: "opacity")
                change.fromValue = row.presentation()?.opacity ?? row.opacity
                change.toValue = target
                change.duration = target == 1 ? 0.32 : 0.5
                change.timingFunction = CAMediaTimingFunction(name: .easeOut)
                row.add(change, forKey: "emphasis")
            }
            row.opacity = target
        }
        CATransaction.commit()
    }

    // MARK: Manual scrolling & selection

    private func manualScrollDidOccur() {
        lastManualScroll = CACurrentMediaTime()
        if !isBrowsing {
            isBrowsing = true
            updateEmphasis(animated: true)
        }
        scheduleResume(after: resumeDelay)
    }

    private func scheduleResume(after delay: CFTimeInterval) {
        guard !resumeScheduled else { return }
        resumeScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.resumeScheduled = false
            guard self.isBrowsing else { return }
            let remaining = self.resumeDelay - (CACurrentMediaTime() - self.lastManualScroll)
            if remaining > 0.05 {
                self.scheduleResume(after: remaining)
            } else {
                self.resumeFollowing()
            }
        }
    }

    private func resumeFollowing() {
        isBrowsing = false
        updateEmphasis(animated: true)
        follow(animated: true)
    }

    private func rowIndex(at point: NSPoint) -> Int? {
        rows.firstIndex { $0.frame.insetBy(dx: 0, dy: -style.lineSpacing / 2).contains(point) }
    }

    private func setHovered(at point: NSPoint?) {
        let index = point.flatMap(rowIndex(at:))
        guard index != hoveredIndex else { return }
        hoveredIndex = index
        updateEmphasis(animated: true)
    }

    private func selectRow(at point: NSPoint) {
        guard let index = rowIndex(at: point), lines.indices.contains(index) else { return }
        select(index)
    }

    private func select(_ index: Int) {
        let wasBrowsing = isBrowsing
        isBrowsing = false
        onSelect?(lines[index])
        // Selecting the line that is already active produces no index change to follow.
        if wasBrowsing { resumeFollowing() }
    }

    private func lyricElements() -> [Any] {
        rows.indices.map { index in
            let element = LyricAccessibilityElement()
            element.setAccessibilityParent(document)
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(rows[index].text?.string)
            element.setAccessibilitySelected(index == activeIndex)
            element.setAccessibilityFrameInParentSpace(rows[index].frame)
            element.onPress = { [weak self] in self?.select(index) }
            return element
        }
    }
}

// MARK: - Row

private final class LyricRowLayer: CALayer {
    var text: NSAttributedString?
    var appearance: NSAppearance?

    private static let drawingOptions: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    func measure(width: CGFloat) {
        let size = text?.boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude), options: Self.drawingOptions
        ).size ?? .zero
        let height = ceil(size.height)
        if bounds.size != CGSize(width: width, height: height) {
            bounds.size = CGSize(width: width, height: height)
            contents = nil
        }
    }

    override func draw(in context: CGContext) {
        guard let text else { return }
        let draw = {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            if !self.contentsAreFlipped() {
                context.translateBy(x: 0, y: self.bounds.height)
                context.scaleBy(x: 1, y: -1)
            }
            text.draw(with: self.bounds, options: Self.drawingOptions)
            NSGraphicsContext.restoreGraphicsState()
        }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance(draw)
        } else {
            draw()
        }
    }
}

// MARK: - AppKit plumbing

private final class LyricsScrollView: NSScrollView {
    var onManualScroll: (() -> Void)?
    private var liveScrollObserver: NSObjectProtocol?

    // Overriding `scrollWheel` would otherwise opt out of responsive scrolling.
    override class var isCompatibleWithResponsiveScrolling: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        liveScrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.didLiveScrollNotification, object: self, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onManualScroll?() }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let liveScrollObserver { NotificationCenter.default.removeObserver(liveScrollObserver) }
    }

    override func scrollWheel(with event: NSEvent) {
        onManualScroll?()
        super.scrollWheel(with: event)
    }
}

private final class LyricsDocumentView: NSView {
    var onHover: ((NSPoint?) -> Void)?
    var onClick: ((NSPoint) -> Void)?
    var lyricElements: (() -> [Any])?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
    }

    // Claim the press so the matching mouse-up arrives here.
    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if visibleRect.contains(point) { onClick?(point) }
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { lyricElements?() }
}

private final class LyricAccessibilityElement: NSAccessibilityElement {
    var onPress: (() -> Void)?

    override func accessibilityPerformPress() -> Bool {
        onPress?()
        return onPress != nil
    }
}
