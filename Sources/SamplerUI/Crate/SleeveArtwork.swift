import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SamplerCore

/// Resolved cover image and extracted vinyl-label color for one record sleeve.
struct ResolvedSleeveArt: Sendable {
    let image: CGImage
    let dominantColor: CGColor
}

/// Off-main thumbnail loader (ImageIO) and deterministic procedural cover generator for
/// artless sleeves, backed by a bounded NSCache.
@MainActor
final class SleeveArtworkStore {
    static let shared = SleeveArtworkStore()

    private final class Box: NSObject {
        let art: ResolvedSleeveArt
        init(_ art: ResolvedSleeveArt) { self.art = art }
    }

    private let cache: NSCache<NSString, Box> = {
        let c = NSCache<NSString, Box>()
        c.countLimit = 64
        c.totalCostLimit = 64 * 1024 * 1024
        return c
    }()

    private var inFlight: [String: Task<ResolvedSleeveArt?, Never>] = [:]

    func cachedArt(for sleeve: RecordSleeve, pixelSize: Int) -> ResolvedSleeveArt? {
        cache.object(forKey: cacheKey(sleeve: sleeve, pixelSize: pixelSize) as NSString)?.art
    }

    /// Returns any already-decoded bucket (preferring 640 then 384) so 1x and Retina
    /// drag previews and miniature rows never fall back to blank placeholders.
    func cachedArtAnySize(for sleeve: RecordSleeve) -> ResolvedSleeveArt? {
        cachedArt(for: sleeve, pixelSize: 640) ?? cachedArt(for: sleeve, pixelSize: 384)
    }

    func art(for sleeve: RecordSleeve, pixelSize: Int) async -> ResolvedSleeveArt? {
        let bucket = Self.bucketSize(for: pixelSize)
        let key = cacheKey(sleeve: sleeve, bucket: bucket)
        if let hit = cache.object(forKey: key as NSString) {
            return hit.art
        }
        if let existing = inFlight[key] {
            return await existing.value
        }
        let coverURL = sleeve.coverURL
        let source = sleeve.source
        let primaryBPM = sleeve.assets.first?.bpm
        let primaryKey = sleeve.assets.first?.key
        let assetCount = sleeve.assets.count
        let task = Task.detached(priority: .userInitiated) { () -> ResolvedSleeveArt? in
            if let coverURL, let cgImage = Self.loadThumbnail(url: coverURL, maxPixelSize: bucket) {
                let dominant = Self.extractDominantColor(from: cgImage)
                return ResolvedSleeveArt(image: cgImage, dominantColor: dominant)
            }
            return ArtlessSleeveRenderer.render(
                source: source,
                pixelSize: bucket,
                bpm: primaryBPM,
                key: primaryKey,
                sampleCount: assetCount
            )
        }
        inFlight[key] = task
        let result = await task.value
        if inFlight[key] == task {
            inFlight[key] = nil
        }
        if let result {
            let cost = result.image.width * result.image.height * 4
            cache.setObject(Box(result), forKey: key as NSString, cost: cost)
        }
        return result
    }

    func loadArt(for sleeve: RecordSleeve, pixelSize: Int, completion: @escaping @MainActor (ResolvedSleeveArt) -> Void) {
        let bucket = Self.bucketSize(for: pixelSize)
        let key = cacheKey(sleeve: sleeve, bucket: bucket)
        if let hit = cache.object(forKey: key as NSString) {
            completion(hit.art)
            return
        }
        Task { @MainActor in
            if let resolved = await self.art(for: sleeve, pixelSize: bucket) {
                completion(resolved)
            }
        }
    }

    private static func bucketSize(for pixelSize: Int) -> Int {
        pixelSize <= 384 ? 384 : 640
    }

    private func cacheKey(sleeve: RecordSleeve, pixelSize: Int) -> String {
        cacheKey(sleeve: sleeve, bucket: Self.bucketSize(for: pixelSize))
    }

    private func cacheKey(sleeve: RecordSleeve, bucket: Int) -> String {
        if let coverURL = sleeve.coverURL {
            return "\(sleeve.id)|cover:\(coverURL.lastPathComponent)|\(bucket)"
        }
        let bpmPart = sleeve.assets.first?.bpm.flatMap { ($0.isFinite && $0 > 0) ? String(format: "%.1f", $0) : nil } ?? "-"
        let keyPart = sleeve.assets.first?.key?.camelot ?? "-"
        return "\(sleeve.id)|gen:\(sleeve.assets.count):\(bpmPart):\(keyPart)|\(bucket)"
    }

    private nonisolated static func loadThumbnail(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Samples a 16x16 downsample and picks the most characteristic printable hue for the
    /// vinyl center label, falling back to warm amber/ochre for pure monochrome covers.
    nonisolated static func extractDominantColor(from image: CGImage) -> CGColor {
        let size = 16
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return CGColor(srgbRed: 0.78, green: 0.56, blue: 0.34, alpha: 1)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))

        var bestScore = -1.0
        var bestR = 0.75, bestG = 0.55, bestB = 0.35
        var avgR = 0.0, avgG = 0.0, avgB = 0.0
        let count = Double(size * size)

        // 12 hue buckets weighted by saturation & mid-range luminance so vibrant cover accents win.
        var bucketWeight = [Double](repeating: 0, count: 12)
        var bucketR = [Double](repeating: 0, count: 12)
        var bucketG = [Double](repeating: 0, count: 12)
        var bucketB = [Double](repeating: 0, count: 12)

        for i in 0..<(size * size) {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            avgR += r; avgG += g; avgB += b
            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let sat = maxC > 0.001 ? delta / maxC : 0
            guard delta > 0.08, lum > 0.10, lum < 0.92 else { continue }
            var hue: Double
            if maxC == r { hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if maxC == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            if hue < 0 { hue += 6 }
            let idx = min(Int(hue * 2), 11)
            let w = sat * (1.0 - abs(lum - 0.52))
            bucketWeight[idx] += w
            bucketR[idx] += r * w
            bucketG[idx] += g * w
            bucketB[idx] += b * w
        }

        for idx in 0..<12 where bucketWeight[idx] > bestScore {
            bestScore = bucketWeight[idx]
            bestR = bucketR[idx] / bucketWeight[idx]
            bestG = bucketG[idx] / bucketWeight[idx]
            bestB = bucketB[idx] / bucketWeight[idx]
        }

        if bestScore < 0.5 {
            bestR = avgR / count
            bestG = avgG / count
            bestB = avgB / count
            let lum = 0.2126 * bestR + 0.7152 * bestG + 0.0722 * bestB
            if lum < 0.22 {
                // Dark monochrome covers get a warm archival cream-ochre label.
                bestR = 0.80; bestG = 0.74; bestB = 0.64
            }
        }
        return CGColor(srgbRed: bestR, green: bestG, blue: bestB, alpha: 1)
    }
}

/// Thread-safe Core Text text drawing for off-main bitmap rendering (sleeves, vinyl labels, divider tabs).
enum CoreTextCanvas {
    enum FontKind {
        case systemMedium
        case systemSemibold
        case systemBold
        case monoMedium
        case monoSemibold
        case monoBold
        case handwritten
    }

    enum Alignment {
        case left
        case center
        case right
    }

    nonisolated static func font(_ kind: FontKind, size: CGFloat) -> CTFont {
        switch kind {
        case .systemMedium:
            return systemFont(size: size, weight: 0.23)
        case .systemSemibold:
            return systemFont(size: size, weight: 0.30)
        case .systemBold:
            return systemFont(size: size, weight: 0.40)
        case .monoMedium:
            return firstAvailableFont(["SFMono-Medium", "Menlo-Regular", "Courier"], size: size)
                ?? CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil)
                ?? CTFontCreateWithName("Menlo-Regular" as CFString, size, nil)
        case .monoSemibold:
            return firstAvailableFont(["SFMono-Semibold", "Menlo-Bold", "Courier-Bold"], size: size)
                ?? CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil)
                ?? CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        case .monoBold:
            return firstAvailableFont(["SFMono-Bold", "Menlo-Bold", "Courier-Bold"], size: size)
                ?? CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil)
                ?? CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        case .handwritten:
            if let chosen = firstAvailableFont(["Noteworthy-Bold", "BradleyHandITCTT-Bold", "MarkerFelt-Thin"], size: size) {
                return chosen
            }
            let base = systemFont(size: size, weight: 0.23)
            return CTFontCreateCopyWithSymbolicTraits(base, size, nil, .traitItalic, .traitItalic) ?? base
        }
    }

    nonisolated static func draw(
        _ string: String,
        in ctx: CGContext,
        rect: CGRect,
        font: CTFont,
        color: CGColor,
        alignment: Alignment,
        maxLines: Int = 1,
        truncation: CTLineTruncationType = .middle
    ) {
        guard !string.isEmpty, rect.width > 1, rect.height > 1 else { return }

        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.textMatrix = .identity

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color,
        ]

        if maxLines <= 1 {
            let line = makeSingleLine(string, attrs: attrs, maxWidth: rect.width, truncation: truncation)
            drawSingleLine(line, in: ctx, rect: rect, alignment: alignment)
        } else {
            drawMultiline(string, attrs: attrs, in: ctx, rect: rect, alignment: alignment, maxLines: maxLines)
        }

        ctx.restoreGState()
    }

    private nonisolated static func makeSingleLine(
        _ string: String,
        attrs: [CFString: Any],
        maxWidth: CGFloat,
        truncation: CTLineTruncationType
    ) -> CTLine {
        let attrString = CFAttributedStringCreate(nil, string as CFString, attrs as CFDictionary)!
        let rawLine = CTLineCreateWithAttributedString(attrString)
        let width = CGFloat(CTLineGetTypographicBounds(rawLine, nil, nil, nil))
        guard width > maxWidth else { return rawLine }
        let tokenAttr = CFAttributedStringCreate(nil, "…" as CFString, attrs as CFDictionary)!
        let tokenLine = CTLineCreateWithAttributedString(tokenAttr)
        return CTLineCreateTruncatedLine(rawLine, Double(maxWidth), truncation, tokenLine) ?? rawLine
    }

    private nonisolated static func drawSingleLine(
        _ line: CTLine,
        in ctx: CGContext,
        rect: CGRect,
        alignment: Alignment
    ) {
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let x: CGFloat
        switch alignment {
        case .left: x = rect.minX
        case .center: x = rect.minX + (rect.width - width) * 0.5
        case .right: x = rect.maxX - width
        }
        let baselineY = rect.midY - (ascent - descent) * 0.5
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
    }

    private nonisolated static func drawMultiline(
        _ string: String,
        attrs: [CFString: Any],
        in ctx: CGContext,
        rect: CGRect,
        alignment: Alignment,
        maxLines: Int
    ) {
        var ctAlign: CTTextAlignment = switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        var lineBreak: CTLineBreakMode = .byWordWrapping
        let paragraph = withUnsafePointer(to: &ctAlign) { alignPtr in
            withUnsafePointer(to: &lineBreak) { breakPtr in
                var settings = [
                    CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: alignPtr),
                    CTParagraphStyleSetting(spec: .lineBreakMode, valueSize: MemoryLayout<CTLineBreakMode>.size, value: breakPtr),
                ]
                return CTParagraphStyleCreate(&settings, settings.count)
            }
        }

        var fullAttrs = attrs
        fullAttrs[kCTParagraphStyleAttributeName] = paragraph
        let fullAttrStr = CFAttributedStringCreate(nil, string as CFString, fullAttrs as CFDictionary)!
        let totalLength = CFAttributedStringGetLength(fullAttrStr)
        let framesetter = CTFramesetterCreateWithAttributedString(fullAttrStr)

        // Layout inside a generously tall rect so CTFramesetter can compute all candidate lines,
        // then render up to `maxLines` centered vertically inside `rect`.
        let layoutHeight = max(rect.height * 4, 256)
        let layoutPath = CGPath(rect: CGRect(x: 0, y: 0, width: rect.width, height: layoutHeight), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), layoutPath, nil)
        let cfLines = CTFrameGetLines(frame)
        let lineCount = CFArrayGetCount(cfLines)
        guard lineCount > 0 else { return }

        let visibleCount = min(lineCount, maxLines)
        var renderLines: [CTLine] = []
        renderLines.reserveCapacity(visibleCount)

        for idx in 0..<visibleCount {
            let line = unsafeBitCast(CFArrayGetValueAtIndex(cfLines, idx), to: CTLine.self)
            let range = CTLineGetStringRange(line)
            let isLastVisible = (idx == visibleCount - 1)
            let hasOverflow = (range.location + range.length) < totalLength
            if isLastVisible && hasOverflow {
                let tailRange = CFRange(location: range.location, length: totalLength - range.location)
                let tailAttr = CFAttributedStringCreateWithSubstring(nil, fullAttrStr, tailRange)!
                let tailLine = CTLineCreateWithAttributedString(tailAttr)
                let tokenAttr = CFAttributedStringCreate(nil, "…" as CFString, attrs as CFDictionary)!
                let tokenLine = CTLineCreateWithAttributedString(tokenAttr)
                renderLines.append(CTLineCreateTruncatedLine(tailLine, Double(rect.width), .end, tokenLine) ?? line)
            } else {
                renderLines.append(line)
            }
        }

        struct MeasuredLine {
            let line: CTLine
            let width: CGFloat
            let ascent: CGFloat
            let descent: CGFloat
            let leading: CGFloat
        }

        var measured: [MeasuredLine] = []
        measured.reserveCapacity(renderLines.count)
        for line in renderLines {
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            measured.append(MeasuredLine(line: line, width: width, ascent: ascent, descent: descent, leading: max(leading, 1.5)))
        }

        let totalHeight = measured.enumerated().reduce(CGFloat(0)) { sum, pair in
            let item = pair.element
            let gap = pair.offset == measured.count - 1 ? 0 : item.leading
            return sum + item.ascent + item.descent + gap
        }
        var cursorTopY = rect.midY + totalHeight * 0.5

        for item in measured {
            let baselineY = cursorTopY - item.ascent
            let x: CGFloat
            switch alignment {
            case .left: x = rect.minX
            case .center: x = rect.minX + (rect.width - item.width) * 0.5
            case .right: x = rect.maxX - item.width
            }
            ctx.textPosition = CGPoint(x: x, y: baselineY)
            CTLineDraw(item.line, ctx)
            cursorTopY = baselineY - item.descent - item.leading
        }
    }

    private nonisolated static func systemFont(size: CGFloat, weight: CGFloat) -> CTFont {
        let base = CTFontCreateUIFontForLanguage(.system, size, nil)
            ?? CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        let baseDesc = CTFontCopyFontDescriptor(base)
        let traits: [CFString: Any] = [kCTFontWeightTrait: weight]
        let desc = CTFontDescriptorCreateCopyWithAttributes(baseDesc, [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(desc, size, nil)
    }

    private nonisolated static func firstAvailableFont(_ names: [String], size: CGFloat) -> CTFont? {
        for name in names {
            let desc = CTFontDescriptorCreateWithNameAndSize(name as CFString, size)
            if let matched = CTFontDescriptorCreateMatchingFontDescriptor(desc, nil) {
                return CTFontCreateWithFontDescriptor(matched, size, nil)
            }
        }
        return nil
    }
}

/// Deterministic, collector-grade artwork for sleeves without embedded covers.
/// Three curated series: White Label (imported), Acetate Dubplate (recorded), VS-16 Graphite (factory).
enum ArtlessSleeveRenderer {
    nonisolated static func render(
        source: SourceInfo,
        pixelSize: Int,
        bpm: Double?,
        key: MusicalKey?,
        sampleCount: Int
    ) -> ResolvedSleeveArt? {
        let side = max(pixelSize, 256)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let size = CGFloat(side)
        let seed = CrateHash.fnv1a(source.originalFileName ?? source.title)
        let labelColor: CGColor

        switch source.kind {
        case .imported:
            labelColor = drawWhiteLabel(in: ctx, size: size, source: source, seed: seed, bpm: bpm, key: key)
        case .recorded:
            labelColor = drawAcetate(in: ctx, size: size, source: source, seed: seed, bpm: bpm)
        case .factory:
            labelColor = drawFactorySleeve(in: ctx, size: size, source: source, seed: seed, sampleCount: sampleCount)
        case .song:
            // Fallback for a song whose cover failed to download or decode: warm archival press sleeve.
            labelColor = drawWhiteLabel(in: ctx, size: size, source: source, seed: seed, bpm: bpm, key: key)
        }

        guard let image = ctx.makeImage() else { return nil }
        return ResolvedSleeveArt(image: image, dominantColor: labelColor)
    }

    // MARK: 1. White Label (Imported Files)

    private nonisolated static func drawWhiteLabel(
        in ctx: CGContext,
        size: CGFloat,
        source: SourceInfo,
        seed: UInt64,
        bpm: Double?,
        key: MusicalKey?
    ) -> CGColor {
        // Heavy die-cut archival disco-bag jacket in muted, hash-picked club cardstock.
        let jackets: [(CGFloat, CGFloat, CGFloat)] = [
            (0.16, 0.15, 0.14), // warm charcoal
            (0.22, 0.21, 0.19), // raw stone-graphite
            (0.19, 0.22, 0.20), // muted slate-olive
            (0.24, 0.19, 0.17), // worn terracotta-brown
            (0.16, 0.19, 0.23), // faded midnight-navy
            (0.76, 0.72, 0.65), // heavy unbleached kraft
        ]
        let jacket = jackets[Int(seed % UInt64(jackets.count))]
        let isLightJacket = (0.21 * jacket.0 + 0.72 * jacket.1 + 0.07 * jacket.2) > 0.5

        ctx.setFillColor(CGColor(srgbRed: jacket.0, green: jacket.1, blue: jacket.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))

        // Subtle cardboard fiber grain.
        drawPaperGrain(in: ctx, size: size, seed: seed, strength: 0.045)

        // Subtle outer jacket perimeter seam & subtle corner index sticker.
        let inset = size * 0.032
        ctx.setStrokeColor(CGColor(srgbRed: isLightJacket ? 0.2 : 1, green: isLightJacket ? 0.18 : 0.96, blue: isLightJacket ? 0.16 : 0.9, alpha: 0.09))
        ctx.setLineWidth(max(1, size * 0.003))
        ctx.stroke(CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2))

        // Die-cut center window exposing a rim of dark grooved vinyl and the bright white paper label.
        let center = CGPoint(x: size * 0.5, y: size * 0.5)
        let holeRadius = size * 0.305
        let labelRadius = size * 0.275

        // Inner bevel shadow cast by the cardboard cutout onto the record inside.
        ctx.saveGState()
        ctx.addArc(center: center, radius: holeRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.clip()

        // Dark vinyl peek ring around the center sticker.
        ctx.setFillColor(CGColor(srgbRed: 0.06, green: 0.06, blue: 0.06, alpha: 1))
        ctx.fill(CGRect(x: center.x - holeRadius, y: center.y - holeRadius, width: holeRadius * 2, height: holeRadius * 2))
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09))
        ctx.setLineWidth(max(1, size * 0.002))
        for step in 1...4 {
            let r = labelRadius + (holeRadius - labelRadius) * CGFloat(step) / 5.0
            ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
        }

        // Warm matte white paper center sticker.
        let paperColor = CGColor(srgbRed: 0.94, green: 0.91, blue: 0.85, alpha: 1)
        ctx.setFillColor(paperColor)
        ctx.addArc(center: center, radius: labelRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        // Subtle pressing indentation ring on the white label.
        ctx.setStrokeColor(CGColor(srgbRed: 0.35, green: 0.31, blue: 0.26, alpha: 0.16))
        ctx.setLineWidth(max(1, size * 0.003))
        ctx.addArc(center: center, radius: labelRadius * 0.52, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Rubber-stamped ink color (deterministic archival stamp ink: vermilion, Prussian blue, charcoal, forest).
        let stampInks: [(CGFloat, CGFloat, CGFloat)] = [
            (0.76, 0.21, 0.18), // stamp red
            (0.15, 0.24, 0.44), // rubber-stamp indigo
            (0.16, 0.15, 0.14), // carbon black
            (0.17, 0.36, 0.27), // studio green
        ]
        let ink = stampInks[Int((seed >> 8) % UInt64(stampInks.count))]
        let stampColor = CGColor(srgbRed: ink.0, green: ink.1, blue: ink.2, alpha: 0.88)
        let secondaryInk = CGColor(srgbRed: ink.0, green: ink.1, blue: ink.2, alpha: 0.62)

        // Slightly tilted hand-stamped typography & deterministic stamp emblem.
        let tilt = CGFloat((CrateHash.unit(seed, salt: 3) - 0.5) * 0.14)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: tilt)

        // Deterministic geometric registration mark at top of white label.
        let motif = Int((seed >> 16) % 4)
        ctx.setStrokeColor(stampColor)
        ctx.setFillColor(stampColor)
        ctx.setLineWidth(max(1.2, size * 0.0045))
        switch motif {
        case 0:
            // Boxed "WHITE LABEL" stamp frame.
            let box = CGRect(x: -labelRadius * 0.55, y: labelRadius * 0.30, width: labelRadius * 1.10, height: labelRadius * 0.28)
            ctx.stroke(box)
        case 1:
            // Three parallel registration bars.
            for b in 0..<3 {
                let y = labelRadius * (0.34 + CGFloat(b) * 0.09)
                let w = labelRadius * (0.9 - CGFloat(b) * 0.18)
                ctx.fill(CGRect(x: -w / 2, y: y, width: w, height: max(1.5, size * 0.006)))
            }
        case 2:
            // Dotted/concentric stamp seal on top of label.
            let sealCenter = CGPoint(x: 0, y: labelRadius * 0.46)
            ctx.addArc(center: sealCenter, radius: labelRadius * 0.16, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.addArc(center: sealCenter, radius: labelRadius * 0.10, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
        default:
            // Twin horizontal stamp rules framing the title.
            ctx.fill(CGRect(x: -labelRadius * 0.66, y: labelRadius * 0.56, width: labelRadius * 1.32, height: max(1.5, size * 0.005)))
            ctx.fill(CGRect(x: -labelRadius * 0.66, y: labelRadius * 0.28, width: labelRadius * 1.32, height: max(1.5, size * 0.005)))
        }

        // Stamped catalog code & title on the label.
        let catalog = CrateHash.catalogCode(for: source)
        let displayName = cleanDisplayName(source.title)
        CoreTextCanvas.draw(
            catalog,
            in: ctx,
            rect: CGRect(x: -labelRadius * 0.75, y: labelRadius * 0.32, width: labelRadius * 1.5, height: labelRadius * 0.24),
            font: CoreTextCanvas.font(.monoBold, size: size * 0.032),
            color: stampColor,
            alignment: .center,
            truncation: .end
        )
        CoreTextCanvas.draw(
            displayName,
            in: ctx,
            rect: CGRect(x: -labelRadius * 0.80, y: -labelRadius * 0.54, width: labelRadius * 1.60, height: labelRadius * 0.38),
            font: CoreTextCanvas.font(.monoSemibold, size: size * 0.034),
            color: stampColor,
            alignment: .center,
            maxLines: 2
        )
        var metaParts: [String] = []
        if let bpm, bpm.isFinite, bpm > 0 { metaParts.append("\(Int(bpm.rounded())) BPM") }
        if let key { metaParts.append(key.camelot) }
        if metaParts.isEmpty { metaParts.append("45 / 33 RPM") }
        CoreTextCanvas.draw(
            metaParts.joined(separator: " · "),
            in: ctx,
            rect: CGRect(x: -labelRadius * 0.65, y: -labelRadius * 0.72, width: labelRadius * 1.30, height: labelRadius * 0.18),
            font: CoreTextCanvas.font(.monoMedium, size: size * 0.023),
            color: secondaryInk,
            alignment: .center,
            truncation: .end
        )
        ctx.restoreGState()

        // Inner die-cut cast shadow from top edge of window.
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.55))
        ctx.setLineWidth(max(2, size * 0.012))
        ctx.addArc(center: CGPoint(x: center.x, y: center.y - size * 0.004), radius: holeRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()

        // Crisp die-cut bevel lip on the cardboard cutout.
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.96, blue: 0.90, alpha: isLightJacket ? 0.35 : 0.14))
        ctx.setLineWidth(max(1, size * 0.003))
        ctx.addArc(center: center, radius: holeRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Center spindle hole.
        ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.08, blue: 0.08, alpha: 1))
        ctx.addArc(center: center, radius: size * 0.024, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        // Corner archive sticker at top-left of outer sleeve so the title is also visible while stacked in the crate.
        let stickerRect = CGRect(x: size * 0.07, y: size * 0.84, width: size * 0.58, height: size * 0.095)
        ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.90, blue: 0.84, alpha: 0.95))
        ctx.fill(stickerRect)
        ctx.setFillColor(stampColor)
        ctx.fill(CGRect(x: stickerRect.minX, y: stickerRect.minY, width: size * 0.014, height: stickerRect.height))
        CoreTextCanvas.draw(
            displayName,
            in: ctx,
            rect: CGRect(
                x: stickerRect.minX + size * 0.028,
                y: stickerRect.minY + size * 0.012,
                width: stickerRect.width - size * 0.044,
                height: stickerRect.height - size * 0.024
            ),
            font: CoreTextCanvas.font(.monoSemibold, size: size * 0.032),
            color: CGColor(srgbRed: 0.14, green: 0.13, blue: 0.12, alpha: 0.94),
            alignment: .left,
            truncation: .middle
        )

        return CGColor(srgbRed: 0.93, green: 0.90, blue: 0.84, alpha: 1)
    }

    // MARK: 2. Acetate / Dubplate (Microphone Takes)

    private nonisolated static func drawAcetate(
        in ctx: CGContext,
        size: CGFloat,
        source: SourceInfo,
        seed: UInt64,
        bpm: Double?
    ) -> CGColor {
        // Deep matte studio-mastering protective jacket.
        ctx.setFillColor(CGColor(srgbRed: 0.11, green: 0.11, blue: 0.115, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
        drawPaperGrain(in: ctx, size: size, seed: seed ^ 0x55AA, strength: 0.035)

        // Subtle technical corner crop marks.
        let m = size * 0.055
        let tick = size * 0.045
        ctx.setStrokeColor(CGColor(srgbRed: 0.78, green: 0.78, blue: 0.76, alpha: 0.22))
        ctx.setLineWidth(max(1, size * 0.0025))
        for (x, dx) in [(m, tick), (size - m, -tick)] {
            for (y, dy) in [(m, tick), (size - m, -tick)] {
                ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x + dx, y: y))
                ctx.move(to: CGPoint(x: x, y: y)); ctx.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        ctx.strokePath()

        // Top studio lacquer header strip (visible when stacked behind sleeves in the crate).
        let stripRect = CGRect(x: size * 0.07, y: size * 0.855, width: size * 0.86, height: size * 0.08)
        ctx.setFillColor(CGColor(srgbRed: 0.74, green: 0.74, blue: 0.72, alpha: 0.14))
        ctx.fill(stripRect)
        ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.29, blue: 0.29, alpha: 0.90))
        ctx.fill(CGRect(x: stripRect.minX, y: stripRect.minY, width: size * 0.012, height: stripRect.height))
        CoreTextCanvas.draw(
            source.title,
            in: ctx,
            rect: CGRect(
                x: stripRect.minX + size * 0.026,
                y: stripRect.minY + size * 0.010,
                width: stripRect.width * 0.70,
                height: stripRect.height - size * 0.020
            ),
            font: CoreTextCanvas.font(.systemMedium, size: size * 0.031),
            color: CGColor(srgbRed: 0.88, green: 0.87, blue: 0.84, alpha: 0.92),
            alignment: .left,
            truncation: .middle
        )
        CoreTextCanvas.draw(
            "ACETATE",
            in: ctx,
            rect: CGRect(
                x: stripRect.maxX - size * 0.21,
                y: stripRect.minY + size * 0.012,
                width: size * 0.19,
                height: stripRect.height - size * 0.024
            ),
            font: CoreTextCanvas.font(.monoSemibold, size: size * 0.024),
            color: CGColor(srgbRed: 0.92, green: 0.29, blue: 0.29, alpha: 0.9),
            alignment: .right,
            truncation: .end
        )

        // Large cutout exposing gleaming lacquer acetate + frosted metallic silver center sticker.
        let center = CGPoint(x: size * 0.5, y: size * 0.46)
        let cutRadius = size * 0.34
        let silverRadius = size * 0.285

        ctx.saveGState()
        ctx.addArc(center: center, radius: cutRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.clip()

        // Glossy black lacquer disc surround.
        ctx.setFillColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.045, alpha: 1))
        ctx.fill(CGRect(x: center.x - cutRadius, y: center.y - cutRadius, width: cutRadius * 2, height: cutRadius * 2))

        // Subtle diagonal gloss across lacquer rim.
        let sheenColors = [
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.16),
            CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.0),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: sheenColors, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: center.x - cutRadius, y: center.y + cutRadius),
                end: CGPoint(x: center.x + cutRadius, y: center.y - cutRadius),
                options: []
            )
        }

        // Frosted brushed-silver metallic center label.
        ctx.saveGState()
        ctx.addArc(center: center, radius: silverRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.clip()
        let silverGradColors = [
            CGColor(srgbRed: 0.84, green: 0.83, blue: 0.80, alpha: 1),
            CGColor(srgbRed: 0.69, green: 0.69, blue: 0.67, alpha: 1),
            CGColor(srgbRed: 0.80, green: 0.79, blue: 0.76, alpha: 1),
            CGColor(srgbRed: 0.63, green: 0.63, blue: 0.61, alpha: 1),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: silverGradColors, locations: [0, 0.35, 0.68, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: center.x - silverRadius, y: center.y + silverRadius),
                end: CGPoint(x: center.x + silverRadius, y: center.y - silverRadius),
                options: []
            )
        }

        // Fine concentric brushed-metal lathe lines.
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08))
        ctx.setLineWidth(max(0.75, size * 0.0018))
        for step in stride(from: 6, to: Int(silverRadius), by: max(4, Int(size * 0.012))) {
            ctx.addArc(center: center, radius: CGFloat(step), startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
        }

        // Mastering lacquer studio-log ruled lines.
        ctx.setStrokeColor(CGColor(srgbRed: 0.16, green: 0.18, blue: 0.22, alpha: 0.28))
        ctx.setLineWidth(max(1, size * 0.0025))
        for offset in [-0.52, -0.32, 0.30, 0.50] as [CGFloat] {
            let y = center.y + silverRadius * offset
            let halfW = sqrt(max(0, silverRadius * silverRadius - (silverRadius * offset) * (silverRadius * offset))) * 0.82
            ctx.move(to: CGPoint(x: center.x - halfW, y: y))
            ctx.addLine(to: CGPoint(x: center.x + halfW, y: y))
        }
        ctx.strokePath()

        // Studio dubplate extra drive-pin hole (classic lacquer cutting lathe detail).
        ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1))
        ctx.addArc(center: CGPoint(x: center.x + silverRadius * 0.36, y: center.y), radius: size * 0.014, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        // Handwritten-feel ink lettering on the frosted silver sticker.
        let penInk = CGColor(srgbRed: 0.10, green: 0.16, blue: 0.30, alpha: 0.90)
        let penInkSoft = CGColor(srgbRed: 0.10, green: 0.16, blue: 0.30, alpha: 0.45)
        let handwrittenFont = CoreTextCanvas.font(.handwritten, size: size * 0.036)
        let tilt = CGFloat((CrateHash.unit(seed, salt: 9) - 0.5) * 0.09)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: tilt)
        CoreTextCanvas.draw(
            source.title,
            in: ctx,
            rect: CGRect(x: -silverRadius * 0.78, y: silverRadius * 0.28, width: silverRadius * 1.56, height: silverRadius * 0.24),
            font: handwrittenFont,
            color: penInk,
            alignment: .center,
            truncation: .middle
        )
        let validBPM = bpm.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let sub = validBPM.map { "TAKE · \(Int($0.rounded())) BPM" } ?? "DIRECT LACQUER · \(CrateHash.catalogCode(for: source))"
        CoreTextCanvas.draw(
            sub,
            in: ctx,
            rect: CGRect(x: -silverRadius * 0.74, y: -silverRadius * 0.52, width: silverRadius * 1.48, height: silverRadius * 0.20),
            font: CoreTextCanvas.font(.monoMedium, size: size * 0.023),
            color: CGColor(srgbRed: 0.14, green: 0.16, blue: 0.20, alpha: 0.78),
            alignment: .center,
            truncation: .end
        )
        // Deterministic handwritten waveform flourish at bottom of label.
        ctx.setStrokeColor(penInkSoft)
        ctx.setLineWidth(max(1.2, size * 0.0038))
        let waveY = -silverRadius * 0.66
        ctx.move(to: CGPoint(x: -silverRadius * 0.42, y: waveY))
        for step in 1...14 {
            let t = CGFloat(step) / 14.0
            let amp = (CrateHash.unit(seed, salt: UInt64(20 + step)) - 0.5) * silverRadius * 0.14
            ctx.addLine(to: CGPoint(x: -silverRadius * 0.42 + t * silverRadius * 0.84, y: waveY + amp))
        }
        ctx.strokePath()
        ctx.restoreGState()
        ctx.restoreGState() // silver clip

        // Cutout inner edge shadow.
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.6))
        ctx.setLineWidth(max(2, size * 0.011))
        ctx.addArc(center: CGPoint(x: center.x, y: center.y - size * 0.003), radius: cutRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.restoreGState()

        // Spindle hole.
        ctx.setFillColor(CGColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1))
        ctx.addArc(center: center, radius: size * 0.024, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        return CGColor(srgbRed: 0.74, green: 0.74, blue: 0.71, alpha: 1)
    }

    // MARK: 3. VS-16 Factory Kit Graphite Sleeve

    private nonisolated static func drawFactorySleeve(
        in ctx: CGContext,
        size: CGFloat,
        source: SourceInfo,
        seed: UInt64,
        sampleCount: Int
    ) -> CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        // Warm anodized graphite matching SK.chassis / SK.panelTop.
        let bgColors = [
            CGColor(srgbRed: 0.185, green: 0.173, blue: 0.162, alpha: 1),
            CGColor(srgbRed: 0.125, green: 0.118, blue: 0.112, alpha: 1),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: space, colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: 0, y: 0), options: [])
        }
        drawPaperGrain(in: ctx, size: size, seed: seed ^ 0xF00D, strength: 0.03)

        let pad = size * 0.075
        // Silk-screened technical border rule.
        ctx.setStrokeColor(CGColor(srgbRed: 0.94, green: 0.92, blue: 0.88, alpha: 0.14))
        ctx.setLineWidth(max(1, size * 0.0025))
        ctx.stroke(CGRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2))

        // Top hardware silk-screen header (clearly visible even when stacked).
        CoreTextCanvas.draw(
            "VS-16",
            in: ctx,
            rect: CGRect(x: pad + size * 0.03, y: size - pad - size * 0.105, width: size * 0.34, height: size * 0.08),
            font: CoreTextCanvas.font(.monoBold, size: size * 0.062),
            color: CGColor(srgbRed: 0.95, green: 0.92, blue: 0.86, alpha: 0.95),
            alignment: .left,
            truncation: .end
        )
        CoreTextCanvas.draw(
            CrateHash.catalogCode(for: source),
            in: ctx,
            rect: CGRect(x: size - pad - size * 0.30, y: size - pad - size * 0.095, width: size * 0.27, height: size * 0.06),
            font: CoreTextCanvas.font(.monoSemibold, size: size * 0.036),
            color: CGColor(srgbRed: 0.95, green: 0.65, blue: 0.35, alpha: 0.92),
            alignment: .right,
            truncation: .end
        )

        // 8-color hardware pad spectrum stripe across the top seam.
        let padHexes: [UInt32] = [0xE5645A, 0xE8955A, 0xDDB95B, 0x9DB86A, 0x64B59A, 0x6A9FCB, 0x9A86CC, 0xCB7FA8]
        let stripeW = (size - pad * 2 - size * 0.06) / 8.0
        let stripeY = size - pad - size * 0.135
        for i in 0..<8 {
            let hex = padHexes[i]
            ctx.setFillColor(CGColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 0.92
            ))
            ctx.fill(CGRect(x: pad + size * 0.03 + CGFloat(i) * stripeW, y: stripeY, width: stripeW - size * 0.008, height: size * 0.015))
        }

        // Deterministic 4x4 drum-pad matrix artwork in the center.
        let gridSize = size * 0.44
        let gridOrigin = CGPoint(x: (size - gridSize) * 0.5, y: size * 0.31)
        let gap = size * 0.018
        let cell = (gridSize - gap * 3) / 4.0
        for row in 0..<4 {
            for col in 0..<4 {
                let idx = row * 4 + col
                let cellRect = CGRect(
                    x: gridOrigin.x + CGFloat(col) * (cell + gap),
                    y: gridOrigin.y + CGFloat(row) * (cell + gap),
                    width: cell,
                    height: cell
                )
                let active = CrateHash.unit(seed, salt: UInt64(idx + 50)) > 0.42
                ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.085, blue: 0.082, alpha: 1))
                ctx.fill(cellRect)
                if active {
                    let hex = padHexes[(idx / 2) % 8]
                    ctx.setFillColor(CGColor(
                        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                        green: CGFloat((hex >> 8) & 0xFF) / 255,
                        blue: CGFloat(hex & 0xFF) / 255,
                        alpha: 0.85
                    ))
                    ctx.fill(CGRect(x: cellRect.minX + cell * 0.14, y: cellRect.minY + cell * 0.12, width: cell * 0.72, height: max(2, cell * 0.12)))
                }
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.96, blue: 0.90, alpha: active ? 0.22 : 0.08))
                ctx.setLineWidth(max(1, size * 0.0025))
                ctx.stroke(cellRect)
            }
        }

        // Bottom silk-screen kit title and count.
        let title = source.album.isEmpty ? source.title : source.album
        CoreTextCanvas.draw(
            title,
            in: ctx,
            rect: CGRect(x: pad + size * 0.03, y: pad + size * 0.09, width: size - pad * 2 - size * 0.06, height: size * 0.075),
            font: CoreTextCanvas.font(.systemSemibold, size: size * 0.044),
            color: CGColor(srgbRed: 0.94, green: 0.92, blue: 0.88, alpha: 0.94),
            alignment: .left,
            truncation: .end
        )
        CoreTextCanvas.draw(
            "出厂鼓组 · \(sampleCount) 音色",
            in: ctx,
            rect: CGRect(x: pad + size * 0.03, y: pad + size * 0.035, width: size - pad * 2 - size * 0.06, height: size * 0.05),
            font: CoreTextCanvas.font(.monoMedium, size: size * 0.028),
            color: CGColor(srgbRed: 0.94, green: 0.92, blue: 0.88, alpha: 0.56),
            alignment: .left,
            truncation: .end
        )

        return CGColor(srgbRed: 0.95, green: 0.65, blue: 0.35, alpha: 1)
    }

    // MARK: Drawing Helpers

    private nonisolated static func cleanDisplayName(_ title: String) -> String {
        title.replacingOccurrences(of: "_", with: " ")
    }

    private nonisolated static func drawPaperGrain(in ctx: CGContext, size: CGFloat, seed: UInt64, strength: CGFloat) {
        let count = 320
        var s = seed | 1
        for _ in 0..<count {
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            let x = CGFloat(s & 0xFFFF) / 65535.0 * size
            s ^= s << 13; s ^= s >> 7; s ^= s << 17
            let y = CGFloat(s & 0xFFFF) / 65535.0 * size
            let bright = (s & 1) == 0
            ctx.setFillColor(CGColor(srgbRed: bright ? 1 : 0, green: bright ? 0.97 : 0, blue: bright ? 0.92 : 0, alpha: strength))
            ctx.fill(CGRect(x: x, y: y, width: max(1, size * 0.004), height: max(1, size * 0.004)))
        }
    }
}

/// Shared procedural wear textures overlaid on every sleeve layer at zero per-frame cost.
enum SleeveDetailTextures {
    /// Cardboard edge scuffing + faint LP ring-wear impression, 3 deterministic variants.
    static let wearVariants: [CGImage] = (0..<3).compactMap { makeWearOverlay(variant: $0) }

    /// 3D top cardboard jacket spine/opening edge texture.
    static let cardboardTopEdge: CGImage? = makeTopEdgeTexture()

    private static func makeWearOverlay(variant: Int) -> CGImage? {
        let side = 360
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let s = CGFloat(side)
        var seed = UInt64(0xC0FFEE_11 + variant * 7919)
        func rand() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return CGFloat(seed & 0xFFFF) / 65535.0
        }

        // 1. Subtle feathered vinyl LP ring-wear impression (soft continuous radial halo,
        //    never harsh dashed strokes).
        let center = CGPoint(x: s * (0.50 + (rand() - 0.5) * 0.01), y: s * (0.495 + (rand() - 0.5) * 0.01))
        let ringAlpha = 0.042 + CGFloat(variant) * 0.010
        let ringColors = [
            CGColor(srgbRed: 0.96, green: 0.93, blue: 0.88, alpha: 0.0),
            CGColor(srgbRed: 0.96, green: 0.93, blue: 0.88, alpha: ringAlpha * 0.55),
            CGColor(srgbRed: 0.96, green: 0.93, blue: 0.88, alpha: ringAlpha),
            CGColor(srgbRed: 0.96, green: 0.93, blue: 0.88, alpha: ringAlpha * 0.45),
            CGColor(srgbRed: 0.96, green: 0.93, blue: 0.88, alpha: 0.0),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: space, colors: ringColors, locations: [0.80, 0.86, 0.90, 0.94, 0.99]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: s * 0.49, options: [])
        }

        // 2. Micro cardboard edge wear along the top fold & left spine (fine archival whitening).
        for step in 0..<200 {
            let t = CGFloat(step) / 200.0
            let len = 1.5 + rand() * 5.0
            let alpha = 0.025 + rand() * 0.065
            ctx.setFillColor(CGColor(srgbRed: 0.94, green: 0.90, blue: 0.83, alpha: alpha))
            ctx.fill(CGRect(x: t * s, y: s - 1.5 - rand() * 1.8, width: len, height: 1.0 + rand() * 1.4))
            ctx.fill(CGRect(x: rand() * 1.8, y: t * s, width: 1.0 + rand() * 1.4, height: len))
            if rand() > 0.55 {
                ctx.fill(CGRect(x: s - 1.8 - rand() * 1.2, y: t * s, width: 1.0 + rand() * 1.1, height: len * 0.7))
            }
        }

        // 3. Soft corner rub + top overhead lip highlight & bottom shadow grounding.
        for corner in [CGPoint(x: 0, y: s), CGPoint(x: s, y: s), CGPoint(x: 0, y: 0), CGPoint(x: s, y: 0)] {
            let cornerGradColors = [
                CGColor(srgbRed: 0.92, green: 0.88, blue: 0.81, alpha: 0.09),
                CGColor(srgbRed: 0.92, green: 0.88, blue: 0.81, alpha: 0.0),
            ] as CFArray
            if let cg = CGGradient(colorsSpace: space, colors: cornerGradColors, locations: [0, 1]) {
                ctx.drawRadialGradient(cg, startCenter: corner, startRadius: 0, endCenter: corner, endRadius: s * 0.045, options: [])
            }
        }

        ctx.setFillColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.92, alpha: 0.16))
        ctx.fill(CGRect(x: 0, y: s - 1.5, width: s, height: 1.5))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.30))
        ctx.fill(CGRect(x: 0, y: 0, width: s, height: 2.5))

        return ctx.makeImage()
    }

    private static func makeTopEdgeTexture() -> CGImage? {
        let w = 256, h = 16
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Heavy kraft/off-white cardboard top edge with the dark inner sleeve pocket slit.
        ctx.setFillColor(CGColor(srgbRed: 0.72, green: 0.68, blue: 0.62, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        // Front & back cardboard walls.
        ctx.setFillColor(CGColor(srgbRed: 0.83, green: 0.79, blue: 0.73, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: 4))
        ctx.fill(CGRect(x: 0, y: h - 4, width: w, height: 4))
        // Inner dark paper pocket + vinyl rim peeking inside.
        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.14, blue: 0.13, alpha: 1))
        ctx.fill(CGRect(x: 6, y: 5, width: w - 12, height: 6))
        ctx.setFillColor(CGColor(srgbRed: 0.34, green: 0.32, blue: 0.30, alpha: 0.6))
        ctx.fill(CGRect(x: 24, y: 7, width: w - 48, height: 2))
        return ctx.makeImage()
    }
}

/// Renders a black PVC vinyl disc whose microgrooves reflect the selected sample's waveform
/// overview (`asset.overview`) and slice markers, with a dominant-color center label.
enum VinylDiscRenderer {
    nonisolated static func render(
        pixelSize: Int,
        overview: [Float],
        slicePositions: [Double],
        labelColor: CGColor,
        title: String,
        artist: String,
        catalogCode: String
    ) -> CGImage? {
        let side = max(pixelSize, 320)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        let s = CGFloat(side)
        let center = CGPoint(x: s * 0.5, y: s * 0.5)
        let outerR = s * 0.49
        let grooveOuterR = outerR * 0.955
        let grooveInnerR = outerR * 0.435
        let labelR = outerR * 0.365

        // Base black PVC body.
        ctx.saveGState()
        ctx.addArc(center: center, radius: outerR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.clip()

        let pvcColors = [
            CGColor(srgbRed: 0.11, green: 0.105, blue: 0.10, alpha: 1),
            CGColor(srgbRed: 0.055, green: 0.052, blue: 0.05, alpha: 1),
            CGColor(srgbRed: 0.085, green: 0.08, blue: 0.078, alpha: 1),
        ] as CFArray
        if let grad = CGGradient(colorsSpace: space, colors: pvcColors, locations: [0, 0.55, 1]) {
            ctx.drawRadialGradient(grad, startCenter: center, startRadius: labelR, endCenter: center, endRadius: outerR, options: [.drawsAfterEndLocation])
        }

        // Waveform-modulated concentric grooves: outside (progress 0) to inside (progress 1).
        let ringCount = 112
        let bins = overview.isEmpty ? [Float](repeating: 0.35, count: 64) : overview
        for i in 0..<ringCount {
            let t = Double(i) / Double(ringCount - 1) // 0 = outer lead-in, 1 = inner run-out
            let r = grooveOuterR - CGFloat(t) * (grooveOuterR - grooveInnerR)
            let binIdx = min(Int(t * Double(bins.count)), bins.count - 1)
            let energy = CGFloat(min(max(bins[binIdx], 0), 1))

            // Loud passages read as brighter, rougher/wider groove bands; quiet ones stay smooth & dark.
            let nearSlice = slicePositions.contains { abs($0 - t) < 0.008 }
            if nearSlice {
                // Smooth track-break land band between slices, just like bands between LP tracks.
                ctx.setStrokeColor(CGColor(srgbRed: 0.03, green: 0.03, blue: 0.03, alpha: 0.95))
                ctx.setLineWidth(max(1.5, s * 0.006))
                ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.strokePath()
                continue
            }

            let ridgeAlpha = 0.035 + energy * 0.24
            let ridgeWidth = max(0.8, s * (0.0014 + energy * 0.0028))
            ctx.setStrokeColor(CGColor(srgbRed: 0.72 + energy * 0.22, green: 0.70 + energy * 0.20, blue: 0.67 + energy * 0.18, alpha: ridgeAlpha))
            ctx.setLineWidth(ridgeWidth)
            ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()

            // Secondary dark trough right beside high-energy grooves for tactile relief.
            if energy > 0.35 {
                ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35 + energy * 0.3))
                ctx.setLineWidth(max(0.7, s * 0.0015))
                ctx.addArc(center: center, radius: r - ridgeWidth * 0.65, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.strokePath()
            }
        }

        // Dead-wax runout ring between grooves and label.
        ctx.setStrokeColor(CGColor(srgbRed: 0.8, green: 0.78, blue: 0.74, alpha: 0.09))
        ctx.setLineWidth(max(1, s * 0.002))
        ctx.addArc(center: center, radius: (grooveInnerR + labelR) * 0.5, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Outer raised bevel rim.
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.97, blue: 0.92, alpha: 0.16))
        ctx.setLineWidth(max(1.5, s * 0.004))
        ctx.addArc(center: center, radius: outerR - s * 0.003, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Dominant-color center label.
        ctx.setFillColor(labelColor)
        ctx.addArc(center: center, radius: labelR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()

        // Determine legible ink for the label's luminance.
        let comps = labelColor.components ?? [0.7, 0.5, 0.3, 1]
        let lum = 0.2126 * (comps.first ?? 0.5) + 0.7152 * (comps.count > 1 ? comps[1] : 0.5) + 0.0722 * (comps.count > 2 ? comps[2] : 0.5)
        let isLightLabel = lum > 0.48
        let ink = isLightLabel
            ? CGColor(srgbRed: 0.10, green: 0.09, blue: 0.08, alpha: 0.90)
            : CGColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.94)
        let softInk = isLightLabel
            ? CGColor(srgbRed: 0.10, green: 0.09, blue: 0.08, alpha: 0.68)
            : CGColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.68)
        let faintRule = isLightLabel
            ? CGColor(srgbRed: 0.10, green: 0.09, blue: 0.08, alpha: 0.20)
            : CGColor(srgbRed: 0.96, green: 0.94, blue: 0.89, alpha: 0.20)

        // Subtle pressing ring and border rule on the center label.
        ctx.setStrokeColor(faintRule)
        ctx.setLineWidth(max(1, s * 0.0025))
        ctx.addArc(center: center, radius: labelR * 0.90, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
        ctx.addArc(center: center, radius: labelR * 0.38, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        // Horizontal classic record-label rule bar.
        ctx.setFillColor(faintRule)
        ctx.fill(CGRect(x: center.x - labelR * 0.80, y: center.y + labelR * 0.16, width: labelR * 1.60, height: max(1, s * 0.0025)))
        ctx.fill(CGRect(x: center.x - labelR * 0.80, y: center.y - labelR * 0.18, width: labelR * 1.60, height: max(1, s * 0.0025)))

        // Printed label typography drawn with thread-safe Core Text.
        CoreTextCanvas.draw(
            title,
            in: ctx,
            rect: CGRect(x: center.x - labelR * 0.74, y: center.y + labelR * 0.24, width: labelR * 1.48, height: labelR * 0.28),
            font: CoreTextCanvas.font(.systemBold, size: s * 0.032),
            color: ink,
            alignment: .center,
            truncation: .end
        )
        CoreTextCanvas.draw(
            artist.isEmpty ? catalogCode : artist,
            in: ctx,
            rect: CGRect(x: center.x - labelR * 0.68, y: center.y - labelR * 0.48, width: labelR * 1.36, height: labelR * 0.22),
            font: CoreTextCanvas.font(.systemMedium, size: s * 0.025),
            color: softInk,
            alignment: .center,
            truncation: .end
        )
        CoreTextCanvas.draw(
            "33⅓ RPM · \(catalogCode)",
            in: ctx,
            rect: CGRect(x: center.x - labelR * 0.60, y: center.y - labelR * 0.72, width: labelR * 1.20, height: labelR * 0.18),
            font: CoreTextCanvas.font(.monoSemibold, size: s * 0.019),
            color: softInk,
            alignment: .center,
            truncation: .end
        )

        ctx.restoreGState()

        // Center spindle hole (transparent cutout with dark rim).
        ctx.setBlendMode(.clear)
        ctx.addArc(center: center, radius: s * 0.020, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()
        ctx.setBlendMode(.normal)
        ctx.setStrokeColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.65))
        ctx.setLineWidth(max(1, s * 0.003))
        ctx.addArc(center: center, radius: s * 0.021, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()

        return ctx.makeImage()
    }
}
