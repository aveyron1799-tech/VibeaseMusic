import Foundation

public enum SamplerConstants {
    public static let padCount = 64
    public static let padsPerBank = 16
    public static let bankCount = 4
    public static let bankNames = ["A", "B", "C", "D"]
    public static let chokeGroupCount = 8
    public static let ppq = 960
    public static let ticksPerBar = ppq * 4
    public static let maxPatterns = 32
    public static let bpmRange: ClosedRange<Double> = 40...240
    public static let swingRange: ClosedRange<Double> = 0.5...0.75
}

public enum PlayMode: Int, Codable, Sendable, CaseIterable { case oneShot, gate, loop }
public enum FilterType: Int, Codable, Sendable, CaseIterable { case off, lowPass, highPass, bandPass }

public enum StretchMode: Int, Codable, Sendable, CaseIterable {
    /// Pitch and length move together, like changing a turntable's speed.
    case varispeed
    /// Follows the project tempo and keeps pitch independent.
    case tempoSync
}

public struct PadSettings: Codable, Hashable, Sendable {
    public var assetID: UUID?
    /// Overrides the asset name on the pad.
    public var label: String?
    public var colorIndex: Int
    /// Region in frames of the asset's stored file.
    public var startFrame: Int
    public var endFrame: Int
    public var gainDb: Double
    public var pan: Double
    public var semitones: Double
    public var cents: Double
    public var attackMs: Double
    public var releaseMs: Double
    public var filter: FilterType
    public var cutoffHz: Double
    public var resonance: Double
    public var drive: Double
    public var crush: Double
    public var delaySend: Double
    public var reverbSend: Double
    public var velocitySensitivity: Double
    public var playMode: PlayMode
    public var stretch: StretchMode
    public var reverse: Bool
    public var mono: Bool
    public var chokeGroup: Int
    public var mute: Bool
    public var solo: Bool

    public init(colorIndex: Int = 0) {
        assetID = nil
        label = nil
        self.colorIndex = colorIndex
        startFrame = 0
        endFrame = 0
        gainDb = 0
        pan = 0
        semitones = 0
        cents = 0
        attackMs = 0
        releaseMs = 12
        filter = .off
        cutoffHz = 20_000
        resonance = 0
        drive = 0
        crush = 0
        delaySend = 0
        reverbSend = 0
        velocitySensitivity = 0.8
        playMode = .oneShot
        stretch = .varispeed
        reverse = false
        mono = true
        chokeGroup = 0
        mute = false
        solo = false
    }

    public var isEmpty: Bool { assetID == nil }
}

public struct NoteEvent: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var pad: Int
    /// From the start of the pattern, before swing.
    public var tick: Int
    public var duration: Int
    public var velocity: Double
    public var semitones: Double
    public var probability: Double
    public var ratchet: Int

    public init(id: UUID = UUID(), pad: Int, tick: Int, duration: Int = 240, velocity: Double = 0.8,
                semitones: Double = 0, probability: Double = 1, ratchet: Int = 1) {
        self.id = id
        self.pad = pad
        self.tick = tick
        self.duration = duration
        self.velocity = velocity
        self.semitones = semitones
        self.probability = probability
        self.ratchet = ratchet
    }
}

public enum StepGrid: Int, Codable, Sendable, CaseIterable, Identifiable {
    case eighth = 480
    case sixteenth = 240
    case sixteenthTriplet = 160
    case thirtySecond = 120

    public var id: Int { rawValue }
    public var ticks: Int { rawValue }
    public var stepsPerBar: Int { SamplerConstants.ticksPerBar / rawValue }
    public var label: String {
        switch self {
        case .eighth: return "1/8"
        case .sixteenth: return "1/16"
        case .sixteenthTriplet: return "1/16T"
        case .thirtySecond: return "1/32"
        }
    }
}

public struct Pattern: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var colorIndex: Int
    /// 1, 2, 4 or 8.
    public var bars: Int
    public var events: [NoteEvent]

    public init(id: UUID = UUID(), name: String, colorIndex: Int = 0, bars: Int = 1,
                events: [NoteEvent] = []) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.bars = bars
        self.events = events
    }

    public var lengthTicks: Int { bars * SamplerConstants.ticksPerBar }

    /// The event a grid cell shows: the first one inside the half-open window centred on
    /// the step, so slightly early or late recorded hits land on the nearest cell.
    public func event(pad: Int, step: Int, grid: StepGrid) -> NoteEvent? {
        events.filter { $0.pad == pad && self.step(of: $0, grid: grid) == step }
            .min { $0.tick < $1.tick }
    }

    public func step(of event: NoteEvent, grid: StepGrid) -> Int {
        let total = lengthTicks / grid.ticks
        return ((event.tick + grid.ticks / 2) / grid.ticks) % max(total, 1)
    }
}

public struct SongSection: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var patternID: UUID
    public var repeats: Int
    public var mutedPads: Set<Int>

    public init(id: UUID = UUID(), patternID: UUID, repeats: Int = 1, mutedPads: Set<Int> = []) {
        self.id = id
        self.patternID = patternID
        self.repeats = repeats
        self.mutedPads = mutedPads
    }
}

public struct MasterSettings: Codable, Hashable, Sendable {
    public var gainDb: Double = 0
    public var delayBeats: Double = 0.75
    public var delayFeedback: Double = 0.35
    public var delayTone: Double = 0.5
    public var reverbSize: Double = 0.45
    public var reverbDamping: Double = 0.5
    public var compressor: Double = 0.2
    public var djFilter: Double = 0
    public var limiter: Bool = true

    public init() {}
}

public struct DeckBookmark: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var assetID: UUID?
    public var title: String
    public var subtitle: String
    public var selectionLower: Int?
    public var selectionUpper: Int?
    public var markers: [SliceMarker]
    public var cursor: Int
    public var visibleLower: Double?
    public var visibleUpper: Double?
    public var pitchSemitones: Double
    public var lastUsedAt: Date

    public init(id: String, assetID: UUID? = nil, title: String, subtitle: String = "",
                selectionLower: Int? = nil, selectionUpper: Int? = nil,
                markers: [SliceMarker] = [], cursor: Int = 0,
                visibleLower: Double? = nil, visibleUpper: Double? = nil,
                pitchSemitones: Double = 0,
                lastUsedAt: Date = Date()) {
        self.id = id
        self.assetID = assetID
        self.title = title
        self.subtitle = subtitle
        self.selectionLower = selectionLower
        self.selectionUpper = selectionUpper
        self.markers = markers
        self.cursor = cursor
        self.visibleLower = visibleLower
        self.visibleUpper = visibleUpper
        self.pitchSemitones = pitchSemitones
        self.lastUsedAt = lastUsedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, assetID, title, subtitle, selectionLower, selectionUpper, markers, cursor,
             visibleLower, visibleUpper, pitchSemitones, lastUsedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        assetID = try c.decodeIfPresent(UUID.self, forKey: .assetID)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        selectionLower = try c.decodeIfPresent(Int.self, forKey: .selectionLower)
        selectionUpper = try c.decodeIfPresent(Int.self, forKey: .selectionUpper)
        markers = try c.decodeIfPresent([SliceMarker].self, forKey: .markers) ?? []
        cursor = try c.decodeIfPresent(Int.self, forKey: .cursor) ?? 0
        visibleLower = try c.decodeIfPresent(Double.self, forKey: .visibleLower)
        visibleUpper = try c.decodeIfPresent(Double.self, forKey: .visibleUpper)
        pitchSemitones = try c.decodeIfPresent(Double.self, forKey: .pitchSemitones) ?? 0
        lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt) ?? Date()
    }

    public var selection: Range<Int>? {
        guard let lo = selectionLower, let hi = selectionUpper, hi > lo else { return nil }
        return lo..<hi
    }

    public var visible: Range<Double>? {
        guard let lo = visibleLower, let hi = visibleUpper, hi > lo else { return nil }
        return lo..<hi
    }
}

public struct SamplerProject: Codable, Hashable, Identifiable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var bpm: Double
    public var swing: Double
    /// Always `SamplerConstants.padCount` entries.
    public var pads: [PadSettings]
    /// 1...`SamplerConstants.maxPatterns` entries. The index is the engine's pattern slot.
    public var patterns: [Pattern]
    public var arrangement: [SongSection]
    public var master: MasterSettings
    /// Saved deck editing states (slices, selection, viewport) for sources used in this project.
    public var deckBookmarks: [DeckBookmark]

    public init(id: UUID = UUID(), name: String, bpm: Double = 90) {
        version = Self.currentVersion
        self.id = id
        self.name = name
        createdAt = Date()
        updatedAt = createdAt
        self.bpm = bpm
        swing = 0.5
        pads = (0..<SamplerConstants.padCount).map { PadSettings(colorIndex: ($0 % 16) / 2) }
        patterns = [Pattern(name: "A1")]
        arrangement = []
        master = MasterSettings()
        deckBookmarks = []
    }

    private enum CodingKeys: String, CodingKey {
        case version, id, name, createdAt, updatedAt, bpm, swing, pads, patterns, arrangement, master, deckBookmarks
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        bpm = try c.decode(Double.self, forKey: .bpm)
        swing = try c.decode(Double.self, forKey: .swing)
        pads = try c.decode([PadSettings].self, forKey: .pads)
        patterns = try c.decode([Pattern].self, forKey: .patterns)
        arrangement = try c.decode([SongSection].self, forKey: .arrangement)
        master = try c.decode(MasterSettings.self, forKey: .master)
        deckBookmarks = try c.decodeIfPresent([DeckBookmark].self, forKey: .deckBookmarks) ?? []
    }

    public func patternIndex(_ id: UUID) -> Int? { patterns.firstIndex { $0.id == id } }

    public var arrangementBars: Int {
        arrangement.reduce(0) { total, section in
            total + (patterns.first { $0.id == section.patternID }?.bars ?? 0) * section.repeats
        }
    }
}
