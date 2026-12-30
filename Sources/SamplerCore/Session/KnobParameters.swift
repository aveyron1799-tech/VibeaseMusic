import Foundation

/// Eight parameters at a time, in the same 2x4 arrangement as the MPK mini's knobs.
public enum KnobPage: String, CaseIterable, Sendable {
    case sample, tone, master

    public var title: String {
        switch self {
        case .sample: return String(localized: "采样")
        case .tone: return String(localized: "音色")
        case .master: return String(localized: "总线")
        }
    }

    public var parameters: [KnobParameter] {
        switch self {
        case .sample: return [.start, .end, .tune, .fine, .attack, .release, .volume, .pan]
        case .tone: return [.cutoff, .resonance, .drive, .crush, .delaySend, .reverbSend, .velocity, .choke]
        case .master: return [.delayTime, .delayFeedback, .delayTone, .reverbSize, .reverbDamping, .compressor, .swing, .masterGain]
        }
    }
}

public enum KnobParameter: String, CaseIterable, Identifiable, Sendable {
    case start, end, tune, fine, attack, release, volume, pan
    case cutoff, resonance, drive, crush, delaySend, reverbSend, velocity, choke
    case delayTime, delayFeedback, delayTone, reverbSize, reverbDamping, compressor, swing, masterGain

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .start: return String(localized: "起点")
        case .end: return String(localized: "终点")
        case .tune: return String(localized: "音高")
        case .fine: return String(localized: "微调")
        case .attack: return String(localized: "起音")
        case .release: return String(localized: "释音")
        case .volume: return String(localized: "音量")
        case .pan: return String(localized: "声像")
        case .cutoff: return String(localized: "截止")
        case .resonance: return String(localized: "共振")
        case .drive: return String(localized: "过载")
        case .crush: return String(localized: "降质")
        case .delaySend: return String(localized: "延迟")
        case .reverbSend: return String(localized: "混响")
        case .velocity: return String(localized: "力度")
        case .choke: return String(localized: "分组")
        case .delayTime: return String(localized: "延迟时间")
        case .delayFeedback: return String(localized: "反馈")
        case .delayTone: return String(localized: "延迟音色")
        case .reverbSize: return String(localized: "空间")
        case .reverbDamping: return String(localized: "阻尼")
        case .compressor: return String(localized: "压缩")
        case .swing: return String(localized: "摇摆")
        case .masterGain: return String(localized: "总音量")
        }
    }

    /// Knobs that rest at the centre draw their arc from 12 o'clock.
    public var isBipolar: Bool { [.tune, .fine, .pan].contains(self) }

    public var defaultNormalized: Double {
        switch self {
        case .tune, .fine, .pan: return 0.5
        case .start, .attack, .resonance, .drive, .crush, .delaySend, .reverbSend, .choke, .swing: return 0
        case .end, .cutoff: return 1
        case .release: return Self.timeToNormalized(12, max: 4000)
        case .volume, .masterGain: return Self.dbToNormalized(0)
        case .velocity: return 0.8
        case .delayTime: return 3.0 / 7
        case .delayFeedback: return 0.35 / 0.95
        case .delayTone, .reverbDamping: return 0.5
        case .reverbSize: return 0.45
        case .compressor: return 0.2
        }
    }

    private static let delayTimes: [Double] = [0.25, 1.0 / 3, 0.5, 0.75, 1, 1.5, 2, 4]
    private static let delayNames = ["1/16", "1/8T", "1/8", "1/8.", "1/4", "1/4.", "1/2", "1/1"]

    // -60...+6 dB with half the travel above -12 dB.
    private static func dbToNormalized(_ db: Double) -> Double {
        if db <= -60 { return 0 }
        return db < -12 ? (db + 60) / 48 * 0.5 : 0.5 + (min(db, 6) + 12) / 18 * 0.5
    }
    private static func normalizedToDb(_ value: Double) -> Double {
        value < 0.5 ? -60 + value / 0.5 * 48 : -12 + (value - 0.5) / 0.5 * 18
    }
    private static func timeToNormalized(_ ms: Double, max: Double) -> Double { cbrt(Swift.min(Swift.max(ms, 0), max) / max) }
    private static func normalizedToTime(_ value: Double, max: Double) -> Double { value * value * value * max }

    @MainActor
    public func normalized(in session: SamplerSession) -> Double {
        let pad = session.project.pads[session.selectedPad]
        let master = session.project.master
        switch self {
        case .start, .end:
            guard let asset = pad.assetID.flatMap(session.library.asset), asset.frameCount > 0 else { return defaultNormalized }
            return Double(self == .start ? pad.startFrame : pad.endFrame) / Double(asset.frameCount)
        case .tune: return (pad.semitones + 24) / 48
        case .fine: return (pad.cents + 100) / 200
        case .attack: return Self.timeToNormalized(pad.attackMs, max: 2000)
        case .release: return Self.timeToNormalized(pad.releaseMs, max: 4000)
        case .volume: return Self.dbToNormalized(pad.gainDb)
        case .pan: return (pad.pan + 1) / 2
        case .cutoff: return log(pad.cutoffHz / 20) / log(1000)
        case .resonance: return pad.resonance
        case .drive: return pad.drive
        case .crush: return pad.crush
        case .delaySend: return pad.delaySend
        case .reverbSend: return pad.reverbSend
        case .velocity: return pad.velocitySensitivity
        case .choke: return Double(pad.chokeGroup) / 8
        case .delayTime:
            let index = Self.delayTimes.indices.min { abs(Self.delayTimes[$0] - master.delayBeats) < abs(Self.delayTimes[$1] - master.delayBeats) } ?? 3
            return Double(index) / Double(Self.delayTimes.count - 1)
        case .delayFeedback: return master.delayFeedback / 0.95
        case .delayTone: return master.delayTone
        case .reverbSize: return master.reverbSize
        case .reverbDamping: return master.reverbDamping
        case .compressor: return master.compressor
        case .swing: return (session.project.swing - 0.5) / 0.25
        case .masterGain: return Self.dbToNormalized(master.gainDb)
        }
    }

    @MainActor
    public func setNormalized(_ raw: Double, in session: SamplerSession, syncGroup: Bool = true) {
        let value = min(max(raw, 0), 1)
        let padIndex = session.selectedPad
        func singlePad(_ change: (inout PadSettings) -> Void) {
            session.editPad(padIndex, coalesce: rawValue, syncGroup: false, change)
        }
        func pad(_ change: (inout PadSettings) -> Void) {
            session.editPad(padIndex, coalesce: rawValue, syncGroup: syncGroup, change)
        }
        func master(_ change: (inout MasterSettings) -> Void) { session.edit(coalesce: rawValue) { change(&$0.master) } }
        switch self {
        case .start, .end:
            guard let asset = session.project.pads[padIndex].assetID.flatMap(session.library.asset) else { return }
            let frame = Int((value * Double(asset.frameCount)).rounded())
            let gap = max(Int(asset.sampleRate * 0.005), 1)
            singlePad {
                if self == .start { $0.startFrame = min(frame, max($0.endFrame - gap, 0)) }
                else { $0.endFrame = min(max(frame, $0.startFrame + gap), asset.frameCount) }
            }
        case .tune: pad { $0.semitones = (value * 48 - 24).rounded() }
        case .fine: pad { $0.cents = (value * 200 - 100).rounded() }
        case .attack: pad { $0.attackMs = Self.normalizedToTime(value, max: 2000) }
        case .release: pad { $0.releaseMs = Self.normalizedToTime(value, max: 4000) }
        case .volume: pad { $0.gainDb = Self.normalizedToDb(value) }
        case .pan: pad { $0.pan = abs(value - 0.5) < 0.012 ? 0 : value * 2 - 1 }
        case .cutoff:
            pad {
                $0.cutoffHz = 20 * pow(1000, value)
                // Turning the knob is the obvious way to ask for a filter.
                if $0.filter == .off, value < 0.995 { $0.filter = .lowPass }
            }
        case .resonance: pad { $0.resonance = value }
        case .drive: pad { $0.drive = value }
        case .crush: pad { $0.crush = value }
        case .delaySend: pad { $0.delaySend = value }
        case .reverbSend: pad { $0.reverbSend = value }
        case .velocity: pad { $0.velocitySensitivity = value }
        case .choke: singlePad { $0.chokeGroup = Int((value * 8).rounded()) }
        case .delayTime: master { $0.delayBeats = Self.delayTimes[Int((value * Double(Self.delayTimes.count - 1)).rounded())] }
        case .delayFeedback: master { $0.delayFeedback = value * 0.95 }
        case .delayTone: master { $0.delayTone = value }
        case .reverbSize: master { $0.reverbSize = value }
        case .reverbDamping: master { $0.reverbDamping = value }
        case .compressor: master { $0.compressor = value }
        case .swing: session.setSwing(0.5 + value * 0.25)
        case .masterGain: master { $0.gainDb = Self.normalizedToDb(value) }
        }
    }

    @MainActor
    public func reset(in session: SamplerSession, syncGroup: Bool = true) {
        guard self == .start || self == .end else { return setNormalized(defaultNormalized, in: session, syncGroup: syncGroup) }
        guard let asset = session.project.pads[session.selectedPad].assetID.flatMap(session.library.asset) else { return }
        session.editPad(session.selectedPad, syncGroup: false) {
            if self == .start { $0.startFrame = min(asset.startFrame, $0.endFrame - 1) }
            else { $0.endFrame = max(asset.endFrame, $0.startFrame + 1) }
        }
    }

    @MainActor
    public func display(in session: SamplerSession) -> String {
        let pad = session.project.pads[session.selectedPad]
        let master = session.project.master
        func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
        func time(_ ms: Double) -> String { ms >= 1000 ? String(format: "%.2f s", ms / 1000) : "\(Int(ms.rounded())) ms" }
        func db(_ value: Double) -> String { value <= -60 ? "-∞ dB" : String(format: "%+.1f dB", value) }
        func signed(_ value: Double) -> String { value == 0 ? "0" : String(format: "%+d", Int(value)) }
        switch self {
        case .start, .end:
            guard let asset = pad.assetID.flatMap(session.library.asset) else { return "--" }
            return String(format: "%.3f s", Double(self == .start ? pad.startFrame : pad.endFrame) / asset.sampleRate)
        case .tune: return signed(pad.semitones) + " st"
        case .fine: return signed(pad.cents) + " ct"
        case .attack: return time(pad.attackMs)
        case .release: return time(pad.releaseMs)
        case .volume: return db(pad.gainDb)
        case .pan: return pad.pan == 0 ? "C" : "\(pad.pan < 0 ? "L" : "R")\(Int((abs(pad.pan) * 50).rounded()))"
        case .cutoff:
            if pad.filter == .off { return String(localized: "关") }
            return pad.cutoffHz >= 1000 ? String(format: "%.1f kHz", pad.cutoffHz / 1000) : "\(Int(pad.cutoffHz)) Hz"
        case .resonance: return percent(pad.resonance)
        case .drive: return percent(pad.drive)
        case .crush: return percent(pad.crush)
        case .delaySend: return percent(pad.delaySend)
        case .reverbSend: return percent(pad.reverbSend)
        case .velocity: return percent(pad.velocitySensitivity)
        case .choke: return pad.chokeGroup == 0 ? String(localized: "关") : "\(pad.chokeGroup)"
        case .delayTime:
            let index = Int((normalized(in: session) * Double(Self.delayTimes.count - 1)).rounded())
            return Self.delayNames[index]
        case .delayFeedback: return percent(master.delayFeedback)
        case .delayTone: return percent(master.delayTone)
        case .reverbSize: return percent(master.reverbSize)
        case .reverbDamping: return percent(master.reverbDamping)
        case .compressor: return percent(master.compressor)
        case .swing: return percent(session.project.swing)
        case .masterGain: return db(master.gainDb)
        }
    }
}
