import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// What the selected pad plays and where it came from. Defaults to zooming onto the
/// pad's active slice region, supports scroll/pinch zoom and panning, and drags start/end edges.
struct PadSampleStrip: View {
    let session: SamplerSession

    @State private var waveform: WaveformPyramid?
    @State private var loadedID: UUID?
    @State private var visibleRange: Range<Double> = 0..<1

    static let height: CGFloat = 64

    var body: some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let asset = settings.assetID.flatMap(session.library.asset)
        let isShowingFull = asset.map { isFullAssetView(visibleRange, totalFrames: $0.frameCount) } ?? true

        HStack(spacing: 10) {
            cover(asset)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(caption(asset))
                        .font(SK.caption)
                        .foregroundStyle(SK.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let asset {
                        HStack(spacing: 2) {
                            stripMiniButton(systemName: "minus", help: "缩小波形（或滚轮向下）") {
                                zoom(by: 1.65, totalFrames: asset.frameCount)
                            }
                            .disabled(isShowingFull)

                            stripMiniButton(systemName: "plus", help: "放大波形（或滚轮向上）") {
                                zoom(by: 1.0 / 1.65, totalFrames: asset.frameCount)
                            }
                            .disabled(visibleRange.upperBound - visibleRange.lowerBound <= minSpan(for: asset.frameCount) + 1)

                            stripMiniButton(
                                systemName: isShowingFull ? "viewfinder" : "arrow.up.left.and.arrow.down.right",
                                help: isShowingFull ? "聚焦当前切片范围（也可双击波形切换）" : "显示完整采样波形（也可双击波形切换）",
                                isOn: !isShowingFull
                            ) {
                                if isShowingFull {
                                    visibleRange = Self.focusedRange(for: settings, asset: asset)
                                } else {
                                    visibleRange = 0..<Double(max(asset.frameCount, 1))
                                }
                            }
                        }
                    }
                }
                .frame(height: 15)

                PadStripCanvasView(
                    session: session,
                    pad: pad,
                    asset: asset,
                    waveform: loadedID == asset?.id ? waveform : nil,
                    startFrame: settings.startFrame,
                    endFrame: settings.endFrame,
                    color: SK.padNSColor(settings.colorIndex),
                    isReversed: settings.reverse,
                    visibleRange: $visibleRange
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .skScreen(radius: 5)
            }
        }
        .frame(height: Self.height)
        .task(id: asset?.id) {
            guard let asset else {
                waveform = nil
                loadedID = nil
                visibleRange = 0..<1
                return
            }
            visibleRange = Self.focusedRange(for: session.project.pads[session.selectedPad], asset: asset)
            let id = asset.id
            let loaded = try? await session.library.waveform(for: id)
            guard !Task.isCancelled else { return }
            waveform = loaded
            loadedID = id
        }
        .onChange(of: pad) { _, newPad in
            let nextSettings = session.project.pads[newPad]
            if let nextAsset = nextSettings.assetID.flatMap(session.library.asset) {
                visibleRange = Self.focusedRange(for: nextSettings, asset: nextAsset)
            } else {
                visibleRange = 0..<1
            }
        }
    }

    private func stripMiniButton(systemName: String, help: LocalizedStringKey, isOn: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(isOn ? SK.ivory : SK.inkSecondary)
                .frame(width: 16, height: 15)
                .background {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(isOn ? SK.amber.opacity(0.28) : SK.well)
                        .overlay {
                            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                                .strokeBorder(isOn ? SK.amber.opacity(0.85) : SK.hairline, lineWidth: isOn ? 1 : 0.75)
                        }
                }
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func caption(_ asset: SampleAsset?) -> String {
        guard let source = asset?.source else { return String(localized: "拖入采样或音频文件") }
        return source.artist.isEmpty ? source.title : "\(source.title) · \(source.artist)"
    }

    private func minSpan(for frameCount: Int) -> Double {
        min(60, Double(max(frameCount, 1)))
    }

    private func isFullAssetView(_ range: Range<Double>, totalFrames: Int) -> Bool {
        let total = Double(max(totalFrames, 1))
        return (range.upperBound - range.lowerBound) >= total - 1
    }

    private func zoom(by factor: Double, totalFrames: Int) {
        visibleRange = Self.zoomed(from: visibleRange, factor: factor, anchor: 0.5, totalFrames: totalFrames)
    }

    static func focusedRange(for settings: PadSettings, asset: SampleAsset) -> Range<Double> {
        let total = Double(max(asset.frameCount, 1))
        let lo = Double(min(max(settings.startFrame, 0), asset.frameCount))
        let hi = Double(min(max(settings.endFrame, settings.startFrame + 1), asset.frameCount))
        let span = max(hi - lo, min(total, 60))
        if span >= total * 0.92 { return 0..<total }
        let margin = max(span * 0.14, 16)
        let lower = max(0, lo - margin)
        let upper = min(total, hi + margin)
        return clamped(lower..<upper, totalFrames: asset.frameCount)
    }

    static func clamped(_ range: Range<Double>, totalFrames: Int) -> Range<Double> {
        let total = Double(max(totalFrames, 1))
        let minSpan = min(60.0, total)
        let span = min(max(range.upperBound - range.lowerBound, minSpan), total)
        var lower = range.lowerBound
        if lower < 0 { lower = 0 }
        if lower + span > total { lower = max(total - span, 0) }
        return lower..<(lower + span)
    }

    static func zoomed(from current: Range<Double>, factor: Double, anchor: Double, totalFrames: Int) -> Range<Double> {
        let total = Double(max(totalFrames, 1))
        let minSpan = min(60.0, total)
        let u = min(max(anchor, 0), 1)
        let oldSpan = max(current.upperBound - current.lowerBound, 1)
        let anchorFrame = current.lowerBound + u * oldSpan
        let newSpan = min(max(oldSpan * factor, minSpan), total)
        let newLower = anchorFrame - u * newSpan
        return clamped(newLower..<(newLower + newSpan), totalFrames: totalFrames)
    }

    @ViewBuilder
    private func cover(_ asset: SampleAsset?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Group {
            if let asset, let url = session.library.coverURL(for: asset.source), let image = SKThumbnail.image(url, side: 128) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: asset == nil ? "square.dashed" : "waveform")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(SK.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SK.well)
            }
        }
        .frame(width: Self.height, height: Self.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .accessibilityHidden(true)
    }
}

// MARK: - Zoomable / Pannable AppKit Mini-Waveform Canvas

private struct PadStripCanvasView: NSViewRepresentable {
    let session: SamplerSession
    let pad: Int
    let asset: SampleAsset?
    let waveform: WaveformPyramid?
    let startFrame: Int
    let endFrame: Int
    let color: NSColor
    let isReversed: Bool
    @Binding var visibleRange: Range<Double>

    func makeNSView(context: Context) -> PadStripCanvasNSView {
        let view = PadStripCanvasNSView(session: session)
        view.onVisibleChange = { next in
            if abs(visibleRange.lowerBound - next.lowerBound) > 1e-4
                || abs(visibleRange.upperBound - next.upperBound) > 1e-4 {
                visibleRange = next
            }
        }
        return view
    }

    func updateNSView(_ view: PadStripCanvasNSView, context: Context) {
        view.onVisibleChange = { next in
            if abs(visibleRange.lowerBound - next.lowerBound) > 1e-4
                || abs(visibleRange.upperBound - next.upperBound) > 1e-4 {
                visibleRange = next
            }
        }
        view.apply(pad: pad, asset: asset, waveform: waveform,
                   startFrame: startFrame, endFrame: endFrame,
                   color: color, isReversed: isReversed, visible: visibleRange)
    }
}

@MainActor
private final class PadStripCanvasNSView: NSView {
    private let session: SamplerSession
    var onVisibleChange: ((Range<Double>) -> Void)?

    private var pad = 0
    private var asset: SampleAsset?
    private var waveform: WaveformPyramid?
    private var startFrame = 0
    private var endFrame = 0
    private var padColor: NSColor = SK.padNSColor(0)
    private var isReversed = false
    private var visible: Range<Double> = 0..<1

    private let playheadLayer = CALayer()
    private var driver: DisplayLinkDriver?
    private var hitToken: UUID?
    private var trackingArea: NSTrackingArea?

    private enum DragMode {
        case none
        case startHandle(initialFrame: Double, startX: CGFloat)
        case endHandle(initialFrame: Double, startX: CGFloat)
        case panning(initialLower: Double, span: Double, startX: CGFloat)
    }
    private var dragMode: DragMode = .none

    init(session: SamplerSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        playheadLayer.backgroundColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.shadowColor = NSColor(hex: 0xEC4949).cgColor
        playheadLayer.shadowOpacity = 0.85
        playheadLayer.shadowRadius = 3
        playheadLayer.shadowOffset = .zero
        playheadLayer.isHidden = true
        layer?.addSublayer(playheadLayer)

        driver = DisplayLinkDriver { [weak self] in
            self?.updatePlayhead()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            subscribeHits()
            driver?.attach(to: self)
            updatePlayhead()
        } else {
            unsubscribeHits()
            driver?.detach()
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

    private func subscribeHits() {
        guard hitToken == nil else { return }
        hitToken = session.onHit { [weak self] hit in
            guard let self, hit.pad == self.pad, !hit.isRelease else { return }
            self.driver?.setRunning(true)
            self.updatePlayhead()
        }
    }

    private func unsubscribeHits() {
        if let hitToken {
            session.removeHitHandler(hitToken)
            self.hitToken = nil
        }
    }

    func apply(pad: Int, asset: SampleAsset?, waveform: WaveformPyramid?,
               startFrame: Int, endFrame: Int, color: NSColor, isReversed: Bool,
               visible: Range<Double>) {
        let changed = self.pad != pad
            || self.asset?.id != asset?.id
            || self.waveform !== waveform
            || self.startFrame != startFrame
            || self.endFrame != endFrame
            || self.padColor != color
            || self.isReversed != isReversed
            || abs(self.visible.lowerBound - visible.lowerBound) > 1e-4
            || abs(self.visible.upperBound - visible.upperBound) > 1e-4
        self.pad = pad
        self.asset = asset
        self.waveform = waveform
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.padColor = color
        self.isReversed = isReversed
        self.visible = visible
        if changed {
            needsDisplay = true
            updatePlayhead()
        }
    }

    private func frameToX(_ frame: Double) -> CGFloat {
        let span = max(visible.upperBound - visible.lowerBound, 1)
        return CGFloat((frame - visible.lowerBound) / span) * bounds.width
    }

    private func updatePlayhead() {
        guard let asset, asset.frameCount > 0, bounds.width > 1 else {
            hidePlayhead()
            driver?.setRunning(false)
            return
        }
        var status = session.engine.status()
        let pos: Float = withUnsafeBytes(of: &status.padPlayhead) {
            let buf = $0.bindMemory(to: Float.self)
            return buf.indices.contains(pad) ? buf[pad] : -1
        }
        guard pos >= 0 else {
            hidePlayhead()
            driver?.setRunning(false)
            return
        }
        let settings = session.project.pads[pad]
        let s = Double(settings.startFrame)
        let e = Double(max(settings.endFrame, settings.startFrame + 1))
        // C++ kernel already reports padPlayhead in physical sample position (1 -> 0 when reversed).
        let frame = s + (e - s) * Double(pos)
        let scale = max(window?.backingScaleFactor ?? 1, 1)
        let x = (frameToX(frame) * scale).rounded() / scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if x >= -2 && x <= bounds.width + 2 {
            playheadLayer.isHidden = false
            playheadLayer.frame = CGRect(x: x, y: 0, width: max(1 / scale, 1.5), height: bounds.height)
        } else {
            playheadLayer.isHidden = true
        }
        CATransaction.commit()
        driver?.setRunning(true)
    }

    private func hidePlayhead() {
        guard !playheadLayer.isHidden else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playheadLayer.isHidden = true
        CATransaction.commit()
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext,
              let waveform, waveform.buffer.frameCount > 0, bounds.width > 1 else { return }
        let scale = max(window?.backingScaleFactor ?? 1, 1)
        let onePx = 1 / scale
        let snap: (CGFloat) -> CGFloat = { ($0 * scale).rounded() / scale }

        let total = Double(waveform.buffer.frameCount)
        let vis = PadSampleStrip.clamped(visible, totalFrames: waveform.buffer.frameCount)
        let span = max(vis.upperBound - vis.lowerBound, 1)
        let count = max(Int((bounds.width * scale).rounded()), 1)
        let bins = waveform.bins(in: vis, count: count)
        let peak = max(bins.map { max(abs($0.min), abs($0.max)) }.max() ?? 0, 0.02)
        let midY = bounds.height * 0.5
        let ampScale = (midY - 3) / CGFloat(peak)

        let startF = Double(startFrame)
        let endF = Double(max(endFrame, startFrame))

        // Subtle wash inside active slice region
        let sx = frameToX(startF)
        let ex = frameToX(endF)
        let regionLeft = min(max(sx, 0), bounds.width)
        let regionRight = min(max(ex, 0), bounds.width)
        if regionRight > regionLeft {
            ctx.setFillColor(padColor.withAlphaComponent(0.10).cgColor)
            ctx.fill(CGRect(x: regionLeft, y: 0, width: regionRight - regionLeft, height: bounds.height))
        }

        // Waveform columns: lit inside slice, muted outside
        let outsideColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.20).cgColor
        let insideColor = padColor.cgColor
        let colW = bounds.width / CGFloat(count)
        for i in 0..<count {
            let bin = bins[i]
            let frame = vis.lowerBound + (Double(i) + 0.5) / Double(count) * span
            let top = midY - CGFloat(bin.max) * ampScale
            let h = max(CGFloat(bin.max - bin.min) * ampScale, onePx)
            ctx.setFillColor((frame >= startF && frame <= endF) ? insideColor : outsideColor)
            ctx.fill(CGRect(x: CGFloat(i) * colW, y: top, width: max(colW, onePx), height: h))
        }

        // Crisp start & end boundary lines + small corner handles
        let edgeColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.88).cgColor
        for (edgeX, isStart) in [(sx, true), (ex, false)] where edgeX >= -2 && edgeX <= bounds.width + 2 {
            let aligned = snap(min(max(edgeX, 0), bounds.width - onePx))
            ctx.setFillColor(edgeColor)
            ctx.fill(CGRect(x: aligned, y: 0, width: onePx, height: bounds.height))
            // Small inward-pointing triangle grip at top of edge
            let tri = CGMutablePath()
            let dir: CGFloat = isStart ? 1 : -1
            tri.move(to: CGPoint(x: aligned, y: 0))
            tri.addLine(to: CGPoint(x: aligned + dir * 5.5, y: 0))
            tri.addLine(to: CGPoint(x: aligned, y: 5.5))
            tri.closeSubpath()
            ctx.addPath(tri)
            ctx.fillPath()
        }

        // Tiny scrollbar indicator at bottom when zoomed in
        if span < total - 1 {
            let trackH: CGFloat = 2
            let thumbX = CGFloat(vis.lowerBound / total) * bounds.width
            let thumbW = max(CGFloat(span / total) * bounds.width, 14)
            ctx.setFillColor(NSColor(hex: 0xF3EBDC).withAlphaComponent(0.30).cgColor)
            ctx.fill(CGRect(x: thumbX, y: bounds.height - trackH, width: thumbW, height: trackH))
        }
    }

    // MARK: - Hit Testing, Handle Drag, Pan & Zoom

    private func hitHandle(at x: CGFloat) -> Int {
        guard asset != nil else { return 0 }
        let sx = frameToX(Double(startFrame))
        let ex = frameToX(Double(endFrame))
        let dStart = abs(x - sx)
        let dEnd = abs(x - ex)
        let tol: CGFloat = 7
        if dStart <= tol && dEnd <= tol {
            // Pick the side the pointer is leaning towards so closely spaced handles never lock each other out.
            return x <= (sx + ex) * 0.5 ? -1 : 1
        }
        if dStart <= tol { return -1 }
        if dEnd <= tol { return 1 }
        return 0
    }

    private func isZoomedIn() -> Bool {
        guard let asset else { return false }
        return (visible.upperBound - visible.lowerBound) < Double(max(asset.frameCount, 1)) - 1
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if hitHandle(at: pt.x) != 0 {
            NSCursor.resizeLeftRight.set()
        } else if isZoomedIn() {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        guard let asset else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let hit = hitHandle(at: pt.x)

        if event.clickCount == 2 {
            if hit == -1 {
                KnobParameter.start.reset(in: session)
            } else if hit == 1 {
                KnobParameter.end.reset(in: session)
            } else {
                // Toggle between focused slice view and full sample view.
                let next: Range<Double> = isZoomedIn()
                    ? 0..<Double(max(asset.frameCount, 1))
                    : PadSampleStrip.focusedRange(for: session.project.pads[pad], asset: asset)
                setVisible(next)
            }
            dragMode = .none
            return
        }

        if hit == -1 {
            dragMode = .startHandle(initialFrame: Double(startFrame), startX: pt.x)
            NSCursor.resizeLeftRight.set()
        } else if hit == 1 {
            dragMode = .endHandle(initialFrame: Double(endFrame), startX: pt.x)
            NSCursor.resizeLeftRight.set()
        } else if isZoomedIn() {
            dragMode = .panning(initialLower: visible.lowerBound,
                                span: visible.upperBound - visible.lowerBound,
                                startX: pt.x)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let asset, bounds.width > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let span = max(visible.upperBound - visible.lowerBound, 1)
        let fine: Double = event.modifierFlags.contains(.shift) ? 0.15 : 1.0
        let gap = max(Int(asset.sampleRate * 0.005), 1)

        switch dragMode {
        case .none:
            break
        case .startHandle(let initialFrame, let startX):
            let deltaFrames = Double(pt.x - startX) / Double(bounds.width) * span * fine
            let raw = Int((initialFrame + deltaFrames).rounded())
            let clamped = min(max(raw, 0), max(endFrame - gap, 0))
            startFrame = clamped
            session.editPad(pad, coalesce: "start") { $0.startFrame = clamped }
            needsDisplay = true
        case .endHandle(let initialFrame, let startX):
            let deltaFrames = Double(pt.x - startX) / Double(bounds.width) * span * fine
            let raw = Int((initialFrame + deltaFrames).rounded())
            let clamped = min(max(raw, startFrame + gap), asset.frameCount)
            endFrame = clamped
            session.editPad(pad, coalesce: "end") { $0.endFrame = clamped }
            needsDisplay = true
        case .panning(let initialLower, let panSpan, let startX):
            let deltaFrames = -Double(pt.x - startX) / Double(bounds.width) * panSpan
            let next = PadSampleStrip.clamped((initialLower + deltaFrames)..<(initialLower + deltaFrames + panSpan),
                                              totalFrames: asset.frameCount)
            setVisible(next)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragMode = .none
        session.endGesture()
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let asset, bounds.width > 1 else {
            super.scrollWheel(with: event)
            return
        }
        let span = visible.upperBound - visible.lowerBound
        let pt = convert(event.locationInWindow, from: nil)
        let anchor = Double(min(max(pt.x / bounds.width, 0), 1))

        if event.modifierFlags.contains(.shift) || abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) * 1.15 {
            let primary = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
                ? event.scrollingDeltaX : event.scrollingDeltaY
            guard primary != 0 else { return }
            let deltaFrames = event.hasPreciseScrollingDeltas
                ? -Double(primary) / Double(bounds.width) * span
                : -Double(primary) * 0.12 * span
            let next = PadSampleStrip.clamped((visible.lowerBound + deltaFrames)..<(visible.upperBound + deltaFrames),
                                              totalFrames: asset.frameCount)
            setVisible(next)
        } else if event.scrollingDeltaY != 0 {
            if event.hasPreciseScrollingDeltas, !event.momentumPhase.isEmpty { return }
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.01 : 0.16
            let factor = exp(-Double(event.scrollingDeltaY) * sensitivity)
            let next = PadSampleStrip.zoomed(from: visible, factor: factor, anchor: anchor,
                                             totalFrames: asset.frameCount)
            setVisible(next)
        }
    }

    override func magnify(with event: NSEvent) {
        guard let asset, bounds.width > 1 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let anchor = Double(min(max(pt.x / bounds.width, 0), 1))
        let factor = 1.0 / max(1.0 + Double(event.magnification), 0.25)
        let next = PadSampleStrip.zoomed(from: visible, factor: factor, anchor: anchor,
                                         totalFrames: asset.frameCount)
        setVisible(next)
    }

    private func setVisible(_ next: Range<Double>) {
        visible = next
        onVisibleChange?(next)
        needsDisplay = true
        updatePlayhead()
    }
}
