import AppKit
import SamplerCore

/// Computer-keyboard playing and shortcuts. Key codes rather than characters, so the layout
/// and an active Chinese input method do not matter.
@MainActor
public final class SamplerKeyboard {
    private let session: SamplerSession
    private var held: [UInt16: (pad: Int, semitones: Double)] = [:]

    public init(session: SamplerSession) { self.session = session }

    /// Pad 1 is Z: the block Z-V, A-F, Q-R, 1-4 mirrors the 4x4 grid.
    private static let padKeys: [UInt16] = [6, 7, 8, 9, 0, 1, 2, 3, 12, 13, 14, 15, 18, 19, 20, 21]
    private static let padLabels = ["Z", "X", "C", "V", "A", "S", "D", "F", "Q", "W", "E", "R", "1", "2", "3", "4"]

    /// Chromatic computer-keyboard piano layout (Ableton / Logic style):
    /// A(C) W(C#) S(D) E(D#) D(E) F(F) T(F#) G(G) Y(G#) H(A) U(A#) J(B) K(C+1) O(C#+1) L(D+1)
    private static let pianoKeySemitones: [UInt16: Int] = [
        0: 0,   // A -> C
        13: 1,  // W -> C#
        1: 2,   // S -> D
        14: 3,  // E -> D#
        2: 4,   // D -> E
        3: 5,   // F -> F
        17: 6,  // T -> F#
        5: 7,   // G -> G
        16: 8,  // Y -> G#
        4: 9,   // H -> A
        32: 10, // U -> A#
        38: 11, // J -> B
        40: 12, // K -> C+1
        31: 13, // O -> C#+1
        37: 14, // L -> D+1
    ]

    static func label(forPad pad: Int) -> String { padLabels[pad] }

    /// Returns true when the event was used.
    public func handle(_ event: NSEvent) -> Bool {
        if event.type == .keyUp {
            guard let active = held.removeValue(forKey: event.keyCode) else { return event.keyCode == 49 }
            if active.pad >= 0 {
                session.releasePad(active.pad, semitones: active.semitones)
            }
            return true
        }
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .option, .control])

        // Option + Z–4 previews waveform deck slices 1–16 directly at any time on the workbench.
        if mods == .option, session.page == .workbench, session.deck.isReady,
           let index = Self.padKeys.firstIndex(of: event.keyCode) {
            guard !event.isARepeat else { return true }
            if session.previewSlice(at: index) {
                held[event.keyCode] = (-1, 0)
                return true
            }
            return false
        }

        guard mods.isEmpty else { return false }

        // Chromatic piano keyboard input when in Piano Roll mode with keyboard piano enabled.
        if session.page == .workbench, session.sequencerMode == .pianoRoll, session.isPianoKeyboardInputOn {
            if event.keyCode == 6 { // Z -> octave down
                guard !event.isARepeat else { return true }
                session.pianoOctaveOffset = max(session.pianoOctaveOffset - 1, -2)
                return true
            }
            if event.keyCode == 7 { // X -> octave up
                guard !event.isARepeat else { return true }
                session.pianoOctaveOffset = min(session.pianoOctaveOffset + 1, 2)
                return true
            }
            if let baseSemi = Self.pianoKeySemitones[event.keyCode] {
                guard !event.isARepeat, held[event.keyCode] == nil else { return true }
                let semitones = Double(min(max(baseSemi + session.pianoOctaveOffset * 12, -24), 24))
                let pad = session.selectedPad
                held[event.keyCode] = (pad, semitones)
                session.hitPad(pad, velocity: event.modifierFlags.contains(.shift) ? 1 : 0.85, semitones: semitones)
                return true
            }
        }

        if let index = Self.padKeys.firstIndex(of: event.keyCode) {
            guard !event.isARepeat, held[event.keyCode] == nil else { return true }
            if session.page == .workbench, session.deck.isReady, session.deck.isSlicePreviewMode {
                held[event.keyCode] = (-1, 0)
                _ = session.previewSlice(at: index)
                return true
            }
            let pad = session.bank * SamplerConstants.padsPerBank + index
            held[event.keyCode] = (pad, 0)
            session.selectPad(pad)
            session.hitPad(pad, velocity: event.modifierFlags.contains(.shift) ? 1 : 0.8)
            return true
        }

        guard !event.isARepeat else { return event.keyCode == 49 }
        switch event.keyCode {
        case 49: // Space: context-aware play/stop (Shift+Space always toggles sequencer)
            if event.modifierFlags.contains(.shift) {
                session.togglePlay()
            } else {
                session.togglePrimaryPlay()
            }
        // On the other pages Return and Delete belong to the selected record or section.
        case 36 where session.page == .workbench: session.toggleRecord()
        case 48 where session.page == .workbench: session.toggleDeck() // Tab
        case 35 where session.page == .workbench && session.deck.isReady: // P
            session.playbackFocus = .deck
            session.deck.isSlicePreviewMode.toggle()
        case 123 where session.page == .workbench && session.deck.isReady && session.deck.slices.count > 1: // Left arrow
            _ = session.previewAdjacentSlice(delta: -1)
        case 124 where session.page == .workbench && session.deck.isReady && session.deck.slices.count > 1: // Right arrow
            _ = session.previewAdjacentSlice(delta: 1)
        case 53 where session.page == .workbench: // Esc: stop audio -> exit mode -> clear slice focus -> clear selection
            if session.isPlaying || session.isDeckPlaying {
                session.stopAllAudio()
            } else if session.isPianoKeyboardInputOn {
                session.isPianoKeyboardInputOn = false
            } else if session.deck.isSlicePreviewMode {
                session.deck.isSlicePreviewMode = false
            } else if session.deck.isLiveChop {
                session.deck.isLiveChop = false
            } else if session.deck.previewedSliceIndex != nil || session.deck.lastAuditionedRange != nil {
                session.deck.clearAuditionFocus()
            } else if session.deck.selection != nil {
                session.deck.select(nil)
            } else {
                session.engine.allNotesOff()
            }
        case 51 where session.page == .workbench && session.sequencerMode == .steps,
             117 where session.page == .workbench && session.sequencerMode == .steps:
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
        for active in held.values where active.pad >= 0 {
            session.releasePad(active.pad, semitones: active.semitones)
        }
        held.removeAll()
    }
}
