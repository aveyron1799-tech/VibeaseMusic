import AppKit
import SwiftUI

/// LyricsX-style desktop lyrics: a borderless, transparent, screen-sized
/// window that never becomes key. Only the lyric box is hit-testable
/// (transparent regions pass clicks through); position is stored as two
/// 0…1 factors so display changes and multi-monitor setups just work.
@MainActor
final class DesktopLyricsController {
    static let shared = DesktopLyricsController()

    private var window: NSWindow?
    private var observers: [NSObjectProtocol] = []

    private init() {}

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let window = KeylessWindow(
                contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: true
            )
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.sharingType = .none // keep lyrics out of screenshots/recordings
            window.isReleasedWhenClosed = false

            let host = NSHostingView(rootView: DesktopLyricsSurface())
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
        window?.orderOut(nil)
    }

    func sync(with enabled: Bool) {
        enabled ? show() : hide()
    }

    private func updateFrame() {
        guard let window else { return }
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        window.setFrame(screen.visibleFrame, display: true)
    }
}

/// A borderless window that never steals focus.
private final class KeylessWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Content

/// Screen-sized transparent surface positioning the lyric box by two 0…1
/// factors (x from left, y from top), draggable with an 8pt center snap.
private struct DesktopLyricsSurface: View {
    @State private var player = PlayerService.shared
    @State private var settings = SettingsManager.shared

    @AppStorage("desktopLyrics.xFactor") private var xFactor = 0.5
    @AppStorage("desktopLyrics.yFactor") private var yFactor = 0.9
    @State private var dragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            let base = CGPoint(x: geo.size.width * xFactor, y: geo.size.height * yFactor)
            let maxWidth = max(320, min(geo.size.width - 80, 920))
            DesktopLyricsBox(maxWidth: maxWidth)
                .position(x: base.x + dragOffset.width, y: base.y + dragOffset.height)
                .gesture(
                    // Global coordinate space: measuring the drag in the box's
                    // own (moving) space feedback-loops and flings it off screen.
                    DragGesture(coordinateSpace: .global)
                        .onChanged { value in
                            dragOffset = value.translation
                        }
                        .onEnded { value in
                            var x = (base.x + value.translation.width) / geo.size.width
                            var y = (base.y + value.translation.height) / geo.size.height
                            // magnetic snap to the screen center lines
                            if abs(x - 0.5) * geo.size.width < 8 { x = 0.5 }
                            if abs(y - 0.5) * geo.size.height < 8 { y = 0.5 }
                            xFactor = min(max(x, 0.02), 0.98)
                            yFactor = min(max(y, 0.02), 0.98)
                            dragOffset = .zero
                        }
                )
        }
        .environment(player)
        .environment(settings)
    }
}

private struct DesktopLyricsBox: View {
    let maxWidth: CGFloat

    @Environment(PlayerService.self) private var player
    @Environment(SettingsManager.self) private var settings

    // Fixed tones: the box floats over arbitrary desktops, so it must not
    // follow the app's light/dark paper.
    private static let paperWhite = Color(red: 0.99, green: 0.97, blue: 0.93)
    private static let sumi = Color(red: 0.08, green: 0.075, blue: 0.065)

    private var currentLine: LyricLine? {
        guard settings.showDesktopLyrics,
              player.isPlaying || player.activeLyricIndex != nil,
              let lyrics = player.lyrics, !lyrics.isEmpty,
              let index = player.activeLyricIndex,
              lyrics.lines.indices.contains(index) else { return nil }
        return lyrics.lines[index]
    }

    var body: some View {
        Group {
            if let line = currentLine, !line.text.isEmpty {
                // The box itself stays put; only the text crossfades and the
                // capsule width eases to the new line's size.
                if settings.uiTheme == .washi {
                    washiBox(line)
                        .transition(.opacity)
                } else {
                    classicBox(line)
                        .transition(.opacity)
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: currentLine?.id)
        .animation(.easeInOut(duration: 0.25), value: currentLine == nil)
        .frame(maxWidth: maxWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func washiBox(_ line: LyricLine) -> some View {
        VStack(spacing: 5) {
            Text(line.text)
                .font(.serif(27, .bold))
                .tracking(1)
                .foregroundStyle(Self.paperWhite)
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
                .contentTransition(.opacity)
            if settings.showLyricsTranslation, let translation = line.translation {
                Text(translation)
                    .font(.serif(16, .semibold))
                    .foregroundStyle(Self.paperWhite.opacity(0.8))
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                    .contentTransition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 28)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .fill(Self.sumi.opacity(0.5))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .strokeBorder(Self.paperWhite.opacity(0.12), lineWidth: 0.75)
                )
        )
        .overlay(alignment: .topLeading) {
            Circle()
                .fill(Theme.accent)
                .frame(width: 4, height: 4)
                .padding(9)
                .accessibilityHidden(true)
        }
    }

    private func classicBox(_ line: LyricLine) -> some View {
        VStack(spacing: 5) {
            Text(line.text)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 3, y: 1)
                .contentTransition(.opacity)
            if settings.showLyricsTranslation, let translation = line.translation {
                Text(translation)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.78))
                    .shadow(color: .black.opacity(0.5), radius: 2, y: 1)
                    .contentTransition(.opacity)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .padding(.horizontal, 26)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(.black.opacity(0.42))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(0.1), lineWidth: 0.5)
                )
        )
    }
}
