import Foundation
import SamplerDSP

/// Contract stub, see `SamplerEngine`. Main thread only.
final class EngineSimulation: @unchecked Sendable {
    var patterns: [Int: Pattern] = [:]
    var slot = 0
    var bpm = 90.0
    var deckRange: Range<Int>?
    private var deckLoops = false
    private var deckStart = Date()
    private var startedAt: Date?
    private var lastTick = -1.0
    private var pending: [PadHit] = []
    private var flashes: [Int: Date] = [:]

    func start() { startedAt = Date(); lastTick = -1 }
    func stop() { startedAt = nil }

    func playDeck(_ range: Range<Int>, loop: Bool) {
        if deckRange == nil { deckStart = Date() }
        deckRange = range
        deckLoops = loop
    }

    private var absoluteTick: Double {
        startedAt.map { Date().timeIntervalSince($0) * bpm / 60 * Double(SamplerConstants.ppq) } ?? 0
    }

    private var deckFrame: Double {
        guard let range = deckRange, !range.isEmpty else { return -1 }
        let elapsed = Date().timeIntervalSince(deckStart) * 44_100
        if deckLoops { return Double(range.lowerBound) + elapsed.truncatingRemainder(dividingBy: Double(range.count)) }
        return elapsed < Double(range.count) ? Double(range.lowerBound) + elapsed : -1
    }

    func hit(pad: Int, velocity: Double, semitones: Double, source: HitSource, isRelease: Bool) {
        let length = Double(patterns[slot]?.lengthTicks ?? SamplerConstants.ticksPerBar)
        let deck = deckFrame
        pending.append(PadHit(pad: pad, velocity: velocity, semitones: semitones, source: source,
                              isRelease: isRelease, tick: absoluteTick.truncatingRemainder(dividingBy: length),
                              absoluteTick: absoluteTick, patternSlot: startedAt == nil ? nil : slot,
                              deckFrame: deck < 0 ? nil : deck, transportPlaying: startedAt != nil))
        if !isRelease { flashes[pad] = Date() }
    }

    func drain() -> [PadHit] {
        if startedAt != nil, let pattern = patterns[slot] {
            let length = Double(pattern.lengthTicks)
            let now = absoluteTick
            for event in pattern.events {
                let base = Double(event.tick) + (max(lastTick, 0) / length).rounded(.down) * length
                for tick in [base, base + length] where tick > lastTick && tick <= now {
                    flashes[event.pad] = Date()
                    pending.append(PadHit(pad: event.pad, velocity: event.velocity, semitones: event.semitones,
                                          source: .sequencer, tick: Double(event.tick), absoluteTick: tick,
                                          patternSlot: slot, transportPlaying: true))
                }
            }
            lastTick = now
        }
        defer { pending.removeAll() }
        return pending
    }

    func fill(_ base: SDStatus) -> SDStatus {
        var status = base
        let length = Double(patterns[slot]?.lengthTicks ?? SamplerConstants.ticksPerBar)
        status.playing = startedAt != nil
        status.absoluteTick = absoluteTick
        status.tick = absoluteTick.truncatingRemainder(dividingBy: length)
        status.patternSlot = startedAt == nil ? -1 : Int32(slot)
        status.deckFrame = deckFrame
        status.renderLoad = 0.04
        let now = Date()
        var peak: Float = 0
        withUnsafeMutableBytes(of: &status.padPeak) { peaks in
            withUnsafeMutableBytes(of: &status.padPlayhead) { heads in
                let peaks = peaks.bindMemory(to: Float.self)
                let heads = heads.bindMemory(to: Float.self)
                for (pad, date) in flashes where pad < peaks.count {
                    let age = now.timeIntervalSince(date)
                    guard age < 0.6 else { continue }
                    peaks[pad] = Float(exp(-age * 7) * 0.8)
                    heads[pad] = Float(age / 0.6)
                    peak = max(peak, peaks[pad])
                }
            }
        }
        status.masterPeakL = peak
        status.masterPeakR = peak * 0.92
        return status
    }
}
