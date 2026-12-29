import AppKit
import SwiftUI

enum AudioQuality: String, CaseIterable, Identifiable {
    case standard
    case higher
    case exhigh
    case lossless
    case hires

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return "Hi-Res"
        }
    }

    var badge: String {
        switch self {
        case .standard: return String(localized: "标准")
        case .higher: return String(localized: "较高")
        case .exhigh: return String(localized: "极高")
        case .lossless: return String(localized: "无损")
        case .hires: return String(localized: "高解析")
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return String(localized: "跟随系统")
        case .light: return String(localized: "浅色")
        case .dark: return String(localized: "深色")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .auto: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
@Observable
final class SettingsManager {
    static let shared = SettingsManager()

    private enum Keys {
        static let quality = "settings.audioQuality"
        static let appearance = "settings.appearance"
        static let showTranslation = "settings.showLyricsTranslation"
        static let volume = "settings.volume"
        static let fmMode = "settings.fmMode"
        static let unblock = "settings.enableUnblock"
        static let desktopLyrics = "settings.showDesktopLyrics"
        static let menuBarDiffusedGradient = "settings.menuBarDiffusedGradient"
        static let playerBarDiffusedGradient = "settings.playerBarDiffusedGradient"
    }

    var audioQuality: AudioQuality {
        didSet { UserDefaults.standard.set(audioQuality.rawValue, forKey: Keys.quality) }
    }

    var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance)
            applyAppearance()
        }
    }

    var showLyricsTranslation: Bool {
        didSet { UserDefaults.standard.set(showLyricsTranslation, forKey: Keys.showTranslation) }
    }

    /// Resolve gray tracks from third-party sources (UnblockNeteaseMusic-style).
    var enableUnblock: Bool {
        didSet { UserDefaults.standard.set(enableUnblock, forKey: Keys.unblock) }
    }

    /// Floating desktop lyrics window (LyricsX-style).
    var showDesktopLyrics: Bool {
        didSet { UserDefaults.standard.set(showDesktopLyrics, forKey: Keys.desktopLyrics) }
    }

    /// Album-artwork-driven diffused mesh gradient inside the Liquid Glass menu bar panel.
    var menuBarDiffusedGradient: Bool {
        didSet { UserDefaults.standard.set(menuBarDiffusedGradient, forKey: Keys.menuBarDiffusedGradient) }
    }

    /// Album-artwork-driven diffused mesh gradient inside the Liquid Glass bottom player bar.
    var playerBarDiffusedGradient: Bool {
        didSet { UserDefaults.standard.set(playerBarDiffusedGradient, forKey: Keys.playerBarDiffusedGradient) }
    }

    private init() {
        let defaults = UserDefaults.standard
        audioQuality = defaults.string(forKey: Keys.quality).flatMap(AudioQuality.init) ?? .exhigh
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init) ?? .auto
        showLyricsTranslation = defaults.object(forKey: Keys.showTranslation) as? Bool ?? true
        enableUnblock = defaults.object(forKey: Keys.unblock) as? Bool ?? true
        showDesktopLyrics = defaults.object(forKey: Keys.desktopLyrics) as? Bool ?? false
        menuBarDiffusedGradient = defaults.object(forKey: Keys.menuBarDiffusedGradient) as? Bool ?? false
        playerBarDiffusedGradient = defaults.object(forKey: Keys.playerBarDiffusedGradient) as? Bool ?? false
    }

    /// Applies the selected appearance at the AppKit application level so switching
    /// back to `.auto` genuinely clears overrides and follows live macOS light/dark changes.
    func applyAppearance() {
        guard let app = NSApp else { return }
        let target = appearance.nsAppearance
        if app.appearance != target {
            app.appearance = target
        }
        // Clear any stale per-window appearance overrides (e.g. from SwiftUI scenes)
        // while leaving optical panels like the menu bar panel untouched.
        let menuBarPanel = MenuBarPanelController.shared.activePanelWindow
        // The sampler is a dark device in either appearance.
        let sampler = SamplerWindowController.shared.window
        for window in app.windows where window !== menuBarPanel && window !== sampler {
            if window.appearance != nil {
                window.appearance = nil
            }
        }
    }
}
