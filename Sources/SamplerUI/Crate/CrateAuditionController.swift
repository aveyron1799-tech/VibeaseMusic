import Foundation
import QuartzCore
import SamplerCore

/// Drives sample auditioning inside the crate through the engine's source deck while
/// guarding against rapid-switching races, asynchronous kernel startup frames, and
/// restoring `session.deck.buffer` on stop or natural completion.
@MainActor
final class CrateAuditionController {
    private enum Phase: Equatable {
        case idle
        case loading(UUID)
        case starting(UUID, Range<Int>, since: CFTimeInterval)
        case playing(UUID, Range<Int>)
    }

    private static let startGraceSeconds: CFTimeInterval = 0.18

    private var requestToken: Int = 0
    private var loadTask: Task<Void, Never>?
    private var graceTask: Task<Void, Never>?
    private var isOwningDeck = false
    private var phase: Phase = .idle

    var activeAssetID: UUID? {
        switch phase {
        case .idle: return nil
        case .loading(let id), .starting(let id, _, _), .playing(let id, _): return id
        }
    }

    var activeRange: Range<Int>? {
        switch phase {
        case .idle, .loading: return nil
        case .starting(_, let range, _), .playing(_, let range): return range
        }
    }

    var onStateChange: ((UUID?, Bool) -> Void)?

    /// Loads and plays `asset`'s audible region. Rapid calls invalidate earlier decodes so
    /// an older buffer can never start playing late.
    func audition(_ asset: SampleAsset, in session: SamplerSession) {
        requestToken &+= 1
        let token = requestToken
        loadTask?.cancel()
        loadTask = nil
        graceTask?.cancel()
        graceTask = nil

        // Transition to `.loading` BEFORE calling `stopDeck()` so any concurrent display-link
        // poll sees `.loading` and returns `nil` without restoring or clearing state.
        phase = .loading(asset.id)
        onStateChange?(asset.id, true)

        // Stop first so EngineSimulation resets its wall-clock deck start on the next playDeck.
        session.engine.stopDeck()
        session.songProvider?.pausePlayback()

        loadTask = Task { @MainActor [weak self] in
            do {
                let buffer = try await session.library.buffer(for: asset.id)
                guard !Task.isCancelled, let self, self.requestToken == token else { return }
                guard session.page == .crate else {
                    self.stopAndRestore(in: session)
                    return
                }
                let maxFrame = max(buffer.frameCount, 1)
                let start = min(max(asset.startFrame, 0), maxFrame - 1)
                let end = min(max(asset.endFrame, start + 1), maxFrame)
                guard end > start else {
                    self.stopAndRestore(in: session)
                    return
                }
                let range = start..<end
                let startedAt = CACurrentMediaTime()
                self.isOwningDeck = true
                self.phase = .starting(asset.id, range, since: startedAt)
                session.engine.setDeckBuffer(buffer)
                session.engine.playDeck(range, loop: false)
                self.onStateChange?(asset.id, true)
                self.scheduleStartGraceFallback(token: token, in: session)
            } catch is CancellationError {
            } catch {
                guard let self, self.requestToken == token else { return }
                self.stopAndRestore(in: session)
                session.post(.failure, error.localizedDescription)
            }
        }
    }

    /// Toggles audition for `asset`: stops if it is currently loading/starting/playing,
    /// otherwise starts it.
    func toggle(_ asset: SampleAsset, in session: SamplerSession) {
        switch phase {
        case .loading(let id) where id == asset.id,
             .starting(let id, _, _) where id == asset.id:
            stopAndRestore(in: session)
        case .playing(let id, _) where id == asset.id:
            if session.engine.status().deckFrame >= 0 {
                stopAndRestore(in: session)
            } else {
                audition(asset, in: session)
            }
        default:
            audition(asset, in: session)
        }
    }

    /// Stops crate audition and restores the workbench's own source buffer only when this
    /// controller actually owns or is loading the deck, never interrupting workbench audition.
    func stopAndRestore(in session: SamplerSession) {
        let wasActive = (phase != .idle) || isOwningDeck || (loadTask != nil) || (graceTask != nil)
        guard wasActive else { return }

        requestToken &+= 1
        loadTask?.cancel()
        loadTask = nil
        graceTask?.cancel()
        graceTask = nil

        session.engine.stopDeck()
        if isOwningDeck {
            session.engine.setDeckBuffer(session.deck.buffer)
            isOwningDeck = false
        }

        let hadActive = activeAssetID != nil
        phase = .idle
        if hadActive {
            onStateChange?(nil, false)
        }
    }

    /// Polled from display-link frames (never SwiftUI state). Returns 0...1 while playing, or nil.
    func pollProgress(in session: SamplerSession) -> Double? {
        switch phase {
        case .idle, .loading:
            return nil
        case .starting(let id, let range, let since):
            guard !range.isEmpty else {
                finishNaturally(in: session)
                return nil
            }
            let frame = session.engine.status().deckFrame
            if frame >= 0 {
                phase = .playing(id, range)
                graceTask?.cancel()
                graceTask = nil
                return normalizedProgress(frame: frame, range: range)
            }
            if CACurrentMediaTime() - since >= Self.startGraceSeconds {
                finishNaturally(in: session)
                return nil
            }
            return 0
        case .playing(_, let range):
            guard !range.isEmpty else {
                finishNaturally(in: session)
                return nil
            }
            let frame = session.engine.status().deckFrame
            if frame < 0 {
                finishNaturally(in: session)
                return nil
            }
            return normalizedProgress(frame: frame, range: range)
        }
    }

    /// Fallback coupled with `CrateView`'s `.onChange(of: session.isDeckPlaying)` so auditions
    /// triggered while scrolled offscreen or via MPK pads still clean up and restore `deck.buffer`.
    func handleNaturalStopIfNeeded(in session: SamplerSession) {
        switch phase {
        case .idle, .loading:
            return
        case .starting(let id, let range, let since):
            if session.isDeckPlaying || session.engine.status().deckFrame >= 0 {
                phase = .playing(id, range)
                graceTask?.cancel()
                graceTask = nil
            } else if CACurrentMediaTime() - since >= Self.startGraceSeconds {
                finishNaturally(in: session)
            }
        case .playing:
            if !session.isDeckPlaying && session.engine.status().deckFrame < 0 {
                finishNaturally(in: session)
            }
        }
    }

    private func scheduleStartGraceFallback(token: Int, in session: SamplerSession) {
        graceTask?.cancel()
        graceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(210))
            guard !Task.isCancelled, let self, self.requestToken == token else { return }
            self.handleNaturalStopIfNeeded(in: session)
        }
    }

    private func finishNaturally(in session: SamplerSession) {
        graceTask?.cancel()
        graceTask = nil
        if isOwningDeck {
            session.engine.setDeckBuffer(session.deck.buffer)
            isOwningDeck = false
        }
        let hadActive = activeAssetID != nil
        phase = .idle
        if hadActive {
            onStateChange?(nil, false)
        }
    }

    private func normalizedProgress(frame: Double, range: Range<Int>) -> Double {
        min(max((frame - Double(range.lowerBound)) / Double(range.count), 0), 1)
    }
}
