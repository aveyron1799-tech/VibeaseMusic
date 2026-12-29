import AppKit
import SwiftUI

/// Visual constants for the sampler. The device is always dark, whatever the system
/// appearance: it is an object on the desk, not a document window.
public enum SK {
    // MARK: Material

    /// Warm graphite. Neutral greys look like a web page next to the red accent.
    static let chassisTop = Color(hex: 0x2A2725)
    static let chassis = Color(hex: 0x211F1D)
    static let chassisBottom = Color(hex: 0x191716)
    static let panelTop = Color(hex: 0x302D2A)
    static let panelBottom = Color(hex: 0x262321)
    /// Sunken wells that hold pads, steps and lists.
    static let well = Color(hex: 0x141211)
    static let screen = Color(hex: 0x0C0B0A)
    static let keyTop = Color(hex: 0x3F3B37)
    static let keyBottom = Color(hex: 0x33302C)
    static let rubberTop = Color(hex: 0x3B3733)
    static let rubberBottom = Color(hex: 0x2D2A27)

    static let highlight = Color.white.opacity(0.09)
    static let hairline = Color.white.opacity(0.07)
    static let seam = Color.black.opacity(0.65)

    // MARK: Ink

    static let ink = Color(hex: 0xEFEAE1)
    static let inkSecondary = Color(hex: 0xEFEAE1).opacity(0.62)
    static let inkTertiary = Color(hex: 0xEFEAE1).opacity(0.38)
    static let inkDisabled = Color(hex: 0xEFEAE1).opacity(0.2)

    // MARK: Light

    /// The app's red. Reserved for: record, the selected region, the playhead of what is
    /// sounding. Everything else that is merely "on" lights up ivory or amber.
    static let accent = Color(hex: 0xEC4949)
    static let amber = Color(hex: 0xF2A65A)
    static let ivory = Color(hex: 0xF3EBDC)
    static let green = Color(hex: 0x8FBF7F)

    /// Waveform bands: low, mid, high.
    static let waveLow = Color(hex: 0xE5484D)
    static let waveMid = Color(hex: 0xF2A65A)
    static let waveHigh = Color(hex: 0xF3EBDC)

    /// Eight pad and pattern colours of matched lightness.
    static let padHexes: [UInt32] = [
        0xE5645A, 0xE8955A, 0xDDB95B, 0x9DB86A, 0x64B59A, 0x6A9FCB, 0x9A86CC, 0xCB7FA8,
    ]
    static func padColor(_ index: Int) -> Color { Color(hex: padHexes[((index % 8) + 8) % 8]) }
    static func padNSColor(_ index: Int) -> NSColor { NSColor(hex: padHexes[((index % 8) + 8) % 8]) }

    // MARK: Metrics

    /// 4 pt grid. Gaps between modules are 10, padding inside a module 12.
    static let gap: CGFloat = 10
    static let inset: CGFloat = 12
    static let moduleRadius: CGFloat = 12
    static let wellRadius: CGFloat = 8
    static let keyRadius: CGFloat = 6
    static let keyHeight: CGFloat = 26
    static let topBarHeight: CGFloat = 56

    public static let minWindow = CGSize(width: 1180, height: 760)
    public static let defaultWindow = CGSize(width: 1400, height: 880)

    // MARK: Type

    /// Silk-screened module titles.
    static let moduleTitle = Font.system(size: 11, weight: .semibold)
    static let label = Font.system(size: 11, weight: .medium)
    static let body = Font.system(size: 12.5, weight: .regular)
    static let bodyStrong = Font.system(size: 12.5, weight: .semibold)
    static let caption = Font.system(size: 10.5, weight: .regular)
    /// Every number that changes: monospaced digits so values do not jitter.
    static let readout = Font.system(size: 11.5, weight: .medium, design: .monospaced)
    static let readoutLarge = Font.system(size: 20, weight: .medium, design: .monospaced)

    // MARK: Motion

    /// Keys and pads respond on the same frame and only the return is animated.
    static let release = Animation.easeOut(duration: 0.14)
    static let panel = Animation.spring(response: 0.32, dampingFraction: 0.86)
    static let page = Animation.easeOut(duration: 0.18)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
