import AppKit
import SamplerCore
import SamplerUI
import SwiftUI

/// Usage: swift run SamplerPlayground [--page workbench|arrange|crate] [--size 1400x880]
///        [--pad 0...63] [--load] [--play] [--deck] [--snapshot out.png] [--delay seconds]
/// `--snapshot` captures the real window and quits.
@main
@MainActor
struct Playground {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = PlaygroundDelegate(arguments: CommandLine.arguments)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class PlaygroundDelegate: NSObject, NSApplicationDelegate {
    private let arguments: [String]
    private var window: NSWindow?
    private var session: SamplerSession?
    private var keyboard: SamplerKeyboard?

    init(arguments: [String]) { self.arguments = arguments }

    private func value(_ name: String) -> String? {
        arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let session = DemoData.session()
        self.session = session
        if let pad = value("--pad").flatMap({ Int($0) }) { session.selectPad(pad) }
        if let page = value("--page").flatMap(SamplerPage.init) { session.page = page }
        let size = value("--size")?.split(separator: "x").compactMap { Double($0) } ?? []
        let frame = CGSize(width: size.first ?? SK.defaultWindow.width, height: size.last ?? SK.defaultWindow.height)
        let window = SamplerWindow.make(session: session, size: frame)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        let keyboard = SamplerKeyboard(session: session)
        self.keyboard = keyboard
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            let isTyping = NSApp.keyWindow?.firstResponder is NSText
            return !isTyping && MainActor.assumeIsolated({ keyboard.handle(event) }) ? nil : event
        }
        Task {
            await session.activate()
            if arguments.contains("--load") {
                session.loadCurrentSong()
                while session.deck.phase != .ready { try? await Task.sleep(for: .milliseconds(50)) }
                try? await Task.sleep(for: .milliseconds(400))
                session.deck.select(Int(5.58 * session.deck.sampleRate)..<Int(11.16 * session.deck.sampleRate))
                session.deck.sliceEqually(8)
            }
            if arguments.contains("--deck") { session.playDeck() }
            if arguments.contains("--play") { session.play() }
            if let path = value("--snapshot") {
                try? await Task.sleep(for: .seconds(Double(value("--delay") ?? "") ?? 1.2))
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l\(window.windowNumber)", path]
                try? capture.run()
                capture.waitUntilExit()
                exit(capture.terminationStatus)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
