import Foundation
import SamplerCore

/// Drives sample auditioning inside the crate through the engine's source deck while
/// guarding against rapid-switching races and restoring `session.deck.buffer` on stop/exit.
@MainActor
final class CrateAuditionController {
    private var requestToken: Int = 0
    private var loadTask: Task<Void, Never>?
    private var isOwningDeck = false
    private(set) var activeAssetID: UUID?
    private(set) var activeRange: Range<Int>?

    var onStateChange: ((UUID?, Bool) -> Void)?

    /// Loads and plays `asset`'s audible region. Rapid calls invalidate earlier decodes so
    /// an older buffer can never start playing late.
    func audition(_ asset: SampleAsset, in session: SamplerSession) {
        requestToken &+= 1
        let token = requestToken
        loadTask?.cancel()
        loadTask = nil

        // Stop first so EngineSimulation resets its wall-clock deck start on the next playDeck.
        session.engine.stopDeck()
        session.songProvider?.pausePlayback()

        activeAssetID = asset.id
        activeRange = asset.startFrame..<asset.endFrame
        onStateChange?(asset.id, true)

        loadTask = Task { @MainActor [weak self] in
            do {
                let buffer = try await session.library.buffer(for: asset.id)
                guard !Task.isCancelled, let self, self.requestToken == token, session.page == .crate else { return }
                let maxFrame = max(buffer.frameCount, 1)
                let start = min(max(asset.startFrame, 0), maxFrame - 1)
                let end = min(max(asset.endFrame, start + 1), maxFrame)
                guard end > start else {
                    self.stopAndRestore(in: session)
                    return
                }
                self.activeRange = start..<end
                self.isOwningDeck = true
                session.engine.setDeckBuffer(buffer)
                session.engine.playDeck(start..<end, loop: false)
                self.onStateChange?(asset.id, true)
            } catch is CancellationError {
            } catch {
                guard let self, self.requestToken == token else { return }
                self.stopAndRestore(in: session)
                session.post(.failure, error.localizedDescription)
            }
        }
    }

    /// Toggles audition for `asset`: stops if it is already playing, otherwise starts it.
    func toggle(_ asset: SampleAsset, in session: SamplerSession) {
        if activeAssetID == asset.id, isOwningDeck, session.engine.status().deckFrame >= 0 {
            stopAndRestore(in: session)
        } else {
            audition(asset, in: session)
        }
    }

    /// Stops audition and puts the workbench's own source buffer back into the engine deck.
    func stopAndRestore(in session: SamplerSession) {
        requestToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        session.engine.stopDeck()
        if isOwningDeck {
            session.engine.setDeckBuffer(session.deck.buffer)
            isOwningDeck = false
        }
        let hadActive = activeAssetID != nil
        activeAssetID = nil
        activeRange = nil
        if hadActive {
            onStateChange?(nil, false)
        }
    }

    /// Polled from display-link frames (never SwiftUI state). Returns 0...1 while playing, or nil.
    func pollProgress(in session: SamplerSession) -> Double? {
        guard isOwningDeck, let range = activeRange, !range.isEmpty else { return nil }
        let frame = session.engine.status().deckFrame
        if frame < 0 {
            // Playback reached the end naturally; restore the workbench buffer.
            session.engine.setDeckBuffer(session.deck.buffer)
            isOwningDeck = false
            activeAssetID = nil
            activeRange = nil
            onStateChange?(nil, false)
            return nil
        }
        return min(max((frame - Double(range.lowerBound)) / Double(range.count), 0), 1)
    }
}
