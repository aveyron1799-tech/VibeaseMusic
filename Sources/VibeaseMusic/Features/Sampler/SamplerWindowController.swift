import AppKit
import SamplerCore
import SamplerUI

/// Owns the sampler window. The session outlives the window, so closing and reopening keeps
/// the song on the bench and the undo history.
@MainActor
final class SamplerWindowController: NSObject, NSWindowDelegate {
    static let shared = SamplerWindowController()

    private(set) var window: NSWindow?
    private var session: SamplerSession?
    private var keyboard: SamplerKeyboard?
    private let songSource = PlayerSongSource()

    var isKey: Bool { window?.isKeyWindow == true }
    var ownsKeyWindow: Bool {
        guard let window, let key = NSApp.keyWindow else { return false }
        return key === window || key.parent === window || key.sheetParent === window
    }

    func show(loadingCurrentSong: Bool = false) {
        let session = session ?? makeSession()
        let isOpening = window?.isVisible != true
        if window == nil {
            let window = SamplerWindow.make(session: session)
            window.delegate = self
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        Task {
            if isOpening { await session.activate() }
            guard loadingCurrentSong else { return }
            session.page = .workbench
            // Asking again for the song already on the bench must not throw its slices away.
            if session.deck.editingAssetID != nil || session.deck.source?.trackID != songSource.currentSong?.trackID
                || !session.deck.isReady {
                session.loadCurrentSong()
            }
        }
    }

    private func makeSession() -> SamplerSession {
        let session = SamplerSession(library: SampleLibrary(root: SampleLibrary.defaultRoot))
        session.songProvider = songSource
        self.session = session
        keyboard = SamplerKeyboard(session: session)
        return session
    }

    func handle(_ event: NSEvent) -> Bool {
        guard let window, window.isKeyWindow, window.attachedSheet == nil, event.window === window else { return false }
        guard let session, let keyboard else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, event.keyCode == 6, modifiers == .command || modifiers == [.command, .shift] {
            modifiers.contains(.shift) ? session.redoLatest() : session.undoLatest()
            return true
        }
        return keyboard.handle(event)
    }

    func flush() { session?.flush() }

    func windowDidResignKey(_ notification: Notification) { keyboard?.releaseAll() }

    func windowDidMiniaturize(_ notification: Notification) {
        session?.suspendIdleEngineIfPossible()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow,
              !window.occlusionState.contains(.visible) else { return }
        session?.suspendIdleEngineIfPossible()
    }

    func window(_ window: NSWindow,
                willUseFullScreenPresentationOptions proposedOptions: NSApplication.PresentationOptions = []) -> NSApplication.PresentationOptions {
        [.fullScreen, .autoHideMenuBar]
    }

    func windowWillClose(_ notification: Notification) {
        keyboard?.releaseAll()
        session?.deactivate()
    }
}
