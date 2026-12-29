import AppKit
import Foundation
import SamplerCore
import SwiftUI

enum DeckFormatting {
    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00.0" }
        let totalTenths = Int((seconds * 10).rounded())
        let minutes = totalTenths / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%d:%02d.%d", minutes, secs, tenths)
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00.0" }
        let totalTenths = Int((seconds * 10).rounded())
        let minutes = totalTenths / 600
        let secs = (totalTenths % 600) / 10
        let tenths = totalTenths % 10
        return String(format: "%02d:%02d.%d", minutes, secs, tenths)
    }

    static func rulerTime(_ seconds: TimeInterval, step: TimeInterval) -> String {
        let clamped = max(seconds, 0)
        if step < 0.01 {
            let mins = Int(clamped) / 60
            let rem = clamped - Double(mins * 60)
            return mins > 0 ? String(format: "%d:%06.3f", mins, rem) : String(format: "%.3f s", rem)
        } else if step < 0.1 {
            let mins = Int(clamped) / 60
            let rem = clamped - Double(mins * 60)
            return mins > 0 ? String(format: "%d:%05.2f", mins, rem) : String(format: "%.2f s", rem)
        } else if step < 1.0 {
            let mins = Int(clamped) / 60
            let rem = clamped - Double(mins * 60)
            return String(format: "%d:%04.1f", mins, rem)
        } else {
            let total = Int(clamped.rounded())
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    static func decibels(_ value: Double) -> String {
        if value <= -59.5 { return "-∞ dB" }
        let rounded = Int(value.rounded())
        return "\(rounded) dB"
    }

    static func snapShortTitle(_ mode: SnapMode) -> String {
        switch mode {
        case .off: return String(localized: "关")
        case .zeroCrossing: return String(localized: "过零")
        case .transient: return String(localized: "瞬态")
        case .beat: return String(localized: "节拍")
        }
    }

    static func snapFullTitle(_ mode: SnapMode) -> String {
        switch mode {
        case .off: return String(localized: "关闭吸附")
        case .zeroCrossing: return String(localized: "过零点吸附")
        case .transient: return String(localized: "瞬态吸附")
        case .beat: return String(localized: "节拍吸附")
        }
    }

    static func takeTitle(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "MM-dd HH:mm"
        return String(localized: "麦克风录音 \(formatter.string(from: date))")
    }

    /// Snaps a point coordinate onto a whole device pixel boundary so 1 px lines stay sharp on 1x displays.
    static func snapPixel(_ value: CGFloat, scale: CGFloat) -> CGFloat {
        let s = max(scale, 1)
        return (value * s).rounded() / s
    }

    static func firstImportableAudioURL(from info: NSDraggingInfo) -> URL? {
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return urls.first(where: AudioFiles.canImport)
    }
}

/// Premultiplied RGBA8 colour math matching ART.md's low-red, mid-amber, high-ivory spectrum.
enum WaveformColors {
    // SK.waveLow (0xE5484D), SK.waveMid (0xF2A65A), SK.waveHigh (0xF3EBDC)
    static let lowRGB: (Float, Float, Float) = (0.898, 0.282, 0.302)
    static let midRGB: (Float, Float, Float) = (0.949, 0.651, 0.353)
    static let highRGB: (Float, Float, Float) = (0.953, 0.922, 0.863)

    /// Blends low/mid/high energies into an sRGB triple. Mid and high bands are perceptually
    /// boosted and contrast-shaped so kicks read red, snares/vocals amber, and hi-hats ivory.
    @inline(__always)
    static func blendedRGB(low: Float, mid: Float, high: Float) -> (r: Float, g: Float, b: Float) {
        let wl = powf(max(low, 0) * 1.0, 1.75)
        let wm = powf(max(mid, 0) * 2.15, 1.75)
        let wh = powf(max(high, 0) * 4.2, 1.75)
        let sum = wl + wm + wh
        guard sum > 1e-6 else { return midRGB }
        let inv = 1 / sum
        let nl = wl * inv, nm = wm * inv, nh = wh * inv
        let r = lowRGB.0 * nl + midRGB.0 * nm + highRGB.0 * nh
        let g = lowRGB.1 * nl + midRGB.1 * nm + highRGB.1 * nh
        let b = lowRGB.2 * nl + midRGB.2 * nm + highRGB.2 * nh
        return (r, g, b)
    }

    @inline(__always)
    static func packPremultiplied(r: Float, g: Float, b: Float, a: Float) -> UInt32 {
        let ca = min(max(a, 0), 1)
        let cr = UInt32(min(max(r * ca, 0), 1) * 255 + 0.5)
        let cg = UInt32(min(max(g * ca, 0), 1) * 255 + 0.5)
        let cb = UInt32(min(max(b * ca, 0), 1) * 255 + 0.5)
        let alpha = UInt32(ca * 255 + 0.5)
        // Little-endian RGBA8888 (byteOrder32Big + premultipliedLast reads bytes R, G, B, A).
        return cr | (cg << 8) | (cb << 16) | (alpha << 24)
    }

    /// Peak envelope colour: darker, restrained hue so the inner RMS core clearly glows brighter.
    @inline(__always)
    static func peakPixel(low: Float, mid: Float, high: Float) -> UInt32 {
        let c = blendedRGB(low: low, mid: mid, high: high)
        return packPremultiplied(r: c.r * 0.62, g: c.g * 0.58, b: c.b * 0.58, a: 0.84)
    }

    /// Luminous RMS core colour: vivid saturated band hue with a crisp warm lift.
    @inline(__always)
    static func rmsPixel(low: Float, mid: Float, high: Float) -> UInt32 {
        let c = blendedRGB(low: low, mid: mid, high: high)
        let lift: Float = 0.14
        let r = min(c.r * 1.08 + (0.98 - c.r) * lift, 1)
        let g = min(c.g * 1.06 + (0.95 - c.g) * lift, 1)
        let b = min(c.b * 1.02 + (0.89 - c.b) * lift, 1)
        return packPremultiplied(r: r, g: g, b: b, a: 1.0)
    }

    static func nsColor(low: Float, mid: Float, high: Float, lift: Float = 0.14, alpha: CGFloat = 1) -> NSColor {
        let c = blendedRGB(low: low, mid: mid, high: high)
        let r = CGFloat(c.r + (0.98 - c.r) * lift)
        let g = CGFloat(c.g + (0.96 - c.g) * lift)
        let b = CGFloat(c.b + (0.91 - c.b) * lift)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}

/// Breaks the CADisplayLink -> target retain cycle so views deallocate cleanly.
final class WeakDisplayLinkProxy: NSObject {
    private let tick: () -> Void

    init(_ tick: @escaping () -> Void) {
        self.tick = tick
        super.init()
    }

    @objc func step(_ link: CADisplayLink) {
        tick()
    }
}
