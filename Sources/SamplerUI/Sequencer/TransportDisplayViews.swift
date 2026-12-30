import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Live bar.beat.sixteenth position display updated at display rate via NSView.displayLink
/// so playback never invalidates SwiftUI's view tree.
struct TransportPositionDisplay: NSViewRepresentable {
    let session: SamplerSession
    let isPlaying: Bool
    let isSongMode: Bool

    final class DisplayView: NSView {
        private var session: SamplerSession?
        private var isPlaying = false
        private var isSongMode = false
        private var text = "01.1.1"
        private var isCountIn = false
        private var driver: DisplayLinkDriver?
        private static let displayFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        private static let centeredParagraph: NSParagraphStyle = {
            let p = NSMutableParagraphStyle()
            p.alignment = .center
            return p
        }()
        private static let countInColor = NSColor(hex: 0xEC4949)
        private static let playingColor = NSColor(hex: 0xF3EBDC)
        private static let idleColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.75)

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            driver = DisplayLinkDriver(preferredFPS: 24) { [weak self] in
                self?.refresh()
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
                driver?.setRunning(isPlaying)
                refresh()
            } else {
                driver?.detach()
            }
        }

        func apply(session: SamplerSession, isPlaying: Bool, isSongMode: Bool) {
            self.session = session
            self.isPlaying = isPlaying
            self.isSongMode = isSongMode
            driver?.setRunning(isPlaying)
            refresh()
        }

        private func refresh() {
            guard let session else { return }
            let status = session.engine.status()
            let nextText: String
            let nextCountIn: Bool
            if status.countInBeatsLeft > 0 {
                nextCountIn = true
                nextText = String(format: "-0.%d", status.countInBeatsLeft)
            } else if status.playing {
                nextCountIn = false
                let barOffset = isSongMode
                    ? SequencerFormat.songBarOffset(
                        project: session.project,
                        sectionIndex: Int(status.sectionIndex),
                        sectionRepeat: Int(status.sectionRepeat)
                    )
                    : 0
                nextText = SequencerFormat.barBeatSixteenth(tick: status.tick, barOffset: barOffset)
            } else {
                nextCountIn = false
                nextText = "01.1.1"
            }

            if nextText != text || nextCountIn != isCountIn {
                text = nextText
                isCountIn = nextCountIn
                needsDisplay = true
                setAccessibilityValue(nextCountIn ? String(localized: "预备拍 \(status.countInBeatsLeft)") : nextText)
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            let color = isCountIn ? Self.countInColor : (isPlaying ? Self.playingColor : Self.idleColor)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: Self.displayFont,
                .foregroundColor: color,
                .paragraphStyle: Self.centeredParagraph,
            ]
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let measured = attributed.size()
            let y = ((bounds.height - measured.height) * 0.5).pixelAligned(scale: window?.backingScaleFactor ?? 1)
            attributed.draw(in: NSRect(x: 0, y: y, width: bounds.width, height: ceil(measured.height)))
        }
    }

    func makeNSView(context: Context) -> DisplayView {
        let view = DisplayView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.staticText)
        view.setAccessibilityLabel(String(localized: "播放位置"))
        return view
    }

    func updateNSView(_ nsView: DisplayView, context: Context) {
        nsView.apply(session: session, isPlaying: isPlaying, isSongMode: isSongMode)
    }
}

/// Record lamp that glows solid red when armed and blinks cleanly during count-in without
/// driving SwiftUI state updates.
struct TransportRecordLamp: NSViewRepresentable {
    let session: SamplerSession
    let isRecording: Bool
    let isPlaying: Bool

    final class LampView: NSView {
        private var session: SamplerSession?
        private var isRecording = false
        private var isPlaying = false
        private var driver: DisplayLinkDriver?
        private var brightness: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            driver = DisplayLinkDriver(preferredFPS: 15) { [weak self] in
                self?.refresh()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                driver?.attach(to: self)
                driver?.setRunning(isRecording && isPlaying)
                refresh()
            } else {
                driver?.detach()
            }
        }

        func apply(session: SamplerSession, isRecording: Bool, isPlaying: Bool) {
            self.session = session
            self.isRecording = isRecording
            self.isPlaying = isPlaying
            driver?.setRunning(isRecording && isPlaying)
            refresh()
        }

        private func refresh() {
            guard let session else { return }
            let next: CGFloat
            if !isRecording {
                next = 0
            } else {
                let status = session.engine.status()
                if status.countInBeatsLeft > 0 {
                    if SequencerFormat.reduceMotion {
                        next = 0.9
                    } else {
                        let phase = CACurrentMediaTime().truncatingRemainder(dividingBy: 0.42)
                        next = phase < 0.21 ? 1.0 : 0.22
                    }
                } else {
                    next = 1.0
                    // Once count-in finishes, no per-frame blinking is needed.
                    driver?.setRunning(false)
                }
            }
            if abs(next - brightness) > 0.01 {
                brightness = next
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let d = min(bounds.width, bounds.height) - 2
            let circle = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            if brightness > 0.05 {
                let color = NSColor(hex: 0xEC4949).withAlphaComponent(brightness)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4 * brightness, color: NSColor(hex: 0xEC4949).withAlphaComponent(0.85 * brightness).cgColor)
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: circle)
                ctx.restoreGState()
            } else {
                ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
                ctx.fillEllipse(in: circle)
                ctx.setFillColor(NSColor(hex: 0xEC4949).withAlphaComponent(0.35).cgColor)
                ctx.fillEllipse(in: circle.insetBy(dx: 1.5, dy: 1.5))
            }
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: circle)
        }
    }

    func makeNSView(context: Context) -> LampView { LampView() }
    func updateNSView(_ nsView: LampView, context: Context) {
        nsView.apply(session: session, isRecording: isRecording, isPlaying: isPlaying)
    }
}

/// Stereo master output meter with peak hold and clickable clip lamp, driven by `NSView.displayLink`.
struct MasterLevelMeterView: NSViewRepresentable {
    let session: SamplerSession
    let isActive: Bool

    final class MeterView: NSView {
        private var session: SamplerSession?
        private var isActive = false
        private var driver: DisplayLinkDriver?
        private var hitToken: UUID?

        private var levelL: Float = 0
        private var levelR: Float = 0
        private var holdL: Float = 0
        private var holdR: Float = 0
        private var holdTimeL: CFTimeInterval = 0
        private var holdTimeR: CFTimeInterval = 0
        private var clipped = false
        private var lastTickTime: CFTimeInterval = 0
        private struct QuantizedVisual: Equatable {
            var litL: Int
            var litR: Int
            var holdL: Int
            var holdR: Int
            var clipped: Bool
        }
        private var lastVisual = QuantizedVisual(litL: 0, litR: 0, holdL: -1, holdR: -1, clipped: false)

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            driver = DisplayLinkDriver(preferredFPS: 30) { [weak self] in
                self?.step()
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
                driver?.attach(to: self)
                subscribe()
                updateRunningState()
            } else {
                unsubscribe()
                driver?.detach()
            }
        }

        func apply(session: SamplerSession, isActive: Bool) {
            let changedSession = self.session !== session
            self.session = session
            self.isActive = isActive
            if changedSession { subscribe() }
            updateRunningState()
            if !isActive { step() }
        }

        private func subscribe() {
            unsubscribe()
            guard let session else { return }
            hitToken = session.onHit { [weak self] hit in
                guard !hit.isRelease else { return }
                self?.wakeForActivity()
            }
        }

        private func unsubscribe() {
            if let hitToken { session?.removeHitHandler(hitToken) }
            hitToken = nil
        }

        private func wakeForActivity() {
            if driver?.isRunning == false {
                lastTickTime = CACurrentMediaTime()
                driver?.setRunning(true)
            }
        }

        private func updateRunningState() {
            let hasVisualDecay = levelL > 0.002 || levelR > 0.002 || holdL > 0.002 || holdR > 0.002
            driver?.setRunning(isActive || hasVisualDecay)
        }

        override func mouseDown(with event: NSEvent) {
            if clipped {
                clipped = false
                needsDisplay = true
            }
        }

        private static func linearToMeter(_ linear: Float) -> Float {
            guard linear > 0.0005 else { return 0 }
            let db = 20.0 * log10(Double(linear))
            // Map -48 dB ... 0 dB into 0 ... 1
            return Float(min(max((db + 48.0) / 48.0, 0), 1))
        }

        private func step() {
            guard let session else { return }
            let now = CACurrentMediaTime()
            let dt = lastTickTime > 0 ? min(now - lastTickTime, 0.1) : (1.0 / 60.0)
            lastTickTime = now

            let status = session.engine.status()
            let rawL = status.masterPeakL
            let rawR = status.masterPeakR
            if rawL >= 0.99 || rawR >= 0.99 { clipped = true }

            let nextL = Self.linearToMeter(rawL)
            let nextR = Self.linearToMeter(rawR)
            let fall = Float(dt * 1.8)
            levelL = nextL >= levelL ? nextL : max(nextL, levelL - fall)
            levelR = nextR >= levelR ? nextR : max(nextR, levelR - fall)

            if levelL >= holdL {
                holdL = levelL
                holdTimeL = now
            } else if now - holdTimeL > 1.1 {
                holdL = max(levelL, holdL - Float(dt * 0.85))
            }

            if levelR >= holdR {
                holdR = levelR
                holdTimeR = now
            } else if now - holdTimeR > 1.1 {
                holdR = max(levelR, holdR - Float(dt * 0.85))
            }

            if !isActive, levelL <= 0.002, levelR <= 0.002, holdL <= 0.002, holdR <= 0.002 {
                levelL = 0
                levelR = 0
                holdL = 0
                holdR = 0
                driver?.setRunning(false)
            }

            let litL = Self.litSegments(for: levelL)
            let litR = Self.litSegments(for: levelR)
            let holdQuantL = holdL > 0.02 ? Int((min(holdL, 1) * 60).rounded()) : -1
            let holdQuantR = holdR > 0.02 ? Int((min(holdR, 1) * 60).rounded()) : -1
            let visual = QuantizedVisual(litL: litL, litR: litR, holdL: holdQuantL, holdR: holdQuantR, clipped: clipped)
            if visual != lastVisual {
                lastVisual = visual
                needsDisplay = true
            }
        }

        private static func litSegments(for level: Float) -> Int {
            let segments = 14
            var count = 0
            for idx in 0..<segments {
                if level >= Float(idx) / Float(segments) + 0.015 {
                    count += 1
                }
            }
            return count
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let scale = window?.backingScaleFactor ?? 1
            let padX: CGFloat = 5
            let padY: CGFloat = 5
            let clipW: CGFloat = 5
            let clipGap: CGFloat = 4
            let barW = max(bounds.width - padX * 2 - clipW - clipGap, 10).pixelAligned(scale: scale)
            let barGap: CGFloat = 3
            let barH = max(((bounds.height - padY * 2 - barGap) * 0.5).pixelAligned(scale: scale), 4)

            let rectL = CGRect(x: padX, y: padY, width: barW, height: barH)
            let rectR = CGRect(x: padX, y: padY + barH + barGap, width: barW, height: barH)

            drawChannel(ctx: ctx, rect: rectL, level: CGFloat(levelL), hold: CGFloat(holdL), scale: scale)
            drawChannel(ctx: ctx, rect: rectR, level: CGFloat(levelR), hold: CGFloat(holdR), scale: scale)

            // Clip lamp on the right; click anywhere on meter resets it.
            let clipRect = CGRect(x: padX + barW + clipGap, y: padY, width: clipW, height: barH * 2 + barGap)
            let clipPath = CGPath(roundedRect: clipRect, cornerWidth: 1.5, cornerHeight: 1.5, transform: nil)
            if clipped {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4, color: NSColor(hex: 0xEC4949).withAlphaComponent(0.9).cgColor)
                ctx.setFillColor(NSColor(hex: 0xEC4949).cgColor)
                ctx.addPath(clipPath)
                ctx.fillPath()
                ctx.restoreGState()
            } else {
                ctx.setFillColor(NSColor.white.withAlphaComponent(0.08).cgColor)
                ctx.addPath(clipPath)
                ctx.fillPath()
            }
        }

        private func drawChannel(ctx: CGContext, rect: CGRect, level: CGFloat, hold: CGFloat, scale: CGFloat) {
            let segments = 14
            let segGap: CGFloat = 1
            let segW = ((rect.width - CGFloat(segments - 1) * segGap) / CGFloat(segments)).pixelAligned(scale: scale)
            guard segW >= 1 else { return }

            for idx in 0..<segments {
                let frac = CGFloat(idx + 1) / CGFloat(segments)
                let x = (rect.minX + CGFloat(idx) * (segW + segGap)).pixelAligned(scale: scale)
                let segRect = CGRect(x: x, y: rect.minY, width: segW, height: rect.height)

                let isLit = level >= CGFloat(idx) / CGFloat(segments) + 0.015
                let segColor: NSColor
                if frac > 0.88 {
                    segColor = NSColor(hex: 0xEC4949)
                } else if frac > 0.70 {
                    segColor = NSColor(hex: 0xF2A65A)
                } else {
                    segColor = NSColor(hex: 0x8FBF7F)
                }
                ctx.setFillColor((isLit ? segColor : NSColor.white.withAlphaComponent(0.07)).cgColor)
                ctx.fill(segRect)
            }

            if hold > 0.02 {
                let holdX = (rect.minX + min(hold, 1) * (rect.width - 2)).pixelAligned(scale: scale)
                let holdColor: NSColor = hold > 0.88 ? NSColor(hex: 0xEC4949) : (hold > 0.70 ? NSColor(hex: 0xF2A65A) : NSColor(hex: 0xF3EBDC))
                ctx.setFillColor(holdColor.cgColor)
                ctx.fill(CGRect(x: holdX, y: rect.minY, width: 2, height: rect.height))
            }
        }
    }

    func makeNSView(context: Context) -> MeterView {
        let view = MeterView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.levelIndicator)
        view.setAccessibilityLabel(String(localized: "主输出电平表，点击清除削波指示"))
        return view
    }

    func updateNSView(_ nsView: MeterView, context: Context) {
        nsView.apply(session: session, isActive: isActive)
    }
}

/// MIDI status lamp that stays dim/green at rest and flashes briefly on MIDI input without
/// putting frame updates into SwiftUI state.
struct MIDIActivityLamp: NSViewRepresentable {
    let session: SamplerSession
    let isConnected: Bool

    final class LampView: NSView {
        private var session: SamplerSession?
        private var isConnected = false
        private var driver: DisplayLinkDriver?
        private var flashUntil: CFTimeInterval = 0
        private var flashAlpha: CGFloat = 0

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            driver = DisplayLinkDriver(preferredFPS: 24) { [weak self] in
                self?.step()
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override var mouseDownCanMoveWindow: Bool { false }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                driver?.attach(to: self)
                subscribe()
            } else {
                unsubscribe()
                driver?.detach()
            }
        }

        func apply(session: SamplerSession, isConnected: Bool) {
            let changed = self.session !== session
            self.session = session
            self.isConnected = isConnected
            if changed { subscribe() }
            needsDisplay = true
        }

        private func subscribe() {
            unsubscribe()
            guard let session else { return }
            session.onMIDIActivity = { [weak self] in self?.triggerFlash() }
        }

        private func unsubscribe() { session?.onMIDIActivity = nil }

        func triggerFlash() {
            flashUntil = CACurrentMediaTime() + 0.16
            flashAlpha = 1
            needsDisplay = true
            driver?.setRunning(true)
        }

        private func step() {
            let remaining = flashUntil - CACurrentMediaTime()
            if remaining <= 0 {
                flashAlpha = 0
                needsDisplay = true
                driver?.setRunning(false)
            } else {
                flashAlpha = SequencerFormat.reduceMotion ? 1 : CGFloat(remaining / 0.16)
                needsDisplay = true
            }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let d = min(bounds.width, bounds.height) - 2
            let circle = CGRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
            if flashAlpha > 0.05 {
                let color = NSColor(hex: 0xF2A65A).withAlphaComponent(0.4 + 0.6 * flashAlpha)
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 4 * flashAlpha, color: NSColor(hex: 0xF2A65A).cgColor)
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: circle)
                ctx.restoreGState()
            } else if isConnected {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 3, color: NSColor(hex: 0x8FBF7F).withAlphaComponent(0.75).cgColor)
                ctx.setFillColor(NSColor(hex: 0x8FBF7F).cgColor)
                ctx.fillEllipse(in: circle)
                ctx.restoreGState()
            } else {
                ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
                ctx.fillEllipse(in: circle)
            }
            ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.6).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: circle)
        }
    }

    func makeNSView(context: Context) -> LampView { LampView() }
    func updateNSView(_ nsView: LampView, context: Context) {
        nsView.apply(session: session, isConnected: isConnected)
    }
}
