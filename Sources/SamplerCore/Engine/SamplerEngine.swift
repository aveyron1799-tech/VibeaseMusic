import Foundation
import SamplerDSP

public enum HitSource: UInt8, Sendable { case ui = 0, midi = 1, sequencer = 2 }

public struct PadHit: Sendable {
    public var pad: Int
    public var velocity: Double
    public var semitones: Double
    public var source: HitSource
    public var isRelease: Bool
    /// Transport position when the kernel started the voice.
    public var tick: Double
    public var absoluteTick: Double
    public var patternSlot: Int?
    /// Source deck playhead at the hit, when the deck was running.
    public var deckFrame: Double?
    public var transportPlaying: Bool

    public init(pad: Int, velocity: Double, semitones: Double = 0, source: HitSource,
                isRelease: Bool = false, tick: Double = 0, absoluteTick: Double = 0,
                patternSlot: Int? = nil, deckFrame: Double? = nil, transportPlaying: Bool = false) {
        self.pad = pad
        self.velocity = velocity
        self.semitones = semitones
        self.source = source
        self.isRelease = isRelease
        self.tick = tick
        self.absoluteTick = absoluteTick
        self.patternSlot = patternSlot
        self.deckFrame = deckFrame
        self.transportPlaying = transportPlaying
    }
}

public enum EngineError: LocalizedError {
    case outputUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .outputUnavailable(let reason): return String(localized: "无法打开音频输出：\(reason)")
        }
    }
}

/// Owns the kernel and its audio output. All members are main-thread only except those
/// marked otherwise.
public final class SamplerEngine: @unchecked Sendable {
    /// Buffer sizes offered in the audio settings menu.
    public static let bufferSizes = [64, 128, 256, 512]

    public private(set) var isRunning = false
    public private(set) var sampleRate: Double = 48_000
    /// Output latency in seconds: device + safety offset + buffer.
    public private(set) var outputLatency: TimeInterval = 0
    public var preferredBufferSize = 128

    let kernel: OpaquePointer

    public init() {
        kernel = sd_create(48_000, 4096)
    }

    deinit { sd_destroy(kernel) }

    /// Opens the default output device. Safe to call again after a failure or device change.
    public func start() throws { isRunning = true }
    public func stop() { isRunning = false }

    /// Lock-free. Any thread. Cheap enough to call once per display frame.
    public func status() -> SDStatus {
        var status = SDStatus()
        sd_get_status(kernel, &status)
        return simulation.fill(status)
    }

    /// Hits since the last call, in order. Also returns retired sample memory to ARC.
    public func drainHits() -> [PadHit] { simulation.drain() }

    // Contract stub: fakes transport, playheads and hits from the wall clock so interface
    // work does not wait for the kernel. Remove together with the stub kernel.
    private let simulation = EngineSimulation()

    // MARK: Samples

    public func setBuffer(_ buffer: SampleBuffer?, pad: Int) {}
    public func setParams(_ params: SDPadParams, pad: Int) {}

    // MARK: Performance (`source: .midi` may be called from the CoreMIDI thread)

    public func trigger(pad: Int, velocity: Double, semitones: Double = 0, source: HitSource) {
        simulation.hit(pad: pad, velocity: velocity, semitones: semitones, source: source, isRelease: false)
    }
    public func release(pad: Int, semitones: Double = 0, source: HitSource) {
        simulation.hit(pad: pad, velocity: 0, semitones: semitones, source: source, isRelease: true)
    }
    public func setBend(semitones: Double) {}
    public func allNotesOff() {}

    // MARK: Sequencer

    /// `armTicks` maps freshly recorded events to the absolute tick before which they stay silent.
    public func setPattern(_ pattern: Pattern?, slot: Int, armTicks: [UUID: Double] = [:]) {
        simulation.patterns[slot] = pattern
    }
    public func setSections(_ sections: [SDSection]) {}
    public func setSongMode(_ enabled: Bool) {}
    public func selectPattern(slot: Int, immediately: Bool) { simulation.slot = slot }
    public func setTempo(_ bpm: Double) { simulation.bpm = bpm }
    public func setSwing(_ amount: Double) {}
    public func setMetronome(_ enabled: Bool, gain: Double = 0.5) {}
    public func play(countInBeats: Int = 0) { simulation.start() }
    public func stopTransport() { simulation.stop() }
    public func locate(tick: Double) {}
    public func locate(section: Int) {}
    public func setMaster(_ params: SDMasterParams) {}

    // MARK: Source deck

    public func setDeckBuffer(_ buffer: SampleBuffer?) {}
    public func playDeck(_ range: Range<Int>, loop: Bool) { simulation.playDeck(range, loop: loop) }
    public func setDeckRange(_ range: Range<Int>, loop: Bool) { simulation.playDeck(range, loop: loop) }
    public func stopDeck() { simulation.deckRange = nil }
}

/// Conversions between the document model and kernel structs, shared by live playback and
/// offline rendering so an export always matches what was heard.
public enum KernelMapping {
    public static func gain(db: Double) -> Float { db <= -60 ? 0 : Float(pow(10, db / 20)) }

    /// `region` overrides the pad's own region, used when a tempo-synced buffer replaces the file.
    public static func params(_ pad: PadSettings, region: Range<Int>? = nil,
                              includesTune: Bool = true) -> SDPadParams {
        var p = SDPadParams()
        p.startFrame = Double(region?.lowerBound ?? pad.startFrame)
        p.endFrame = Double(region?.upperBound ?? pad.endFrame)
        p.gain = gain(db: pad.gainDb)
        p.pan = Float(pad.pan)
        p.semitones = includesTune ? Float(pad.semitones + pad.cents / 100) : 0
        p.attackMs = Float(pad.attackMs)
        p.releaseMs = Float(pad.releaseMs)
        p.cutoffHz = Float(pad.cutoffHz)
        p.resonance = Float(pad.resonance)
        p.drive = Float(pad.drive)
        p.crush = Float(pad.crush)
        p.delaySend = Float(pad.delaySend)
        p.reverbSend = Float(pad.reverbSend)
        p.velocitySensitivity = Float(pad.velocitySensitivity)
        p.playMode = Int32(pad.playMode.rawValue)
        p.filterType = Int32(pad.filter.rawValue)
        p.chokeGroup = Int32(pad.chokeGroup)
        p.reverse = pad.reverse
        p.mono = pad.mono
        p.mute = pad.mute
        p.solo = pad.solo
        return p
    }

    public static func master(_ m: MasterSettings) -> SDMasterParams {
        var p = SDMasterParams()
        p.gain = gain(db: m.gainDb)
        p.delayBeats = Float(m.delayBeats)
        p.delayFeedback = Float(m.delayFeedback)
        p.delayTone = Float(m.delayTone)
        p.reverbSize = Float(m.reverbSize)
        p.reverbDamping = Float(m.reverbDamping)
        p.compressor = Float(m.compressor)
        p.djFilter = Float(m.djFilter)
        p.limiter = m.limiter
        return p
    }

    public static func events(_ pattern: Pattern, armTicks: [UUID: Double] = [:]) -> [SDEvent] {
        pattern.events
            .filter { $0.tick >= 0 && $0.tick < pattern.lengthTicks && (0..<SamplerConstants.padCount).contains($0.pad) }
            .sorted { ($0.tick, $0.pad) < ($1.tick, $1.pad) }
            .map { event in
                var e = SDEvent()
                e.tick = UInt32(event.tick)
                e.durationTicks = UInt32(max(event.duration, 0))
                e.armTick = armTicks[event.id] ?? 0
                e.velocity = Float(event.velocity)
                e.semitones = Float(event.semitones)
                e.probability = Float(event.probability)
                e.pad = UInt16(event.pad)
                e.ratchet = UInt16(min(max(event.ratchet, 1), 8))
                return e
            }
    }

    public static func sections(_ project: SamplerProject) -> [SDSection] {
        project.arrangement.compactMap { section in
            guard let slot = project.patternIndex(section.patternID) else { return nil }
            var s = SDSection()
            s.patternSlot = UInt32(slot)
            s.repeats = UInt32(max(section.repeats, 1))
            s.mutedPads = section.mutedPads.reduce(into: UInt64(0)) { mask, pad in
                if (0..<64).contains(pad) { mask |= UInt64(1) << UInt64(pad) }
            }
            return s
        }
    }
}
