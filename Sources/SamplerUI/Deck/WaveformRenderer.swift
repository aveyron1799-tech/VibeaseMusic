import AppKit
import CoreGraphics
import Foundation
import SamplerCore

/// Pure CoreGraphics / pixel-buffer renderers for the waveform, ruler, grid and overview.
/// Every line is aligned to device pixels so 1x 1080p displays stay razor-sharp.
enum WaveformRenderer {
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private static let rgbaBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

    /// Below this threshold (more than ~2.5 device pixels per sample), render a sample-accurate line.
    static let sampleLineThreshold: Double = 0.42

    // MARK: - Main Waveform

    static func renderWaveform(waveform: WaveformPyramid, visible: Range<Double>,
                               size: CGSize, scale: CGFloat) -> CGImage? {
        let s = max(scale, 1)
        let pw = max(Int((size.width * s).rounded()), 1)
        let ph = max(Int((size.height * s).rounded()), 1)
        let span = visible.upperBound - visible.lowerBound
        guard span > 0, waveform.buffer.frameCount > 0 else { return nil }

        let framesPerPixel = span / Double(pw)
        if framesPerPixel < sampleLineThreshold {
            return renderSampleAccurateLine(waveform: waveform, visible: visible,
                                            pixelWidth: pw, pixelHeight: ph, scale: s)
        }
        return renderBinsBitmap(waveform: waveform, visible: visible, pixelWidth: pw, pixelHeight: ph)
    }

    /// Direct RGBA8 pixel-buffer rasteriser: one bin per device pixel column, blended by band energy,
    /// with a brighter RMS core inside the peak envelope.
    private static func renderBinsBitmap(waveform: WaveformPyramid, visible: Range<Double>,
                                         pixelWidth pw: Int, pixelHeight ph: Int) -> CGImage? {
        let bins = waveform.bins(in: visible, count: pw)
        var pixels = [UInt32](repeating: 0, count: pw * ph)
        let midY = Double(ph - 1) * 0.5
        let halfH = Double(ph) * 0.46
        let midRow = min(max(Int(midY.rounded()), 0), ph - 1)
        let quietSpine = WaveformColors.packPremultiplied(r: 0.94, g: 0.92, b: 0.88, a: 0.16)

        pixels.withUnsafeMutableBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for x in 0..<pw {
                let bin = bins[x]
                let peakAbs = max(abs(bin.min), abs(bin.max))
                if peakAbs < 0.0005 {
                    base[midRow * pw + x] = quietSpine
                    continue
                }
                let clampedMax = Double(min(max(bin.max, -1), 1))
                let clampedMin = Double(min(max(bin.min, -1), 1))
                // Top-down image rows: +1 is near y = 0, -1 is near y = ph - 1.
                var topY = Int((midY - clampedMax * halfH).rounded(.down))
                var botY = Int((midY - clampedMin * halfH).rounded(.up))
                topY = min(max(topY, 0), ph - 1)
                botY = min(max(botY, 0), ph - 1)
                if topY > botY { swap(&topY, &botY) }

                let peakColor = WaveformColors.peakPixel(low: bin.low, mid: bin.mid, high: bin.high)
                for y in topY...botY {
                    base[y * pw + x] = peakColor
                }

                let rmsVal = Double(min(max(bin.rms, 0), 1))
                if rmsVal > 0.001 {
                    var rmsTop = Int((midY - rmsVal * halfH).rounded(.down))
                    var rmsBot = Int((midY + rmsVal * halfH).rounded(.up))
                    rmsTop = min(max(rmsTop, topY), botY)
                    rmsBot = min(max(rmsBot, topY), botY)
                    if rmsTop <= rmsBot {
                        let rmsColor = WaveformColors.rmsPixel(low: bin.low, mid: bin.mid, high: bin.high)
                        for y in rmsTop...rmsBot {
                            base[y * pw + x] = rmsColor
                        }
                    }
                }
            }
        }

        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: pw, height: ph,
            bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: pw * 4,
            space: colorSpace,
            bitmapInfo: rgbaBitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Deep-zoom sample-accurate waveform line with band colour and discrete sample nodes when zoomed closely.
    private static func renderSampleAccurateLine(waveform: WaveformPyramid, visible: Range<Double>,
                                                 pixelWidth pw: Int, pixelHeight ph: Int,
                                                 scale: CGFloat) -> CGImage? {
        guard let ctx = CGContext(
            data: nil, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: pw * 4,
            space: colorSpace,
            bitmapInfo: rgbaBitmapInfo.rawValue
        ) else { return nil }

        // Flip to top-down coordinates so +1 is at top, matching renderBinsBitmap.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        let buffer = waveform.buffer
        let count = buffer.frameCount
        guard count > 0 else { return ctx.makeImage() }

        let span = visible.upperBound - visible.lowerBound
        let pxPerFrame = Double(pw) / span
        let firstFrame = max(Int(floor(visible.lowerBound)) - 1, 0)
        let lastFrame = min(Int(ceil(visible.upperBound)) + 1, count - 1)
        guard firstFrame <= lastFrame else { return ctx.makeImage() }

        let midY = CGFloat(ph - 1) * 0.5
        let halfH = CGFloat(ph) * 0.46
        let left = buffer.left
        let right = buffer.right
        let isStereo = buffer.channelCount >= 2

        // Query coarse band colours across the viewport so deep zoom keeps spectral colouring.
        let colourBuckets = min(max(pw / 8, 8), 256)
        let colourBins = waveform.bins(in: visible, count: colourBuckets)
        func colorForX(_ x: CGFloat, lift: Float, alpha: CGFloat) -> CGColor {
            let idx = min(max(Int(x / CGFloat(pw) * CGFloat(colourBuckets)), 0), colourBuckets - 1)
            let b = colourBins[idx]
            return WaveformColors.nsColor(low: b.low, mid: b.mid, high: b.high, lift: lift, alpha: alpha).cgColor
        }

        // Subtle translucent area fill from curve to centre line.
        let fillPath = CGMutablePath()
        let firstX = CGFloat((Double(firstFrame) - visible.lowerBound) * pxPerFrame)
        fillPath.move(to: CGPoint(x: firstX, y: midY))
        for frame in firstFrame...lastFrame {
            let mono = isStereo ? (left[frame] + right[frame]) * 0.5 : left[frame]
            let x = CGFloat((Double(frame) - visible.lowerBound) * pxPerFrame)
            let y = midY - CGFloat(min(max(mono, -1), 1)) * halfH
            fillPath.addLine(to: CGPoint(x: x, y: y))
        }
        let lastX = CGFloat((Double(lastFrame) - visible.lowerBound) * pxPerFrame)
        fillPath.addLine(to: CGPoint(x: lastX, y: midY))
        fillPath.closeSubpath()

        let midBin = colourBins[colourBuckets / 2]
        ctx.saveGState()
        ctx.addPath(fillPath)
        ctx.setFillColor(WaveformColors.nsColor(low: midBin.low, mid: midBin.mid, high: midBin.high, lift: 0.05, alpha: 0.16).cgColor)
        ctx.fillPath()
        ctx.restoreGState()

        // Band-coloured sample-accurate polyline.
        ctx.setLineWidth(max(1.5 * scale, 1.5))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        var prevPoint: CGPoint?
        for frame in firstFrame...lastFrame {
            let mono = isStereo ? (left[frame] + right[frame]) * 0.5 : left[frame]
            let x = CGFloat((Double(frame) - visible.lowerBound) * pxPerFrame)
            let y = midY - CGFloat(min(max(mono, -1), 1)) * halfH
            let pt = CGPoint(x: x, y: y)
            if let prev = prevPoint {
                ctx.beginPath()
                ctx.move(to: prev)
                ctx.addLine(to: pt)
                ctx.setStrokeColor(colorForX((prev.x + pt.x) * 0.5, lift: 0.25, alpha: 0.96))
                ctx.strokePath()
            }
            prevPoint = pt
        }

        // Draw crisp sample nodes when samples are at least ~7 device pixels apart.
        if pxPerFrame >= Double(7 * scale) {
            let radius = max(2.2 * scale, 2.0)
            for frame in firstFrame...lastFrame {
                let mono = isStereo ? (left[frame] + right[frame]) * 0.5 : left[frame]
                let x = CGFloat((Double(frame) - visible.lowerBound) * pxPerFrame)
                let y = midY - CGFloat(min(max(mono, -1), 1)) * halfH
                let dotRect = CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)
                ctx.setFillColor(NSColor(hex: 0x0C0B0A).cgColor)
                ctx.fillEllipse(in: dotRect)
                ctx.setStrokeColor(colorForX(x, lift: 0.35, alpha: 1.0))
                ctx.setLineWidth(max(1.25 * scale, 1.0))
                ctx.strokeEllipse(in: dotRect)
            }
        }

        return ctx.makeImage()
    }

    // MARK: - Overview Strip

    static func renderOverview(waveform: WaveformPyramid, size: CGSize, scale: CGFloat) -> CGImage? {
        let s = max(scale, 1)
        let pw = max(Int((size.width * s).rounded()), 1)
        let ph = max(Int((size.height * s).rounded()), 1)
        guard waveform.buffer.frameCount > 0 else { return nil }
        return renderBinsBitmap(waveform: waveform,
                                visible: 0..<Double(waveform.buffer.frameCount),
                                pixelWidth: pw, pixelHeight: ph)
    }

    // MARK: - Ruler, Beat Grid & dB Guides

    static func renderRulerAndGrid(visible: Range<Double>, size: CGSize, scale: CGFloat,
                                   rulerHeight: CGFloat, tempo: TempoEstimate?,
                                   sampleRate: Double, frameCount: Int) -> CGImage? {
        let s = max(scale, 1)
        let pw = max(Int((size.width * s).rounded()), 1)
        let ph = max(Int((size.height * s).rounded()), 1)
        guard let ctx = CGContext(
            data: nil, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: pw * 4,
            space: colorSpace,
            bitmapInfo: rgbaBitmapInfo.rawValue
        ) else { return nil }

        // Top-down point coordinate system scaled to device pixels.
        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: s, y: -s)

        let width = size.width
        let height = size.height
        let onePx = 1 / s
        let snap: (CGFloat) -> CGFloat = { ($0 * s).rounded() / s }
        let waveTop = snap(rulerHeight)
        let waveHeight = max(height - waveTop, 1)

        // Top ruler strip fill and crisp 1 px bottom divider.
        ctx.setFillColor(NSColor(srgbRed: 0.085, green: 0.078, blue: 0.074, alpha: 0.96).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: waveTop))
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.13).cgColor)
        ctx.fill(CGRect(x: 0, y: waveTop - onePx, width: width, height: onePx))

        // Barely visible horizontal dB guide lines inside the waveform area.
        let midY = snap(waveTop + waveHeight * 0.5)
        let halfH = waveHeight * 0.46
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.085).cgColor)
        ctx.fill(CGRect(x: 0, y: midY, width: width, height: onePx))

        let dbLevels: [(amp: CGFloat, label: String)] = [(0.5, "-6"), (0.25, "-12")]
        ctx.setFillColor(NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.04).cgColor)
        for level in dbLevels {
            let offset = level.amp * halfH
            if offset > 14 {
                ctx.fill(CGRect(x: 0, y: snap(midY - offset), width: width, height: onePx))
                ctx.fill(CGRect(x: 0, y: snap(midY + offset), width: width, height: onePx))
            }
        }

        // Draw right-edge subtle dB ticks + vertical grid & ruler text via AppKit NSGraphicsContext.
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let dbAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.24),
        ]
        if waveHeight >= 110 {
            let yMinus6 = snap(midY - 0.5 * halfH)
            let label = NSAttributedString(string: "-6 dB", attributes: dbAttrs)
            let labelSize = label.size()
            label.draw(at: CGPoint(x: width - labelSize.width - 6, y: max(waveTop + 2, yMinus6 - labelSize.height - 1)))
        }

        let span = visible.upperBound - visible.lowerBound
        guard span > 0, sampleRate > 0, frameCount > 0 else {
            NSGraphicsContext.restoreGraphicsState()
            return ctx.makeImage()
        }

        let majorAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.62),
        ]
        let minorAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.38),
        ]

        func frameToX(_ frame: Double) -> CGFloat {
            CGFloat((frame - visible.lowerBound) / span) * width
        }

        if let tempo, tempo.bpm > 0 {
            drawMusicalGrid(ctx: ctx, visible: visible, width: width, waveTop: waveTop,
                            waveHeight: waveHeight, onePx: onePx, snap: snap,
                            tempo: tempo, sampleRate: sampleRate,
                            frameToX: frameToX, majorAttrs: majorAttrs, minorAttrs: minorAttrs)
        } else {
            drawTimeGrid(ctx: ctx, visible: visible, width: width, waveTop: waveTop,
                         waveHeight: waveHeight, onePx: onePx, snap: snap,
                         sampleRate: sampleRate, frameToX: frameToX, majorAttrs: majorAttrs)
        }

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    private static func drawMusicalGrid(ctx: CGContext, visible: Range<Double>,
                                        width: CGFloat, waveTop: CGFloat, waveHeight: CGFloat,
                                        onePx: CGFloat, snap: (CGFloat) -> CGFloat,
                                        tempo: TempoEstimate, sampleRate: Double,
                                        frameToX: (Double) -> CGFloat,
                                        majorAttrs: [NSAttributedString.Key: Any],
                                        minorAttrs: [NSAttributedString.Key: Any]) {
        let framesPerBeat = sampleRate * 60 / tempo.bpm
        let span = visible.upperBound - visible.lowerBound
        let pxPerBeat = CGFloat(framesPerBeat / span) * width
        guard pxPerBeat > 0.05 else { return }

        let pxPerBar = pxPerBeat * 4
        let origin = tempo.firstBeatFrame

        // Choose bar step when zoomed far out, or beat/sub-beat step when zoomed in.
        let barStride: Int
        if pxPerBar < 16 { barStride = 8 }
        else if pxPerBar < 34 { barStride = 4 }
        else if pxPerBar < 64 { barStride = 2 }
        else { barStride = 1 }

        let showBeats = pxPerBeat >= 16
        let showBeatLabels = pxPerBeat >= 44
        let showSixteenths = (pxPerBeat / 4) >= 18
        let showSixteenthLabels = (pxPerBeat / 4) >= 56

        let startBeat = Int(floor((visible.lowerBound - origin) / framesPerBeat)) - 1
        let endBeat = Int(ceil((visible.upperBound - origin) / framesPerBeat)) + 1

        let barLineColor = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.13).cgColor
        let beatLineColor = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.055).cgColor
        let subLineColor = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.032).cgColor
        let rulerMajorTick = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.34).cgColor
        let rulerMinorTick = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.16).cgColor

        var lastLabelRight: CGFloat = -100

        for beatIndex in startBeat...endBeat {
            let beatFrame = origin + Double(beatIndex) * framesPerBeat
            guard beatFrame >= -framesPerBeat else { continue }
            let barIndex = beatIndex >= 0 ? beatIndex / 4 : (beatIndex - 3) / 4
            let beatInBar = ((beatIndex % 4) + 4) % 4
            let isBar = beatInBar == 0
            let isShownBar = isBar && ((barIndex % barStride + barStride) % barStride == 0)

            let x = snap(frameToX(beatFrame))
            if x >= -2 && x <= width + 2 {
                if isShownBar {
                    ctx.setFillColor(barLineColor)
                    ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))
                    ctx.setFillColor(rulerMajorTick)
                    ctx.fill(CGRect(x: x, y: waveTop - 8, width: onePx, height: 8))

                    if barIndex >= 0 {
                        let text = NSAttributedString(string: "\(barIndex + 1)", attributes: majorAttrs)
                        let textSize = text.size()
                        let drawX = x + 4
                        if drawX > lastLabelRight + 6 && drawX + textSize.width < width - 4 {
                            text.draw(at: CGPoint(x: drawX, y: max(2, (waveTop - textSize.height) * 0.5 - 0.5)))
                            lastLabelRight = drawX + textSize.width
                        }
                    }
                } else if isBar {
                    ctx.setFillColor(beatLineColor)
                    ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))
                    ctx.setFillColor(rulerMinorTick)
                    ctx.fill(CGRect(x: x, y: waveTop - 5, width: onePx, height: 5))
                } else if showBeats {
                    ctx.setFillColor(beatLineColor)
                    ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))
                    ctx.setFillColor(rulerMinorTick)
                    ctx.fill(CGRect(x: x, y: waveTop - 5, width: onePx, height: 5))

                    if showBeatLabels && barIndex >= 0 {
                        let text = NSAttributedString(string: "\(barIndex + 1).\(beatInBar + 1)", attributes: minorAttrs)
                        let textSize = text.size()
                        let drawX = x + 4
                        if drawX > lastLabelRight + 6 && drawX + textSize.width < width - 4 {
                            text.draw(at: CGPoint(x: drawX, y: max(2, (waveTop - textSize.height) * 0.5 - 0.5)))
                            lastLabelRight = drawX + textSize.width
                        }
                    }
                }
            }

            if showSixteenths {
                for sub in 1..<4 {
                    let subFrame = beatFrame + framesPerBeat * Double(sub) / 4.0
                    let sx = snap(frameToX(subFrame))
                    guard sx >= -2 && sx <= width + 2 else { continue }
                    ctx.setFillColor(subLineColor)
                    ctx.fill(CGRect(x: sx, y: waveTop, width: onePx, height: waveHeight))
                    ctx.setFillColor(rulerMinorTick)
                    ctx.fill(CGRect(x: sx, y: waveTop - 3, width: onePx, height: 3))
                    if showSixteenthLabels && barIndex >= 0 {
                        let text = NSAttributedString(string: "\(barIndex + 1).\(beatInBar + 1).\(sub + 1)", attributes: minorAttrs)
                        let textSize = text.size()
                        let drawX = sx + 4
                        if drawX > lastLabelRight + 6 && drawX + textSize.width < width - 4 {
                            text.draw(at: CGPoint(x: drawX, y: max(2, (waveTop - textSize.height) * 0.5 - 0.5)))
                            lastLabelRight = drawX + textSize.width
                        }
                    }
                }
            }
        }
    }

    private static func drawTimeGrid(ctx: CGContext, visible: Range<Double>,
                                     width: CGFloat, waveTop: CGFloat, waveHeight: CGFloat,
                                     onePx: CGFloat, snap: (CGFloat) -> CGFloat,
                                     sampleRate: Double, frameToX: (Double) -> CGFloat,
                                     majorAttrs: [NSAttributedString.Key: Any]) {
        let startSec = max(visible.lowerBound / sampleRate, 0)
        let endSec = visible.upperBound / sampleRate
        let visibleSec = (visible.upperBound - visible.lowerBound) / sampleRate
        guard visibleSec > 0 else { return }

        let targetPxPerTick: CGFloat = 95
        let targetSec = visibleSec * Double(targetPxPerTick / max(width, 1))
        let candidates: [Double] = [
            0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.25, 0.5,
            1, 2, 5, 10, 15, 30, 60, 120, 300,
        ]
        let majorStep = candidates.first(where: { $0 >= targetSec }) ?? 300
        let minorDivisions = (majorStep == 0.25 || majorStep == 0.5 || majorStep == 5 || majorStep == 15) ? 5 : 4
        let minorStep = majorStep / Double(minorDivisions)

        let majorLineColor = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.075).cgColor
        let rulerMajorTick = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.30).cgColor
        let rulerMinorTick = NSColor(srgbRed: 0.937, green: 0.918, blue: 0.882, alpha: 0.14).cgColor

        let firstMinor = Int(floor(startSec / minorStep))
        let lastMinor = Int(ceil(endSec / minorStep))
        var lastLabelRight: CGFloat = -100

        for stepIdx in max(firstMinor, 0)...max(lastMinor, 0) {
            let sec = Double(stepIdx) * minorStep
            let x = snap(frameToX(sec * sampleRate))
            guard x >= -2 && x <= width + 2 else { continue }
            if stepIdx % minorDivisions == 0 {
                ctx.setFillColor(majorLineColor)
                ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))
                ctx.setFillColor(rulerMajorTick)
                ctx.fill(CGRect(x: x, y: waveTop - 7, width: onePx, height: 7))

                let label = NSAttributedString(string: DeckFormatting.rulerTime(sec, step: majorStep), attributes: majorAttrs)
                let labelSize = label.size()
                let drawX = x + 4
                if drawX > lastLabelRight + 8 && drawX + labelSize.width < width - 4 {
                    label.draw(at: CGPoint(x: drawX, y: max(2, (waveTop - labelSize.height) * 0.5 - 0.5)))
                    lastLabelRight = drawX + labelSize.width
                }
            } else {
                ctx.setFillColor(rulerMinorTick)
                ctx.fill(CGRect(x: x, y: waveTop - 4, width: onePx, height: 4))
            }
        }
    }

    // MARK: - Slice Alternating Tints & Dim Veils

    static func renderSliceTints(visible: Range<Double>, size: CGSize, scale: CGFloat,
                                 rulerHeight: CGFloat, selection: Range<Int>?,
                                 slices: [Range<Int>]) -> CGImage? {
        let s = max(scale, 1)
        let pw = max(Int((size.width * s).rounded()), 1)
        let ph = max(Int((size.height * s).rounded()), 1)
        let span = visible.upperBound - visible.lowerBound
        guard span > 0 else { return nil }
        guard let ctx = CGContext(
            data: nil, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: pw * 4,
            space: colorSpace,
            bitmapInfo: rgbaBitmapInfo.rawValue
        ) else { return nil }

        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: s, y: -s)

        let width = size.width
        let waveTop = (rulerHeight * s).rounded() / s
        let waveHeight = max(size.height - waveTop, 1)
        let frameToX: (Int) -> CGFloat = { frame in
            CGFloat((Double(frame) - visible.lowerBound) / span) * width
        }

        // Dim regions outside the active selection so the selected region stands forward.
        if let selection {
            let leftX = min(max(frameToX(selection.lowerBound), 0), width)
            let rightX = min(max(frameToX(selection.upperBound), 0), width)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
            if leftX > 0 {
                ctx.fill(CGRect(x: 0, y: waveTop, width: leftX, height: waveHeight))
            }
            if rightX < width {
                ctx.fill(CGRect(x: rightX, y: waveTop, width: width - rightX, height: waveHeight))
            }
        }

        // Alternate a very faint tint across slices when more than one slice exists.
        if slices.count > 1 {
            let oddTint = NSColor(srgbRed: 0.953, green: 0.922, blue: 0.863, alpha: 0.042).cgColor
            let evenTint = NSColor(srgbRed: 0.949, green: 0.651, blue: 0.353, alpha: 0.022).cgColor
            for (index, slice) in slices.enumerated() {
                let x0 = max(frameToX(slice.lowerBound), 0)
                let x1 = min(frameToX(slice.upperBound), width)
                guard x1 > x0 else { continue }
                ctx.setFillColor(index.isMultiple(of: 2) ? oddTint : evenTint)
                ctx.fill(CGRect(x: x0, y: waveTop, width: x1 - x0, height: waveHeight))
            }
        }

        return ctx.makeImage()
    }

    // MARK: - Slice Markers & Numbered Flags

    struct FlagHitBox {
        let index: Int
        let markerID: UUID? // nil for Slice 1 start flag
        let sliceRange: Range<Int>?
        let rect: CGRect
        let lineX: CGFloat
    }

    static func renderMarkers(visible: Range<Double>, size: CGSize, scale: CGFloat,
                              rulerHeight: CGFloat, selection: Range<Int>?,
                              markers: [SliceMarker], slices: [Range<Int>],
                              hoveredMarkerID: UUID?, hoveredStartFlag: Bool,
                              soundingSliceIndex: Int?,
                              selectedSliceIndex: Int? = nil) -> (image: CGImage?, hitBoxes: [FlagHitBox]) {
        let s = max(scale, 1)
        let pw = max(Int((size.width * s).rounded()), 1)
        let ph = max(Int((size.height * s).rounded()), 1)
        let span = visible.upperBound - visible.lowerBound
        guard span > 0 else { return (nil, []) }
        guard let ctx = CGContext(
            data: nil, width: pw, height: ph,
            bitsPerComponent: 8, bytesPerRow: pw * 4,
            space: colorSpace,
            bitmapInfo: rgbaBitmapInfo.rawValue
        ) else { return (nil, []) }

        ctx.translateBy(x: 0, y: CGFloat(ph))
        ctx.scaleBy(x: s, y: -s)

        let width = size.width
        let onePx = 1 / s
        let snap: (CGFloat) -> CGFloat = { ($0 * s).rounded() / s }
        let waveTop = snap(rulerHeight)
        let waveHeight = max(size.height - waveTop, 1)
        let flagHeight: CGFloat = 17
        let frameToX: (Int) -> CGFloat = { frame in
            CGFloat((Double(frame) - visible.lowerBound) / span) * width
        }

        let activeRegion = selection
        var hitBoxes: [FlagHitBox] = []

        // Build lookup from marker frame -> slice index (1-based: Slice 2 starts at first marker in activeRegion).
        var sliceNumberByMarkerID: [UUID: (number: Int, range: Range<Int>)] = [:]
        if slices.count > 1 {
            for (sliceIdx, sliceRange) in slices.enumerated() where sliceIdx > 0 {
                if let marker = markers.first(where: { $0.frame == sliceRange.lowerBound }) {
                    sliceNumberByMarkerID[marker.id] = (sliceIdx + 1, sliceRange)
                }
            }
        }

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let flagFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)

        func drawFlag(number: Int, x: CGFloat, maxWidth: CGFloat, isSounding: Bool,
                      isSelected: Bool, isHovered: Bool, isStartAnchor: Bool) -> CGRect {
            let title = "\(number)"
            let textColor: NSColor = isSounding
                ? NSColor(hex: 0xF3EBDC)
                : isHovered
                    ? NSColor(hex: 0x141211)
                    : isSelected
                        ? NSColor(hex: 0xFFFFFF)
                        : NSColor(hex: 0xEFEAE1)
            let attrs: [NSAttributedString.Key: Any] = [.font: flagFont, .foregroundColor: textColor]
            let textSize = (title as NSString).size(withAttributes: attrs)
            let naturalWidth = max(ceil(textSize.width) + 10, 18)
            let flagW = min(naturalWidth, max(maxWidth, 14))
            let rect = CGRect(x: x, y: waveTop, width: flagW, height: flagHeight)

            let bgColor: NSColor
            let borderColor: NSColor
            if isSounding {
                bgColor = NSColor(hex: 0xEC4949)
                borderColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.65)
            } else if isHovered {
                bgColor = NSColor(hex: 0xF2A65A)
                borderColor = NSColor(hex: 0xF3EBDC).withAlphaComponent(0.45)
            } else if isSelected {
                bgColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.36)
                borderColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.95)
            } else if isStartAnchor {
                bgColor = NSColor(srgbRed: 0.27, green: 0.16, blue: 0.16, alpha: 0.94)
                borderColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.75)
            } else {
                bgColor = NSColor(srgbRed: 0.20, green: 0.185, blue: 0.172, alpha: 0.94)
                borderColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.65)
            }

            // Clean chamfered hardware tab (flat left/top, subtly rounded bottom-right).
            let path = CGMutablePath()
            let r: CGFloat = 3
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.maxX - r, y: rect.maxY), radius: r)
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(bgColor.cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setStrokeColor(borderColor.cgColor)
            ctx.setLineWidth(onePx)
            ctx.strokePath()
            ctx.restoreGState()

            if flagW >= textSize.width + 4 {
                let textPoint = CGPoint(
                    x: rect.minX + (rect.width - textSize.width) * 0.5,
                    y: rect.minY + (rect.height - textSize.height) * 0.5 - 0.5
                )
                (title as NSString).draw(at: textPoint, withAttributes: attrs)
            }
            return rect
        }

        // Draw Slice 1 anchor flag whenever there are slices inside the active region.
        if slices.count > 1, let firstSlice = slices.first {
            let x = snap(frameToX(firstSlice.lowerBound))
            let nextX = snap(frameToX(firstSlice.upperBound))
            if x >= -28 && x <= width + 4 {
                let isSounding = soundingSliceIndex == 0
                let isSelected = selectedSliceIndex == 0
                if selection == nil || hoveredStartFlag || isSounding || isSelected {
                    let lineColor: CGColor = isSounding
                        ? NSColor(hex: 0xEC4949).withAlphaComponent(0.95).cgColor
                        : (hoveredStartFlag || isSelected)
                            ? NSColor(hex: 0xF2A65A).withAlphaComponent(0.95).cgColor
                            : NSColor(hex: 0xEC4949).withAlphaComponent(0.65).cgColor
                    ctx.setFillColor(lineColor)
                    ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))
                }
                let flagRect = drawFlag(number: 1, x: x, maxWidth: max(nextX - x - 1, 14),
                                        isSounding: isSounding, isSelected: isSelected,
                                        isHovered: hoveredStartFlag, isStartAnchor: true)
                hitBoxes.append(FlagHitBox(index: 0, markerID: nil, sliceRange: firstSlice,
                                           rect: flagRect, lineX: x))
            }
        }

        // Draw every slice marker line and flag.
        for marker in markers {
            let x = snap(frameToX(marker.frame))
            guard x >= -32 && x <= width + 32 else { continue }
            let sliceInfo = sliceNumberByMarkerID[marker.id]
            let isInRegion: Bool = {
                if let activeRegion { return marker.frame > activeRegion.lowerBound && marker.frame < activeRegion.upperBound }
                return true
            }()
            let isHovered = hoveredMarkerID == marker.id
            let isSounding = sliceInfo.map { soundingSliceIndex == $0.number - 1 } ?? false
            let isSelected = sliceInfo.map { selectedSliceIndex == $0.number - 1 } ?? false

            let lineColor: CGColor
            if isSounding {
                lineColor = NSColor(hex: 0xEC4949).withAlphaComponent(0.95).cgColor
            } else if isHovered || isSelected {
                lineColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.95).cgColor
            } else if isInRegion {
                lineColor = NSColor(hex: 0xF2A65A).withAlphaComponent(0.55).cgColor
            } else {
                lineColor = NSColor(hex: 0xEFEAE1).withAlphaComponent(0.22).cgColor
            }

            ctx.setFillColor(lineColor)
            ctx.fill(CGRect(x: x, y: waveTop, width: onePx, height: waveHeight))

            if let info = sliceInfo {
                let nextX = snap(frameToX(info.range.upperBound))
                let flagRect = drawFlag(number: info.number, x: x, maxWidth: max(nextX - x - 1, 14),
                                        isSounding: isSounding, isSelected: isSelected,
                                        isHovered: isHovered, isStartAnchor: false)
                hitBoxes.append(FlagHitBox(index: info.number - 1, markerID: marker.id,
                                           sliceRange: info.range, rect: flagRect, lineX: x))
            } else {
                // Dimmed marker outside active selection: small grab tab so it remains editable.
                let tabRect = CGRect(x: x - 4, y: waveTop, width: 9, height: 10)
                ctx.setFillColor((isHovered ? NSColor(hex: 0xF2A65A) : NSColor(srgbRed: 0.25, green: 0.23, blue: 0.21, alpha: 0.85)).cgColor)
                ctx.fill(tabRect)
                hitBoxes.append(FlagHitBox(index: -1, markerID: marker.id, sliceRange: nil,
                                           rect: tabRect, lineX: x))
            }
        }

        NSGraphicsContext.restoreGraphicsState()
        return (ctx.makeImage(), hitBoxes)
    }
}
