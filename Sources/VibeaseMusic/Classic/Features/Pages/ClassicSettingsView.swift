// Classic theme: pure Clear Liquid Glass settings sheet with strictly neutral
// monochrome controls (zero red accent color).
import AppKit
import SwiftUI

struct ClassicSettingsView: View {
    @Environment(SettingsManager.self) private var settings
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    @State private var cacheSize: String = String(localized: "计算中…")
    @State private var avatarImage: NSImage?

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        @Bindable var settings = settings

        ZStack {
            // 1. Behind-window Regular Liquid Glass for crisp legibility on both
            // active primary displays and inactive secondary displays
            SettingsBehindWindowGlass(isDark: isDark)
                .ignoresSafeArea()

            // 2. Soft neutral readability veil so busy windows behind Settings
            // never bleed sharply through text while preserving glass depth
            LinearGradient(
                stops: isDark
                    ? [
                        .init(color: Color(white: 0.11).opacity(0.58), location: 0.0),
                        .init(color: Color(white: 0.09).opacity(0.68), location: 1.0),
                    ]
                    : [
                        .init(color: Color(white: 0.965).opacity(0.66), location: 0.0),
                        .init(color: Color(white: 0.945).opacity(0.72), location: 1.0),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            // 3. Settings content with top titlebar clearance & gentle edge fade
            VStack(spacing: 0) {
                Color.clear
                    .frame(height: 28)

                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 14) {
                        playbackSection(settings: $settings)
                        appearanceSection(settings: $settings)
                        storageSection
                        accountSection
                        aboutSection
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 22)
                }
                .scrollContentBackground(.hidden)
                .thinAutoScrollIndicators(.vertical)
                .mask(
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: 10)
                        Color.black
                    }
                )
            }
            .ignoresSafeArea(.container, edges: .top)
        }
        .background(ClassicSettingsWindowConfigurator())
        .frame(width: 472, height: 620)
        .task { updateCacheSize() }
        .task(id: account.profile?.avatarUrl) {
            if let url = account.profile?.avatarUrl?.resizedImageURL(64) {
                avatarImage = await ImageCache.shared.image(for: url)
            } else {
                avatarImage = nil
            }
        }
    }

    private func playbackSection(settings: Bindable<SettingsManager>) -> some View {
        GlassSettingsSection("播放") {
            GlassSettingsRow(
                "音质",
                note: "无损与 Hi-Res 需要黑胶 VIP，未开通时自动回落到可用音质"
            ) {
                LiquidGlassMenuPicker(
                    selection: settings.audioQuality,
                    options: AudioQuality.allCases,
                    label: \.displayName
                )
            }
            GlassSettingsDivider()
            GlassSettingsRow(
                "灰色歌曲解锁",
                note: "无版权 / 下架歌曲自动从第三方音源（酷我、酷狗等）匹配播放"
            ) {
                LiquidGlassToggle(isOn: settings.enableUnblock)
            }
        }
    }

    private func appearanceSection(settings: Bindable<SettingsManager>) -> some View {
        GlassSettingsSection("外观") {
            GlassSettingsRow("深浅色") {
                LiquidGlassSegmentedPicker(
                    selection: settings.appearance,
                    options: AppAppearance.allCases,
                    label: \.displayName
                )
            }
            GlassSettingsDivider()
            GlassSettingsRow("显示歌词翻译") {
                LiquidGlassToggle(isOn: settings.showLyricsTranslation)
            }
            GlassSettingsDivider()
            GlassSettingsRow(
                "桌面歌词",
                note: "在屏幕上悬浮显示当前歌词，可拖动调整位置"
            ) {
                LiquidGlassToggle(isOn: settings.showDesktopLyrics)
            }
            GlassSettingsDivider()
            GlassSettingsRow(
                "菜单栏弥散渐变",
                note: "在菜单栏液态玻璃面板中叠加随封面变化的弥散光晕"
            ) {
                LiquidGlassToggle(isOn: settings.menuBarDiffusedGradient)
            }
            GlassSettingsDivider()
            GlassSettingsRow(
                "底部播放栏弥散渐变",
                note: "在底部液态玻璃播放栏中叠加随封面变化的柔和弥散光晕"
            ) {
                LiquidGlassToggle(isOn: settings.playerBarDiffusedGradient)
            }
        }
    }

    private var storageSection: some View {
        GlassSettingsSection("存储") {
            GlassSettingsRow("图片缓存") {
                HStack(spacing: 10) {
                    Text(cacheSize)
                        .font(.system(size: 12, weight: .regular).monospacedDigit())
                        .foregroundStyle(isDark ? Color.white.opacity(0.60) : Color.black.opacity(0.52))
                    LiquidGlassActionButton(title: "清除缓存") {
                        clearCache()
                    }
                }
            }
        }
    }

    private var accountSection: some View {
        GlassSettingsSection("账号") {
            if let profile = account.profile {
                GlassSettingsRow("当前账号") {
                    HStack(spacing: 10) {
                        accountAvatar
                        Text(profile.nickname)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.78))
                            .lineLimit(1)
                        LiquidGlassActionButton(title: "退出登录") {
                            Task { await AccountStore.shared.logout() }
                        }
                    }
                }
            } else {
                GlassSettingsRow("未登录") {
                    Text("在主窗口侧边栏底部扫码登录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.42))
                }
            }
        }
    }

    private var aboutSection: some View {
        let badgeFill = isDark ? Color.white.opacity(0.10) : Color.black.opacity(0.055)
        let badgeStroke = isDark ? Color.white.opacity(0.18) : Color.white.opacity(0.82)
        return GlassSettingsSection("关于") {
            GlassSettingsRow(
                "VibeaseMusic",
                note: "网易云音乐第三方客户端 · 数据来自网易云音乐"
            ) {
                Text(appVersion)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.54))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(badgeFill))
                    .overlay(Capsule().strokeBorder(badgeStroke, lineWidth: 0.65))
            }
        }
    }

    @ViewBuilder
    private var accountAvatar: some View {
        if let avatarImage {
            Image(nsImage: avatarImage)
                .resizable()
                .scaledToFill()
                .frame(width: 22, height: 22)
                .clipShape(Circle())
                .overlay(
                    Circle().strokeBorder(
                        isDark ? Color.white.opacity(0.36) : Color.white.opacity(0.90),
                        lineWidth: 0.7
                    )
                )
        } else {
            Image(systemName: "person.crop.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(isDark ? Color.white.opacity(0.50) : Color.black.opacity(0.36))
                .frame(width: 22, height: 22)
        }
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
    }

    private var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.vibease.music/images", isDirectory: true)
    }

    private func updateCacheSize() {
        let dir = cacheDirectory
        DispatchQueue.global(qos: .utility).async {
            let files = (try? FileManager.default.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: [.fileSizeKey]
            )) ?? []
            let bytes = files.reduce(0) { sum, url in
                sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
            let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            DispatchQueue.main.async {
                cacheSize = formatted
            }
        }
    }

    private func clearCache() {
        NeteaseAPI.clearCache()
        Task {
            await ImageCache.shared.clearAll()
            cacheSize = String(localized: "0 字节")
            ToastCenter.shared.show(String(localized: "缓存已清除"))
        }
    }
}

// MARK: - Behind-Window Regular Liquid Glass (High-Legibility Frosted Refraction)

private struct SettingsBehindWindowGlass: NSViewRepresentable {
    let isDark: Bool

    func makeNSView(context: Context) -> NSView {
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            apply(to: glass)
            return glass
        } else {
            let vfx = NSVisualEffectView()
            vfx.material = .popover
            vfx.blendingMode = .behindWindow
            vfx.state = .active
            return vfx
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if #available(macOS 26.0, *), let glass = nsView as? NSGlassEffectView {
            apply(to: glass)
        }
    }

    @available(macOS 26.0, *)
    private func apply(to glass: NSGlassEffectView) {
        // `.regular` diffuses sharp text/art from windows behind the Settings sheet
        // so the primary display matches the calm readability of secondary displays.
        glass.style = .regular
        glass.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        glass.tintColor = isDark
            ? NSColor(white: 0.10, alpha: 0.42)
            : NSColor(white: 0.97, alpha: 0.45)
    }
}

// MARK: - Transparent Clear Liquid Glass Settings Window Configurator

private struct ClassicSettingsWindowConfigurator: NSViewRepresentable {
    final class ViewHost: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            if window.appearance != nil { window.appearance = nil }
            if window.isOpaque { window.isOpaque = false }
            if window.backgroundColor != .clear { window.backgroundColor = .clear }
            if !window.titlebarAppearsTransparent { window.titlebarAppearsTransparent = true }
            if window.titlebarSeparatorStyle != .none { window.titlebarSeparatorStyle = .none }
            window.styleMask.insert(.fullSizeContentView)
        }
    }

    func makeNSView(context: Context) -> ViewHost { ViewHost() }
    func updateNSView(_ nsView: ViewHost, context: Context) { nsView.apply() }
}

// MARK: - Glass Settings Layout Primitives

private struct GlassSettingsSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    private let cardRadius: CGFloat = 15

    init(_ title: LocalizedStringKey, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cardRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.56))
                .padding(.leading, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                content()
            }
            .background {
                shape
                    .fill(
                        LinearGradient(
                            colors: isDark
                                ? [Color.white.opacity(0.095), Color.white.opacity(0.065)]
                                : [Color.white.opacity(0.86), Color.white.opacity(0.76)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
            .clipShape(shape)
            .overlay(DualSpecularRim(cornerRadius: cardRadius, tone: .adaptive(colorScheme)))
            .shadow(
                color: .black.opacity(isDark ? 0.24 : 0.055),
                radius: isDark ? 12 : 10,
                x: 0,
                y: 4
            )
            .shadow(
                color: .black.opacity(isDark ? 0.14 : 0.03),
                radius: 2,
                x: 0,
                y: 1
            )
        }
    }
}

private struct GlassSettingsRow<Control: View>: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    @ViewBuilder var control: () -> Control

    @Environment(\.colorScheme) private var colorScheme
    private var isDark: Bool { colorScheme == .dark }

    init(
        _ title: LocalizedStringKey,
        note: LocalizedStringKey? = nil,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.title = title
        self.note = note
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.92))
                if let note {
                    Text(note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isDark ? Color.white.opacity(0.64) : Color.black.opacity(0.58))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9.5)
    }
}

private struct GlassSettingsDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06))
            .frame(height: 0.6)
            .padding(.leading, 14)
    }
}

// MARK: - Monochrome Liquid Glass Controls (Zero Red Accent)

/// Liquid Glass toggle switch using Apple's signature battery green when enabled.
private struct LiquidGlassToggle: View {
    @Binding var isOn: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    // Apple HIG system / battery green (#34C759 light, #30D158 dark)
    private var appleGreenTop: Color {
        isDark
            ? Color(red: 0.24, green: 0.85, blue: 0.40)
            : Color(red: 0.25, green: 0.82, blue: 0.39)
    }

    private var appleGreenBottom: Color {
        isDark
            ? Color(red: 0.17, green: 0.78, blue: 0.32)
            : Color(red: 0.18, green: 0.75, blue: 0.32)
    }

    var body: some View {
        Button {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.78)) {
                isOn.toggle()
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    .fill(trackFill)
                    .overlay(
                        Capsule().strokeBorder(trackStroke, lineWidth: 0.75)
                    )
                    .shadow(
                        color: isOn ? appleGreenBottom.opacity(isDark ? 0.28 : 0.22) : .clear,
                        radius: 4,
                        y: 1
                    )
                    .frame(width: 38, height: 22)

                Circle()
                    .fill(Color.white)
                    .overlay(
                        Circle().strokeBorder(
                            Color.white.opacity(0.92),
                            lineWidth: 0.6
                        )
                    )
                    .shadow(color: .black.opacity(isDark ? 0.26 : 0.16), radius: 2.5, y: 1)
                    .frame(width: 18, height: 18)
                    .padding(2)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.94, pressedOpacity: 0.88))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovering = hovering }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? "开" : "关")
    }

    private var trackFill: AnyShapeStyle {
        if isOn {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        appleGreenTop.opacity(isHovering ? 1.0 : 0.96),
                        appleGreenBottom.opacity(isHovering ? 1.0 : 0.94),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        } else {
            return AnyShapeStyle(
                isDark
                    ? Color.white.opacity(isHovering ? 0.22 : 0.15)
                    : Color.black.opacity(isHovering ? 0.16 : 0.11)
            )
        }
    }

    private var trackStroke: Color {
        if isOn {
            return Color.white.opacity(isDark ? 0.24 : 0.34)
        } else {
            return isDark ? Color.white.opacity(0.16) : Color.black.opacity(0.08)
        }
    }
}

/// Monochrome Liquid Glass segmented control with sliding crystal thumb.
private struct LiquidGlassSegmentedPicker<Option: Hashable & Identifiable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var thumbNamespace

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let selected = selection == option
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        selection = option
                    }
                } label: {
                    Text(label(option))
                        .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                        .foregroundStyle(
                            isDark
                                ? Color.white.opacity(selected ? 0.98 : 0.62)
                                : Color.black.opacity(selected ? 0.92 : 0.56)
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background {
                            if selected {
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: isDark
                                                ? [Color.white.opacity(0.24), Color.white.opacity(0.15)]
                                                : [Color.white.opacity(0.95), Color.white.opacity(0.80)],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        )
                                    )
                                    .overlay(
                                        Capsule().strokeBorder(
                                            isDark ? Color.white.opacity(0.36) : Color.white,
                                            lineWidth: 0.75
                                        )
                                    )
                                    .overlay {
                                        if !isDark {
                                            Capsule().strokeBorder(Color.black.opacity(0.06), lineWidth: 0.5)
                                        }
                                    }
                                    .shadow(color: .black.opacity(isDark ? 0.22 : 0.07), radius: 4, y: 1.5)
                                    .matchedGeometryEffect(id: "thumb", in: thumbNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2.5)
        .background {
            Capsule()
                .fill(isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.055))
                .overlay(
                    Capsule().strokeBorder(
                        isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.06),
                        lineWidth: 0.6
                    )
                )
        }
    }
}

/// Monochrome Liquid Glass dropdown menu picker.
private struct LiquidGlassMenuPicker<Option: Hashable & Identifiable>: View {
    @Binding var selection: Option
    let options: [Option]
    let label: (Option) -> String

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Menu {
            ForEach(options) { option in
                Button {
                    selection = option
                } label: {
                    if option == selection {
                        Label(label(option), systemImage: "checkmark")
                    } else {
                        Text(label(option))
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(label(selection))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isDark ? Color.white.opacity(0.55) : Color.black.opacity(0.45))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(
                    isDark
                        ? Color.white.opacity(isHovering ? 0.18 : 0.11)
                        : Color.white.opacity(isHovering ? 0.96 : 0.78)
                )
                .overlay(
                    Capsule().strokeBorder(
                        isDark ? Color.white.opacity(0.28) : Color.white,
                        lineWidth: 0.75
                    )
                )
                .overlay {
                    if !isDark {
                        Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                    }
                }
                .shadow(color: .black.opacity(isDark ? 0.18 : 0.05), radius: 4, y: 1.5)
        }
        .contentShape(Capsule())
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovering = hovering }
        }
    }
}

/// Monochrome Liquid Glass capsule action button.
private struct LiquidGlassActionButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background {
                    Capsule()
                        .fill(
                            isDark
                                ? Color.white.opacity(isHovering ? 0.20 : 0.12)
                                : Color.white.opacity(isHovering ? 0.96 : 0.76)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                isDark ? Color.white.opacity(0.30) : Color.white,
                                lineWidth: 0.75
                            )
                        )
                        .overlay {
                            if !isDark {
                                Capsule().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5)
                            }
                        }
                        .shadow(color: .black.opacity(isDark ? 0.18 : 0.05), radius: 4, y: 1.5)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(GlassPressStyle(pressScale: 0.96, pressedOpacity: 0.82))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) { isHovering = hovering }
        }
    }
}
