import AppKit
import QuartzCore
import SamplerCore
import SwiftUI

/// Inline microphone recorder replacing the waveform area inside the deck's `.skScreen()`.
/// Requests microphone access only when this panel opens.
struct DeckRecorderView: View {
    let session: SamplerSession
    let onClose: () -> Void

    @State private var waitForSignal = false
    @State private var error: MicRecorderError?
    @State private var isStartingMonitor = false
    @State private var isFinishing = false

    private var recorder: MicRecorder { session.recorder }

    var body: some View {
        VStack(spacing: 0) {
            controlStrip
            Rectangle()
                .fill(SK.hairline)
                .frame(height: 1)
            ZStack {
                RecorderCanvasView(
                    recorder: recorder,
                    state: recorder.state,
                    thresholdDb: Binding(
                        get: { recorder.thresholdDb },
                        set: { recorder.thresholdDb = $0 }
                    ),
                    hasError: error != nil
                )
                if let error {
                    errorOverlay(for: error)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            session.stopDeck()
            recorder.refreshDevices()
            Task { await beginMonitoring() }
        }
        .onDisappear {
            if recorder.state == .armed || recorder.state == .recording {
                recorder.cancel()
            }
            recorder.stopMonitoring()
        }
    }

    // MARK: - Top Control Strip inside Screen

    private var controlStrip: some View {
        let state = recorder.state
        let isBusy = state == .armed || state == .recording
        let canRecord = error == nil && !isStartingMonitor && !isFinishing

        return HStack(spacing: 10) {
            // Status lamp + text
            HStack(spacing: 6) {
                SKLamp(
                    isOn: state == .recording || state == .armed || (error == nil && state == .monitoring),
                    color: statusLampColor
                )
                Text(statusText)
                    .font(SK.label)
                    .foregroundStyle(state == .recording ? SK.accent : SK.ink)
                    .frame(width: 78, alignment: .leading)
                    .lineLimit(1)
            }

            // Input device menu
            deviceMenu
                .disabled(isBusy)

            // Waiting-for-signal arming toggle
            Button {
                waitForSignal.toggle()
            } label: {
                HStack(spacing: 4) {
                    SKLamp(isOn: waitForSignal, color: SK.amber)
                    Text("等待信号")
                }
            }
            .buttonStyle(.skKey(isOn: waitForSignal, light: SK.amber, padding: 8))
            .disabled(isBusy)
            .help("开启后按下录音将进入待命，输入电平超过阈值时自动开始录制")
            .accessibilityLabel("等待信号触发录音")
            .accessibilityAddTraits(waitForSignal ? .isSelected : [])

            Spacer(minLength: 4)

            // Elapsed time readout
            HStack(spacing: 4) {
                Text(DeckFormatting.elapsed(recorder.elapsed))
                    .font(Font.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(state == .recording ? SK.accent : SK.ivory)
                    .frame(width: 62, alignment: .trailing)
                Text("/ \(DeckFormatting.duration(MicRecorder.maximumDuration))")
                    .font(SK.readout)
                    .foregroundStyle(SK.inkTertiary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .skWell(radius: 5)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("录音时长")
            .accessibilityValue(DeckFormatting.elapsed(recorder.elapsed))

            // Primary recorder transport keys: 录音 / 停止 / 取消
            HStack(spacing: 5) {
                if isBusy {
                    Button {
                        Task { await stopAndLoadTake() }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("停止")
                        }
                    }
                    .buttonStyle(.skKey(isOn: true, light: SK.accent, padding: 10))
                    .disabled(isFinishing)
                    .help("结束录音并载入波形台")
                    .accessibilityLabel("停止录音")
                } else {
                    Button(action: startRecording) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(canRecord ? SK.accent : SK.inkDisabled)
                                .frame(width: 7, height: 7)
                            Text("录音")
                        }
                    }
                    .buttonStyle(.skKey(light: SK.accent, padding: 10))
                    .disabled(!canRecord)
                    .help(waitForSignal ? "进入待命状态，等待信号超过阈值开始录音" : "立即开始录音")
                    .accessibilityLabel("开始录音")
                }

                Button("取消") {
                    recorder.cancel()
                    recorder.stopMonitoring()
                    onClose()
                }
                .buttonStyle(.skKey(padding: 9))
                .help("放弃当前录音并返回波形视图")
                .accessibilityLabel("取消录音")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Color(hex: 0x131110))
    }

    private var statusLampColor: Color {
        if error != nil { return SK.amber }
        switch recorder.state {
        case .recording: return SK.accent
        case .armed: return SK.amber
        case .monitoring: return SK.green
        case .idle: return SK.inkTertiary
        }
    }

    private var statusText: String {
        if let error {
            switch error {
            case .permissionDenied: return String(localized: "无麦克风权限")
            case .noInput: return String(localized: "无输入设备")
            case .failed: return String(localized: "录音设备异常")
            }
        }
        switch recorder.state {
        case .idle: return isStartingMonitor ? String(localized: "正在打开设备…") : String(localized: "未就绪")
        case .monitoring: return String(localized: "输入监测")
        case .armed: return String(localized: "等待信号…")
        case .recording: return String(localized: "正在录音")
        }
    }

    private var deviceMenu: some View {
        let selectedName = recorder.devices.first(where: { $0.id == recorder.selectedDeviceID })?.name
            ?? recorder.devices.first?.name
            ?? String(localized: "默认输入设备")

        return Menu {
            if recorder.devices.isEmpty {
                Text("未检测到录音输入设备")
            } else {
                ForEach(recorder.devices) { device in
                    Button {
                        selectDevice(device.id)
                    } label: {
                        HStack {
                            Text(device.name)
                            if device.id == recorder.selectedDeviceID {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Divider()
            Button("刷新设备列表") {
                recorder.refreshDevices()
                Task { await beginMonitoring() }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "mic")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(SK.inkSecondary)
                Text(selectedName)
                    .font(SK.label)
                    .foregroundStyle(SK.ink.opacity(0.9))
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(SK.inkSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: SK.keyHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: SK.keyRadius, style: .continuous)
                shape
                    .fill(LinearGradient(colors: [SK.keyTop, SK.keyBottom], startPoint: .top, endPoint: .bottom))
                    .overlay { shape.stroke(SK.seam, lineWidth: 1) }
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help("选择录音输入设备")
        .accessibilityLabel("输入设备")
        .accessibilityValue(selectedName)
    }

    // MARK: - Permission / Device Error Overlay

    private func errorOverlay(for error: MicRecorderError) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: error.isPermissionDenied ? "lock.shield" : "mic.slash")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(SK.amber)
                Text(error.localizedDescription)
                    .font(SK.body)
                    .foregroundStyle(SK.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: 460)

            HStack(spacing: 8) {
                if error.isPermissionDenied {
                    Button {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        Label("打开系统设置", systemImage: "gearshape")
                            .labelStyle(DeckKeyLabelStyle())
                    }
                    .buttonStyle(.skKey(light: SK.amber, padding: 12))
                    .accessibilityLabel("打开系统设置以授予麦克风权限")
                }

                Button("重新检测") {
                    recorder.refreshDevices()
                    Task { await beginMonitoring() }
                }
                .buttonStyle(.skKey(light: SK.ivory, padding: 12))
                .accessibilityLabel("重新检测录音设备")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(SK.screen.opacity(0.86))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(SK.hairline, lineWidth: 1)
                }
        }
        .padding(.bottom, 34)
    }

    // MARK: - Actions

    private func beginMonitoring() async {
        isStartingMonitor = true
        defer { isStartingMonitor = false }
        do {
            try await recorder.startMonitoring()
            error = nil
        } catch let micError as MicRecorderError {
            error = micError
        } catch {
            self.error = .failed(error.localizedDescription)
        }
    }

    private func selectDevice(_ id: String) {
        recorder.selectedDeviceID = id
        recorder.stopMonitoring()
        Task { await beginMonitoring() }
    }

    private func startRecording() {
        do {
            try recorder.start(waitForSignal: waitForSignal)
            error = nil
        } catch let micError as MicRecorderError {
            error = micError
        } catch {
            self.error = .failed(error.localizedDescription)
        }
    }

    private func stopAndLoadTake() async {
        isFinishing = true
        defer { isFinishing = false }
        let buffer = await recorder.finish()
        recorder.stopMonitoring()
        if let buffer {
            session.loadTake(buffer, title: DeckFormatting.takeTitle())
        }
        onClose()
    }
}

private extension MicRecorderError {
    var isPermissionDenied: Bool {
        if case .permissionDenied = self { return true }
        return false
    }
}

// MARK: - Live Scrolling Waveform & Draggable Threshold Meter (AppKit + CADisplayLink)

private struct RecorderCanvasView: NSViewRepresentable {
    let recorder: MicRecorder
    let state: MicRecorder.State
    @Binding var thresholdDb: Double
    let hasError: Bool

    func makeNSView(context: Context) -> RecorderCanvasNSView {
        let view = RecorderCanvasNSView(recorder: recorder)
        view.onThresholdChange = { thresholdDb = $0 }
        return view
    }

    func updateNSView(_ view: RecorderCanvasNSView, context: Context) {
        view.onThresholdChange = { thresholdDb = $0 }
        view.apply(state: state, thresholdDb: thresholdDb, hasError: hasError)
    }
}

@MainActor
private final class RecorderCanvasNSView: NSView {
    private let recorder: MicRecorder
    var onThresholdChange: ((Double) -> Void)?

    private var state: MicRecorder.State = .idle
    private var thresholdDb: Double = -36
    private var hasError = false

    private var smoothedDb: Double = -60
    private var peakHoldDb: Double = -60
    private var peakHoldAge: Double = 0
    private var lastTick: CFTimeInterval = 0

    private var isDraggingThreshold = false
    private var isHoveringThreshold = false
    private var trackingArea: NSTrackingArea?
    private var displayLink: CADisplayLink?
    private var displayLinkProxy: WeakDisplayLinkProxy?

    private static let minDb: Double = -60
    private static let maxDb: Double = 0
    private static let meterAreaHeight: CGFloat = 38

    init(recorder: MicRecorder) {
        self.recorder = recorder
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "实时录音波形与输入电平表"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        displayLink?.invalidate()
    }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            ensureDisplayLink()
            updateDisplayLinkActivity()
            needsDisplay = true
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            displayLink?.invalidate()
            displayLink = nil
            displayLinkProxy = nil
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

    func apply(state: MicRecorder.State, thresholdDb: Double, hasError: Bool) {
        self.state = state
        self.thresholdDb = thresholdDb
        self.hasError = hasError
        setAccessibilityValue(String(localized: "触发阈值 \(DeckFormatting.decibels(thresholdDb))"))
        updateDisplayLinkActivity()
        needsDisplay = true
    }

    private func ensureDisplayLink() {
        guard displayLink == nil, window != nil else { return }
        let proxy = WeakDisplayLinkProxy { [weak self] in
            MainActor.assumeIsolated { self?.onDisplayTick() }
        }
        displayLinkProxy = proxy
        let link = self.displayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.step(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    private func updateDisplayLinkActivity() {
        ensureDisplayLink()
        let active = !hasError && (state == .monitoring || state == .armed || state == .recording)
        if let link = displayLink, link.isPaused == active {
            if active { lastTick = CACurrentMediaTime() }
            link.isPaused = !active
        }
    }

    private func onDisplayTick() {
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastTick, 0), 0.05)
        lastTick = now

        let linear = Double(max(recorder.inputPeak, 0))
        let instantDb = linear > 1e-5 ? max(Self.minDb, min(Self.maxDb, 20 * log10(linear))) : Self.minDb
        if instantDb > smoothedDb {
            smoothedDb = instantDb
        } else {
            smoothedDb = max(instantDb, smoothedDb - dt * 36)
        }
        if instantDb >= peakHoldDb {
            peakHoldDb = instantDb
            peakHoldAge = 0
        } else {
            peakHoldAge += dt
            if peakHoldAge > 0.9 {
                peakHoldDb = max(smoothedDb, peakHoldDb - dt * 24)
            }
        }
        needsDisplay = true
    }

    // MARK: - Geometry

    private var meterBarRect: CGRect {
        let padX: CGFloat = 12
        let y = bounds.height - Self.meterAreaHeight + 6
        return CGRect(x: padX, y: y, width: max(bounds.width - padX * 2, 10), height: 14)
    }

    private func dbToX(_ db: Double, in rect: CGRect) -> CGFloat {
        let fraction = (min(max(db, Self.minDb), Self.maxDb) - Self.minDb) / (Self.maxDb - Self.minDb)
        return rect.minX + CGFloat(fraction) * rect.width
    }

    private func xToDb(_ x: CGFloat, in rect: CGRect) -> Double {
        let fraction = Double(min(max((x - rect.minX) / max(rect.width, 1), 0), 1))
        return Self.minDb + fraction * (Self.maxDb - Self.minDb)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = max(window?.backingScaleFactor ?? 1, 1)
        let onePx = 1 / scale
        let snap: (CGFloat) -> CGFloat = { ($0 * scale).rounded() / scale }

        let waveRect = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height - Self.meterAreaHeight, 20))
        drawLiveWaveform(ctx: ctx, rect: waveRect, onePx: onePx, snap: snap)

        // Separator above level meter.
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.1).cgColor)
        ctx.fill(CGRect(x: 0, y: snap(waveRect.maxY), width: bounds.width, height: onePx))

        drawLevelMeter(ctx: ctx, barRect: meterBarRect, onePx: onePx, snap: snap)
    }

    private func drawLiveWaveform(ctx: CGContext, rect: CGRect, onePx: CGFloat, snap: (CGFloat) -> CGFloat) {
        let midY = snap(rect.midY)
        let halfH = rect.height * 0.42

        // Subtle grid & zero line.
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.08).cgColor)
        ctx.fill(CGRect(x: 0, y: midY, width: rect.width, height: onePx))
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.035).cgColor)
        for col in 1..<8 {
            let x = snap(rect.width * CGFloat(col) / 8)
            ctx.fill(CGRect(x: x, y: rect.minY, width: onePx, height: rect.height))
        }

        // Threshold lines overlaid gently on waveform when armed.
        if state == .armed {
            let amp = CGFloat(pow(10, thresholdDb / 20)) * halfH
            ctx.setFillColor(NSColor(hex: 0xF2A65A).withAlphaComponent(0.32).cgColor)
            ctx.fill(CGRect(x: 0, y: snap(midY - amp), width: rect.width, height: onePx))
            ctx.fill(CGRect(x: 0, y: snap(midY + amp), width: rect.width, height: onePx))
        }

        let peaks = recorder.livePeaks()
        guard !peaks.isEmpty else { return }

        // Draw newest peaks at the right edge scrolling leftwards, 2 pt per column.
        let step: CGFloat = 2
        let maxBars = Int(rect.width / step)
        let slice = peaks.suffix(maxBars)
        let barColor = (state == .recording ? NSColor(hex: 0xEC4949) : NSColor(hex: 0xF2A65A)).cgColor
        let coreColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.85).cgColor

        let startX = rect.maxX - CGFloat(slice.count) * step
        for (i, peak) in slice.enumerated() {
            let p = CGFloat(min(max(peak, 0), 1))
            let h = max(p * halfH, onePx)
            let x = snap(startX + CGFloat(i) * step)
            ctx.setFillColor(barColor)
            ctx.fill(CGRect(x: x, y: snap(midY - h), width: max(step - onePx, onePx), height: max(h * 2, onePx)))
            if h > 3 {
                let coreH = h * 0.45
                ctx.setFillColor(coreColor)
                ctx.fill(CGRect(x: x, y: snap(midY - coreH), width: max(step - onePx, onePx), height: coreH * 2))
            }
        }
    }

    private func drawLevelMeter(ctx: CGContext, barRect: CGRect, onePx: CGFloat, snap: (CGFloat) -> CGFloat) {
        // Recessed meter trough
        let troughPath = CGPath(roundedRect: barRect, cornerWidth: 3, cornerHeight: 3, transform: nil)
        ctx.saveGState()
        ctx.addPath(troughPath)
        ctx.setFillColor(NSColor(hex: 0x141211).cgColor)
        ctx.fillPath()
        ctx.addPath(troughPath)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(onePx)
        ctx.strokePath()
        ctx.restoreGState()

        // Active meter fill clipped to trough (green -> amber -> red)
        let levelX = dbToX(smoothedDb, in: barRect)
        let fillW = max(levelX - barRect.minX, 0)
        if fillW > 0.5 {
            ctx.saveGState()
            ctx.addPath(troughPath)
            ctx.clip()
            let amberX = dbToX(-12, in: barRect)
            let redX = dbToX(-3, in: barRect)

            let greenEnd = min(levelX, amberX)
            if greenEnd > barRect.minX {
                ctx.setFillColor(NSColor(hex: 0x8FBF7F).cgColor)
                ctx.fill(CGRect(x: barRect.minX, y: barRect.minY + 1, width: greenEnd - barRect.minX, height: barRect.height - 2))
            }
            if levelX > amberX {
                let amberEnd = min(levelX, redX)
                ctx.setFillColor(NSColor(hex: 0xF2A65A).cgColor)
                ctx.fill(CGRect(x: amberX, y: barRect.minY + 1, width: amberEnd - amberX, height: barRect.height - 2))
            }
            if levelX > redX {
                ctx.setFillColor(NSColor(hex: 0xEC4949).cgColor)
                ctx.fill(CGRect(x: redX, y: barRect.minY + 1, width: levelX - redX, height: barRect.height - 2))
            }
            ctx.restoreGState()
        }

        // Peak-hold marker
        if peakHoldDb > Self.minDb + 0.5 {
            let px = snap(dbToX(peakHoldDb, in: barRect))
            let color: NSColor = peakHoldDb >= -3 ? NSColor(hex: 0xEC4949)
                : peakHoldDb >= -12 ? NSColor(hex: 0xF2A65A) : NSColor(hex: 0xF3EBDC)
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: px, y: barRect.minY + 1, width: max(2 * onePx, 2), height: barRect.height - 2))
        }

        // Scale ticks & labels below meter
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(hex: 0xEFEAE1).withAlphaComponent(0.38),
        ]
        let ticks: [Double] = [-60, -48, -36, -24, -12, -6, 0]
        for db in ticks {
            let x = snap(dbToX(db, in: barRect))
            ctx.setFillColor(NSColor(hex: 0xEFEAE1).withAlphaComponent(0.22).cgColor)
            ctx.fill(CGRect(x: x, y: barRect.maxY + 1, width: onePx, height: 3))
            let text = db == 0 ? "0 dB" : "\(Int(db))"
            let attr = NSAttributedString(string: text, attributes: tickAttrs)
            let size = attr.size()
            let drawX = min(max(x - size.width * 0.5, barRect.minX), barRect.maxX - size.width)
            attr.draw(at: CGPoint(x: drawX, y: barRect.maxY + 4))
        }

        // Draggable threshold indicator on the meter
        let tx = snap(dbToX(thresholdDb, in: barRect))
        let handleColor = (isDraggingThreshold || isHoveringThreshold)
            ? NSColor(hex: 0xF3EBDC) : NSColor(hex: 0xF2A65A)
        ctx.setFillColor(handleColor.cgColor)
        ctx.fill(CGRect(x: tx - onePx, y: barRect.minY - 3, width: max(2 * onePx, 2), height: barRect.height + 6))

        let tri = CGMutablePath()
        tri.move(to: CGPoint(x: tx - 5, y: barRect.minY - 5))
        tri.addLine(to: CGPoint(x: tx + 5, y: barRect.minY - 5))
        tri.addLine(to: CGPoint(x: tx, y: barRect.minY + 1))
        tri.closeSubpath()
        ctx.addPath(tri)
        ctx.setFillColor(handleColor.cgColor)
        ctx.fillPath()

        // Threshold numeric badge right beside the handle
        let label = "阈值 \(DeckFormatting.decibels(thresholdDb))"
        let threshAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: handleColor,
        ]
        let labelAttr = NSAttributedString(string: label, attributes: threshAttrs)
        let lSize = labelAttr.size()
        let lx = tx + 8 + lSize.width < barRect.maxX ? tx + 8 : tx - 8 - lSize.width
        labelAttr.draw(at: CGPoint(x: lx, y: barRect.minY - lSize.height - 4))
    }

    // MARK: - Threshold Dragging

    private func isNearThreshold(_ pt: CGPoint) -> Bool {
        let bar = meterBarRect
        guard pt.y >= bar.minY - 12 && pt.y <= bar.maxY + 8 else { return false }
        let tx = dbToX(thresholdDb, in: bar)
        return abs(pt.x - tx) <= 10 || bar.insetBy(dx: 0, dy: -4).contains(pt)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let hovering = isNearThreshold(pt)
        if hovering != isHoveringThreshold {
            isHoveringThreshold = hovering
            needsDisplay = true
        }
        (hovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
    }

    override func mouseExited(with event: NSEvent) {
        if isHoveringThreshold {
            isHoveringThreshold = false
            needsDisplay = true
        }
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let bar = meterBarRect
        guard pt.y >= bar.minY - 14 && pt.y <= bar.maxY + 10 else { return }
        isDraggingThreshold = true
        NSCursor.resizeLeftRight.set()
        updateThreshold(from: pt.x)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isDraggingThreshold else { return }
        let pt = convert(event.locationInWindow, from: nil)
        updateThreshold(from: pt.x)
    }

    override func mouseUp(with event: NSEvent) {
        isDraggingThreshold = false
        needsDisplay = true
        mouseMoved(with: event)
    }

    private func updateThreshold(from x: CGFloat) {
        let raw = xToDb(x, in: meterBarRect)
        let rounded = (raw * 2).rounded() / 2
        thresholdDb = min(max(rounded, Self.minDb), Self.maxDb)
        onThresholdChange?(thresholdDb)
        needsDisplay = true
    }
}
