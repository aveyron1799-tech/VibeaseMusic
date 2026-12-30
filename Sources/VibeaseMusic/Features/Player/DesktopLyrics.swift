import AppKit
import CoreGraphics
import SwiftUI

/// LyricsX-style desktop lyrics: a borderless, transparent window that never
/// becomes key. Only the lyric box is hit-testable
/// (transparent regions pass clicks through); position is stored as two
/// 0…1 factors plus the display it belongs to, so display changes and
/// multi-monitor setups keep the lyrics where the user put them.
@MainActor
final class DesktopLyricsController {
    static let shared = DesktopLyricsController()

    private static let displayDefaultsKey = "desktopLyrics.displayKey"
    private static let xDefaultsKey = "desktopLyrics.xFactor"
    private static let yDefaultsKey = "desktopLyrics.yFactor"
    private static let panelSize = CGSize(width: 920, height: 160)

    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var dragGrabOffset: CGPoint?

    private init() {}

    var isVisible: Bool { window?.isVisible ?? false }

    func owns(_ candidate: NSWindow) -> Bool {
        window === candidate
    }

    func show() {
        if window == nil {
            let window = KeylessWindow(
                contentRect: NSRect(origin: .zero, size: Self.panelSize),
                styleMask: .borderless, backing: .buffered, defer: true
            )
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            window.sharingType = .none // keep lyrics out of screenshots/recordings
            window.isExcludedFromWindowsMenu = true
            window.isReleasedWhenClosed = false

            let host = NSHostingView(rootView: DesktopLyricsSurface())
            host.frame = NSRect(origin: .zero, size: Self.panelSize)
            host.autoresizingMask = [.width, .height]
            host.layer?.backgroundColor = .clear
            window.contentView = host
            self.window = window

            let center = NotificationCenter.default
            observers.append(center.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.updateFrame() }
            })
            observers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.updateFrame() }
            })
        }
        updateFrame()
        window?.orderFrontRegardless()
    }

    func hide() {
        dragGrabOffset = nil
        window?.orderOut(nil)
    }

    func sync(with enabled: Bool) {
        enabled ? show() : hide()
    }

    func beginDrag() {
        guard dragGrabOffset == nil, let window else { return }
        let mouse = NSEvent.mouseLocation
        dragGrabOffset = CGPoint(
            x: window.frame.midX - mouse.x,
            y: window.frame.midY - mouse.y
        )
    }

    func updateDrag() {
        guard let window, let grabOffset = dragGrabOffset else { return }
        let mouse = NSEvent.mouseLocation
        let center = CGPoint(x: mouse.x + grabOffset.x, y: mouse.y + grabOffset.y)
        let origin = CGPoint(
            x: center.x - window.frame.width / 2,
            y: center.y - window.frame.height / 2
        )
        if window.frame.origin != origin {
            window.setFrameOrigin(origin)
        }
    }

    func finishDrag() {
        guard let window else {
            dragGrabOffset = nil
            return
        }
        dragGrabOffset = nil

        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let screens = NSScreen.screens
        let screen = screens.first(where: { $0.frame.contains(center) })
            ?? screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? targetScreen()
            ?? screens.first
        guard let screen else { return }

        let visible = screen.visibleFrame
        var x = Double((center.x - visible.minX) / visible.width)
        var y = Double((visible.maxY - center.y) / visible.height)
        // magnetic snap to the screen center lines
        if abs(x - 0.5) * visible.width < 8 { x = 0.5 }
        if abs(y - 0.5) * visible.height < 8 { y = 0.5 }
        x = min(max(x, 0.02), 0.98)
        y = min(max(y, 0.02), 0.98)

        let snappedCenter = CGPoint(
            x: visible.minX + CGFloat(x) * visible.width,
            y: visible.maxY - CGFloat(y) * visible.height
        )
        window.setFrameOrigin(CGPoint(
            x: snappedCenter.x - window.frame.width / 2,
            y: snappedCenter.y - window.frame.height / 2
        ))

        let defaults = UserDefaults.standard
        defaults.set(x, forKey: Self.xDefaultsKey)
        defaults.set(y, forKey: Self.yDefaultsKey)
        let key = screen.desktopLyricsDisplayKey
        if defaults.string(forKey: Self.displayDefaultsKey) != key {
            defaults.set(key, forKey: Self.displayDefaultsKey)
        }
    }

    private func updateFrame() {
        guard let window, let screen = targetScreen() else { return }
        let visible = screen.visibleFrame
        let defaults = UserDefaults.standard
        let x = min(max(
            defaults.object(forKey: Self.xDefaultsKey) != nil
                ? defaults.double(forKey: Self.xDefaultsKey)
                : 0.5,
            0.02
        ), 0.98)
        let y = min(max(
            defaults.object(forKey: Self.yDefaultsKey) != nil
                ? defaults.double(forKey: Self.yDefaultsKey)
                : 0.9,
            0.02
        ), 0.98)
        let center = CGPoint(
            x: visible.minX + CGFloat(x) * visible.width,
            y: visible.maxY - CGFloat(y) * visible.height
        )
        let origin = CGPoint(
            x: center.x - window.frame.width / 2,
            y: center.y - window.frame.height / 2
        )
        if window.frame.origin != origin {
            window.setFrameOrigin(origin)
        }
    }

    /// Always resolve by the persisted display identity. Recomputing from
    /// `window.screen` / `NSScreen.main` on Space switches picks whichever
    /// display is active or focused at that moment and makes the lyrics hop.
    private func targetScreen() -> NSScreen? {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return nil }
        let defaults = UserDefaults.standard
        if let savedKey = defaults.string(forKey: Self.displayDefaultsKey),
           let saved = screens.first(where: { $0.desktopLyricsDisplayKey == savedKey }) {
            return saved
        }
        let screen = preferredScreen(from: screens)
        if let screen {
            defaults.set(screen.desktopLyricsDisplayKey, forKey: Self.displayDefaultsKey)
        }
        return screen
    }

    private func preferredScreen(from screens: [NSScreen]) -> NSScreen? {
        if let mainWindow = WindowManager.shared.mainWindow,
           mainWindow.isVisible,
           let windowScreen = mainWindow.screen,
           let match = screens.first(where: {
               $0.desktopLyricsDisplayKey == windowScreen.desktopLyricsDisplayKey
           }) {
            return match
        }
        return screens.first
    }
}

private extension NSScreen {
    var desktopLyricsDisplayKey: String {
        let displayID = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "display-\(displayID)"
    }
}

/// A borderless window that never steals focus.
private final class KeylessWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

// MARK: - Content

/// Transparent window surface that hosts the lyric box. The window itself
/// follows the pointer during a drag so it can cross display seams unclipped.
private struct DesktopLyricsSurface: View {
    @State private var player = PlayerService.shared
    @State private var settings = SettingsManager.shared

    var body: some View {
        DesktopLyricsBox(maxWidth: 920)
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { _ in
                        DesktopLyricsController.shared.beginDrag()
                        DesktopLyricsController.shared.updateDrag()
                    }
                    .onEnded { _ in
                        DesktopLyricsController.shared.finishDrag()
                    }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(player)
            .environment(settings)
    }
}

private struct DesktopLyricsBox: View {
    let maxWidth: CGFloat

    @Environment(PlayerService.self) private var player
    @Environment(SettingsManager.self) private var settings
    @State private var isWindowVisible = true
    @State private var lyricToken: UUID?

    private var effectivelyActive: Bool { settings.showDesktopLyrics && isWindowVisible }

    private var currentLine: LyricLine? {
        guard settings.showDesktopLyrics,
              player.isPlaying || player.activeLyricIndex != nil,
              let lyrics = player.lyrics, !lyrics.isEmpty,
              let index = player.activeLyricIndex,
              lyrics.lines.indices.contains(index) else { return nil }
        return lyrics.lines[index]
    }

    var body: some View {
        ZStack {
            if let line = currentLine, !line.text.isEmpty {
                // Crossfade the whole line as one unit. Animating only the
                // capsule size lets the new, wider text paint before the
                // background catches up, spilling text outside the box.
                lyricBox(line)
                    .id(line.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: currentLine?.id)
        .animation(.easeInOut(duration: 0.25), value: currentLine == nil)
        .frame(maxWidth: maxWidth)
        .fixedSize(horizontal: false, vertical: true)
        .onWindowVisibilityChange { visible in
            isWindowVisible = visible
        }
        .onAppear { syncObservation() }
        .onChange(of: effectivelyActive) { syncObservation() }
        .onDisappear {
            if let token = lyricToken {
                player.endLyricObservation(token)
                lyricToken = nil
            }
        }
    }

    private func syncObservation() {
        if effectivelyActive {
            if lyricToken == nil {
                lyricToken = player.beginLyricObservation()
            }
        } else if let token = lyricToken {
            player.endLyricObservation(token)
            lyricToken = nil
        }
    }

    private func lyricBox(_ line: LyricLine) -> some View {
        let radius: CGFloat = 18
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return VStack(spacing: 5) {
            Text(line.text)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.98))
                .shadow(color: .black.opacity(0.45), radius: 4, y: 1.5)
            if settings.showLyricsTranslation, let translation = line.translation {
                Text(translation)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.80))
                    .shadow(color: .black.opacity(0.40), radius: 3, y: 1)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
        .background {
            ZStack {
                BehindWindowLiquidGlass(
                    style: .clear,
                    cornerRadius: radius,
                    isDark: true,
                    forceAquaAppearance: true,
                    customTint: NSColor(white: 0.05, alpha: 0.34)
                )
                LinearGradient(
                    stops: [
                        .init(color: .white.opacity(0.14), location: 0.0),
                        .init(color: .white.opacity(0.03), location: 0.30),
                        .init(color: .clear, location: 0.58),
                        .init(color: .white.opacity(0.06), location: 1.0),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .clipShape(shape)
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .crystal))
        .background {
            GlassPanelShadow(
                cornerRadius: radius,
                isVisible: true,
                isDark: true,
                radius: 18,
                yOffset: 6
            )
        }
    }
}
