import AppKit
import SamplerCore

/// Computer-keyboard playing and shortcuts. Key codes rather than characters, so the layout
/// and an active Chinese input method do not matter.
@MainActor
public final class SamplerKeyboard {
    private let session: SamplerSession
    private var held: [UInt16: Int] = [:]

    public init(session: SamplerSession) { self.session = session }

    /// Pad 1 is Z: the block Z-V, A-F, Q-R, 1-4 mirrors the 4x4 grid.
    private static let padKeys: [UInt16] = [6, 7, 8, 9, 0, 1, 2, 3, 12, 13, 14, 15, 18, 19, 20, 21]
    private static let padLabels = ["Z", "X", "C", "V", "A", "S", "D", "F", "Q", "W", "E", "R", "1", "2", "3", "4"]

    static func label(forPad pad: Int) -> String { padLabels[pad] }

    /// Returns true when the event was used.
    public func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard let pad = held.removeValue(forKey: event.keyCode) else { return event.keyCode == 49 }
            session.releasePad(pad)
            return true
        }
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }
        if let index = Self.padKeys.firstIndex(of: event.keyCode) {
            guard !event.isARepeat, held[event.keyCode] == nil else { return true }
            let pad = session.bank * SamplerConstants.padsPerBank + index
            held[event.keyCode] = pad
            session.selectPad(pad)
            session.hitPad(pad, velocity: event.modifierFlags.contains(.shift) ? 1 : 0.8)
            return true
        }
        guard !event.isARepeat else { return event.keyCode == 49 }
        switch event.keyCode {
        case 49: session.togglePlay()                    // Space
        // On the other pages Return and Delete belong to the selected record or section.
        case 36 where session.page == .workbench: session.toggleRecord()
        case 48 where session.page == .workbench: session.toggleDeck() // Tab
        case 51 where session.page == .workbench, 117 where session.page == .workbench:
            session.clearPattern(pad: session.selectedPad)
        case 122: session.page = .workbench              // F1
        case 120: session.page = .arrange                // F2
        case 99: session.page = .crate                   // F3
        case 33: session.selectBank(session.bank - 1)    // [
        case 30: session.selectBank(session.bank + 1)    // ]
        default: return false
        }
        return true
    }

    /// Call when the window loses focus: its key-up events go elsewhere.
    public func releaseAll() {
        for pad in held.values { session.releasePad(pad) }
        held.removeAll()
    }
}
