import Foundation
import SamplerCore

/// Bridges viewport updates between the main waveform, the overview strip and zoom keys
/// directly on AppKit layers without triggering 60 fps SwiftUI view-tree rebuilds.
@MainActor
final class DeckViewportCoordinator {
    static let minimumVisibleFrames: Double = 60

    private var listeners: [UUID: (Range<Double>) -> Void] = [:]
    private(set) var visible: Range<Double> = 0..<1

    func subscribe(_ handler: @escaping (Range<Double>) -> Void) -> UUID {
        let id = UUID()
        listeners[id] = handler
        return id
    }

    func unsubscribe(_ id: UUID) {
        listeners[id] = nil
    }

    /// Clamps `range` inside `0...totalFrames` while enforcing the ~60-sample minimum zoom span.
    static func clamped(_ range: Range<Double>, totalFrames: Int) -> Range<Double> {
        let total = Double(max(totalFrames, 1))
        let minSpan = min(minimumVisibleFrames, total)
        let rawSpan = range.upperBound - range.lowerBound
        let span = min(max(rawSpan, minSpan), total)
        var lower = range.lowerBound
        if lower < 0 { lower = 0 }
        if lower + span > total { lower = max(total - span, 0) }
        return lower..<(lower + span)
    }

    /// Computes a zoomed range keeping the audio frame under `anchorFraction` (0...1) stationary.
    static func zoomed(from current: Range<Double>, factor: Double, anchorFraction: Double, totalFrames: Int) -> Range<Double> {
        let total = Double(max(totalFrames, 1))
        let minSpan = min(minimumVisibleFrames, total)
        let u = min(max(anchorFraction, 0), 1)
        let oldSpan = max(current.upperBound - current.lowerBound, 1)
        let anchorFrame = current.lowerBound + u * oldSpan
        let newSpan = min(max(oldSpan * factor, minSpan), total)
        let newLower = anchorFrame - u * newSpan
        return clamped(newLower..<(newLower + newSpan), totalFrames: totalFrames)
    }

    func setVisible(_ range: Range<Double>, in deck: SourceDeck, sourceID: UUID? = nil) {
        let clampedRange = Self.clamped(range, totalFrames: deck.frameCount)
        if abs(clampedRange.lowerBound - visible.lowerBound) < 1e-6,
           abs(clampedRange.upperBound - visible.upperBound) < 1e-6,
           abs(clampedRange.lowerBound - deck.visible.lowerBound) < 1e-6,
           abs(clampedRange.upperBound - deck.visible.upperBound) < 1e-6 {
            return
        }
        visible = clampedRange
        if abs(deck.visible.lowerBound - clampedRange.lowerBound) > 1e-6
            || abs(deck.visible.upperBound - clampedRange.upperBound) > 1e-6 {
            deck.visible = clampedRange
        }
        for (id, listener) in listeners where id != sourceID {
            listener(clampedRange)
        }
    }

    /// Pulls an externally mutated `deck.visible` (e.g. after loading audio or unit/playground edits).
    func syncFromDeck(_ deck: SourceDeck) {
        let target = Self.clamped(deck.visible, totalFrames: deck.frameCount)
        guard abs(target.lowerBound - visible.lowerBound) > 1e-6
            || abs(target.upperBound - visible.upperBound) > 1e-6 else { return }
        visible = target
        for listener in listeners.values {
            listener(target)
        }
    }

    func zoomToSelection(in deck: SourceDeck) {
        guard let selection = deck.selection, !selection.isEmpty else { return }
        let span = Double(selection.count)
        let margin = max(span * 0.05, 8)
        setVisible((Double(selection.lowerBound) - margin)..<(Double(selection.upperBound) + margin), in: deck)
    }

    func zoomToWholeSong(in deck: SourceDeck) {
        setVisible(0..<Double(max(deck.frameCount, 1)), in: deck)
    }
}
