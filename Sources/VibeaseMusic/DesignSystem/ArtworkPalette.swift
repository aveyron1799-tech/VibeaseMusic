import AppKit
import SwiftUI

/// Dominant-color extraction for artwork-driven backgrounds
/// (kaset's ColorExtractor approach: tiny bitmap, saturation-weighted averages).
struct ArtworkColors: Equatable {
    var primary: Color
    var secondary: Color

    static let fallback = ArtworkColors(
        primary: Color(red: 0.16, green: 0.16, blue: 0.20),
        secondary: Color(red: 0.09, green: 0.09, blue: 0.12)
    )
}

enum ArtworkPalette {
    private static let lock = NSLock()
    private static var cache: [String: ArtworkColors] = [:]

    static func cached(for cacheKey: String) -> ArtworkColors? {
        lock.lock()
        defer { lock.unlock() }
        return cache[cacheKey]
    }

    static func store(_ colors: ArtworkColors, for cacheKey: String) {
        lock.lock()
        defer { lock.unlock() }
        if cache.count > 200 { cache.removeAll() }
        cache[cacheKey] = colors
    }

    @MainActor
    static func extract(from image: NSImage, cacheKey: String) -> ArtworkColors {
        if let hit = cached(for: cacheKey) {
            return hit
        }
        let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let colors = cg.map(compute(from:)) ?? .fallback
        store(colors, for: cacheKey)
        return colors
    }

    /// Off-main-thread palette extraction with memory memoization.
    @MainActor
    static func extractAsync(from image: NSImage, cacheKey: String) async -> ArtworkColors {
        if let hit = cached(for: cacheKey) {
            return hit
        }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return .fallback
        }
        let colors = await Task.detached(priority: .utility) {
            compute(from: cg)
        }.value
        store(colors, for: cacheKey)
        return colors
    }

    private static func compute(from cgImage: CGImage) -> ArtworkColors {
        let size = 10
        let bytesPerRow = size * 4
        var buffer = [UInt8](repeating: 0, count: size * bytesPerRow)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: &buffer,
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bytesPerRow: bytesPerRow,
                  space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return .fallback
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var sinSum: CGFloat = 0, cosSum: CGFloat = 0, weightSum: CGFloat = 0
        var satSum: CGFloat = 0, brightSum: CGFloat = 0

        for i in stride(from: 0, to: buffer.count, by: 4) {
            let a = CGFloat(buffer[i + 3]) / 255.0
            let invA = a > 0.001 ? 1.0 / a : 0
            let r = min(max(CGFloat(buffer[i]) / 255.0 * invA, 0), 1)
            let g = min(max(CGFloat(buffer[i + 1]) / 255.0 * invA, 0), 1)
            let b = min(max(CGFloat(buffer[i + 2]) / 255.0 * invA, 0), 1)

            let maxC = max(r, max(g, b))
            let minC = min(r, min(g, b))
            let delta = maxC - minC

            var hue: CGFloat = 0
            if delta > 0.0001 {
                if maxC == r {
                    hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
                } else if maxC == g {
                    hue = (b - r) / delta + 2
                } else {
                    hue = (r - g) / delta + 4
                }
                hue /= 6
                if hue < 0 { hue += 1 }
            }
            let sat = maxC > 0.0001 ? delta / maxC : 0
            let bright = maxC

            let weight = max(sat * (1 - abs(bright - 0.55)), 0.01)
            let angle = hue * 2 * .pi
            sinSum += sin(angle) * weight
            cosSum += cos(angle) * weight
            satSum += sat * weight
            brightSum += bright * weight
            weightSum += weight
        }

        guard weightSum > 0 else { return .fallback }

        var hue = atan2(sinSum, cosSum) / (2 * .pi)
        if hue < 0 { hue += 1 }
        let saturation = min(satSum / weightSum * 1.15, 0.72)
        let brightness = brightSum / weightSum

        let primary = Color(hue: hue, saturation: saturation,
                            brightness: min(max(brightness, 0.32), 0.5))
        let secondary = Color(hue: (hue + 0.06).truncatingRemainder(dividingBy: 1),
                              saturation: min(saturation * 1.1, 0.8),
                              brightness: min(max(brightness * 0.5, 0.12), 0.26))
        return ArtworkColors(primary: primary, secondary: secondary)
    }
}
