import Foundation

struct MIDIBindingLayer: Equatable, Sendable {
    var custom: [MIDIAddress: MIDITarget] = [:]
    var removed: Set<MIDIAddress> = []

    var isEmpty: Bool { custom.isEmpty && removed.isEmpty }

    func applying(to base: MIDIMap) -> MIDIMap {
        var controls = base.controls
        for address in removed {
            controls.removeValue(forKey: address)
        }
        for (address, target) in custom {
            controls[address] = target
        }
        return MIDIMap(
            programName: base.programName,
            padChannel: base.padChannel,
            keyChannel: base.keyChannel,
            controls: controls
        )
    }

    mutating func bind(_ address: MIDIAddress, to target: MIDITarget, base: MIDIMap) {
        let effective = applying(to: base).controls
        for (existingAddress, existingTarget) in effective
        where existingAddress == address || existingTarget == target {
            if base.controls[existingAddress] != nil {
                removed.insert(existingAddress)
            }
        }
        custom = custom.filter { $0.key != address && $0.value != target }
        removed.remove(address)
        custom[address] = target
    }
}

struct MIDIBindingRecord: Codable, Equatable, Sendable {
    var address: MIDIAddress
    var target: MIDITarget
}

struct StoredMIDIBindings: Codable, Sendable {
    var custom: [MIDIBindingRecord] = []
    var removed: [MIDIAddress] = []

    init(layer: MIDIBindingLayer) {
        custom = layer.custom.map { MIDIBindingRecord(address: $0.key, target: $0.value) }
            .sorted { Self.sortKey($0.address, $0.target) < Self.sortKey($1.address, $1.target) }
        removed = layer.removed.sorted { Self.sortKey($0, nil) < Self.sortKey($1, nil) }
    }

    func layer() -> MIDIBindingLayer {
        var result = MIDIBindingLayer()
        for record in custom {
            result.custom[record.address] = record.target
        }
        result.removed = Set(removed)
        return result
    }

    private static func sortKey(_ address: MIDIAddress, _ target: MIDITarget?) -> String {
        let targetKey = target.map { String(describing: $0) } ?? ""
        return "\(address.kind.rawValue):\(address.channel):\(address.number):\(targetKey)"
    }
}

enum MIDIGenericMap {
    static func make() -> MIDIMap {
        var controls: [MIDIAddress: MIDITarget] = [:]
        for note in 36...51 {
            controls[MIDIAddress(kind: .note, channel: 9, number: note)] = .pad(note - 36)
        }
        for controller in 70...77 {
            controls[MIDIAddress(kind: .controlChange, channel: 0, number: controller)] = .knob(controller - 70)
        }
        return MIDIMap(
            programName: String(localized: "通用 MIDI"),
            padChannel: 9,
            keyChannel: 0,
            controls: controls
        )
    }

    static func knobDefinitions() -> [Int: MPKKnobDefinition] {
        Dictionary(uniqueKeysWithValues: (0..<8).map { index in
            (index, MPKKnobDefinition(
                mode: .absolute,
                controlChange: 70 + index,
                minimum: 0,
                maximum: 127,
                name: "Knob \(index + 1)"
            ))
        })
    }
}

struct MIDIProcessResult: Sendable {
    var events: [MIDIControlEvent] = []
    var learned: (address: MIDIAddress, target: MIDITarget)?
    var program: MPKProgram?
    var needsProgramQuery = false

    mutating func merge(_ other: MIDIProcessResult) {
        events.append(contentsOf: other.events)
        if let learned = other.learned { self.learned = learned }
        if let program = other.program { self.program = program }
        needsProgramQuery = needsProgramQuery || other.needsProgramQuery
    }
}

struct MIDIInputProcessor: Sendable {
    private struct KnobState: Sendable {
        var lastValue: Double?
    }

    private(set) var baseMap: MIDIMap
    private(set) var layer: MIDIBindingLayer
    private var knobDefinitions: [Int: MPKKnobDefinition]
    private(set) var isMPK: Bool
    private(set) var learnTarget: MIDITarget?
    private var heldPads: Set<Int> = []
    private var heldKeys: Set<Int> = []
    private var knobStates: [Int: KnobState] = [:]
    private var effectiveControls: [MIDIAddress: MIDITarget] = [:]
    private var parser = MIDIStreamParser()

    var effectiveMap: MIDIMap {
        MIDIMap(
            programName: baseMap.programName,
            padChannel: baseMap.padChannel,
            keyChannel: baseMap.keyChannel,
            controls: effectiveControls
        )
    }

    init(baseMap: MIDIMap, layer: MIDIBindingLayer = MIDIBindingLayer(),
         knobDefinitions: [Int: MPKKnobDefinition] = [:], isMPK: Bool = false,
         learnTarget: MIDITarget? = nil) {
        self.baseMap = baseMap
        self.layer = layer
        self.knobDefinitions = knobDefinitions
        self.isMPK = isMPK
        self.learnTarget = learnTarget
        self.effectiveControls = layer.applying(to: baseMap).controls
    }

    static func generic(layer: MIDIBindingLayer = MIDIBindingLayer(),
                        learnTarget: MIDITarget? = nil) -> MIDIInputProcessor {
        MIDIInputProcessor(
            baseMap: MIDIGenericMap.make(),
            layer: layer,
            knobDefinitions: MIDIGenericMap.knobDefinitions(),
            isMPK: false,
            learnTarget: learnTarget
        )
    }

    static func provisionalMPK(layer: MIDIBindingLayer = MIDIBindingLayer(),
                               learnTarget: MIDITarget? = nil) -> MIDIInputProcessor {
        MIDIInputProcessor(
            baseMap: MIDIGenericMap.make(),
            layer: layer,
            knobDefinitions: MIDIGenericMap.knobDefinitions(),
            isMPK: true,
            learnTarget: learnTarget
        )
    }

    mutating func install(program: MPKProgram) {
        baseMap = program.midiMap
        knobDefinitions = Dictionary(uniqueKeysWithValues: program.knobs.enumerated().map {
            ($0.offset, $0.element)
        })
        isMPK = true
        knobStates.removeAll()
        effectiveControls = layer.applying(to: baseMap).controls
    }

    mutating func setLayer(_ newLayer: MIDIBindingLayer) {
        layer = newLayer
        effectiveControls = layer.applying(to: baseMap).controls
    }

    mutating func setLearnTarget(_ target: MIDITarget?) {
        learnTarget = target
    }

    mutating func releaseHeldEvents() -> [MIDIControlEvent] {
        var events: [MIDIControlEvent] = []
        for pad in heldPads.sorted() {
            events.append(.padUp(index: pad))
        }
        for note in heldKeys.sorted() {
            events.append(.keyUp(note: note))
        }
        heldPads.removeAll()
        heldKeys.removeAll()
        knobStates.removeAll()
        return events
    }

    mutating func ingest(_ bytes: [UInt8]) -> MIDIProcessResult {
        ingest(messages: parser.consume(bytes))
    }

    mutating func ingest(_ bytes: UnsafeRawBufferPointer) -> MIDIProcessResult {
        ingest(messages: parser.consume(bytes))
    }

    private mutating func ingest(messages: [ParsedMIDIMessage]) -> MIDIProcessResult {
        var combined = MIDIProcessResult()
        for message in messages {
            combined.merge(handle(message))
        }
        return combined
    }

    mutating func handle(_ message: ParsedMIDIMessage) -> MIDIProcessResult {
        var result = MIDIProcessResult()

        if case .noteOn(let channel, let note, 0) = message {
            return handle(.noteOff(channel: channel, note: note))
        }

        if case .sysEx(let bytes) = message {
            if let program = MPKProgram.parse(bytes) {
                result.events.append(contentsOf: releaseHeldEvents())
                install(program: program)
                result.program = program
            }
            return result
        }

        if let target = learnTarget {
            switch message {
            case .noteOn(let channel, let note, _):
                let address = MIDIAddress(kind: .note, channel: channel, number: note)
                bind(address, to: target)
                result.learned = (address, target)
                return result
            case .controlChange(let channel, let controller, _):
                let address = MIDIAddress(kind: .controlChange, channel: channel, number: controller)
                bind(address, to: target)
                result.learned = (address, target)
                return result
            case .pitchBend(let channel, _):
                let address = MIDIAddress(kind: .pitchBend, channel: channel, number: 0)
                bind(address, to: target)
                result.learned = (address, target)
                return result
            case .noteOff:
                return result
            default:
                break
            }
        }

        let address: MIDIAddress?
        switch message {
        case .noteOn(let channel, let note, _), .noteOff(let channel, let note):
            address = MIDIAddress(kind: .note, channel: channel, number: note)
        case .controlChange(let channel, let controller, _):
            address = MIDIAddress(kind: .controlChange, channel: channel, number: controller)
        case .pitchBend(let channel, _):
            address = MIDIAddress(kind: .pitchBend, channel: channel, number: 0)
        default:
            address = nil
        }

        if let address, let target = effectiveControls[address] {
            map(message, to: target, into: &result)
            return result
        }

        if isMPK {
            routeUnknownOnProgrammableDevice(message, into: &result)
        } else {
            routeGeneric(message, into: &result)
        }
        return result
    }

    private mutating func bind(_ address: MIDIAddress, to target: MIDITarget) {
        layer.bind(address, to: target, base: baseMap)
        effectiveControls = layer.applying(to: baseMap).controls
        knobStates.removeAll()
        learnTarget = nil
    }

    private mutating func routeUnknownOnProgrammableDevice(_ message: ParsedMIDIMessage,
                                                           into result: inout MIDIProcessResult) {
        switch message {
        case .noteOn(let channel, let note, let velocity):
            if channel == baseMap.keyChannel {
                heldKeys.insert(note)
                result.events.append(.keyDown(note: note, velocity: normalizedVelocity(velocity)))
            } else {
                result.needsProgramQuery = true
            }
        case .noteOff(let channel, let note):
            if channel == baseMap.keyChannel {
                heldKeys.remove(note)
                result.events.append(.keyUp(note: note))
            } else {
                result.needsProgramQuery = true
            }
        case .controlChange(_, let controller, let value):
            switch controller {
            case 1:
                result.events.append(.joystickY(bipolarCC(value)))
            case 64:
                result.events.append(.sustain(value >= 64))
            default:
                result.needsProgramQuery = true
            }
        case .pitchBend(_, let value):
            result.events.append(.joystickX(pitchNormalized(value)))
        case .channelPressure(_, let value):
            result.events.append(.padPressure(normalizedVelocity(value)))
        case .polyPressure(_, _, let value):
            result.events.append(.padPressure(normalizedVelocity(value)))
        case .programChange, .sysEx:
            break
        }
    }

    private mutating func routeGeneric(_ message: ParsedMIDIMessage, into result: inout MIDIProcessResult) {
        switch message {
        case .noteOn(let channel, let note, let velocity):
            if channel == 9, (36...51).contains(note) {
                let index = note - 36
                heldPads.insert(index)
                result.events.append(.padDown(index: index, velocity: normalizedVelocity(velocity)))
            } else {
                heldKeys.insert(note)
                result.events.append(.keyDown(note: note, velocity: normalizedVelocity(velocity)))
            }
        case .noteOff(let channel, let note):
            if channel == 9, (36...51).contains(note) {
                let index = note - 36
                heldPads.remove(index)
                result.events.append(.padUp(index: index))
            } else {
                heldKeys.remove(note)
                result.events.append(.keyUp(note: note))
            }
        case .controlChange(_, let controller, let value):
            if (70...77).contains(controller) {
                if let event = knobEvent(index: controller - 70, raw: value) {
                    result.events.append(event)
                }
            } else if controller == 1 {
                result.events.append(.joystickY(bipolarCC(value)))
            } else if controller == 64 {
                result.events.append(.sustain(value >= 64))
            }
        case .pitchBend(_, let value):
            result.events.append(.joystickX(pitchNormalized(value)))
        case .channelPressure(_, let value):
            result.events.append(.padPressure(normalizedVelocity(value)))
        case .polyPressure(_, _, let value):
            result.events.append(.padPressure(normalizedVelocity(value)))
        case .programChange, .sysEx:
            break
        }
    }

    private mutating func map(_ message: ParsedMIDIMessage, to target: MIDITarget,
                              into result: inout MIDIProcessResult) {
        switch target {
        case .pad(let index):
            guard (0..<16).contains(index) else { return }
            switch message {
            case .noteOn(_, _, let velocity):
                heldPads.insert(index)
                result.events.append(.padDown(index: index, velocity: normalizedVelocity(velocity)))
            case .noteOff:
                heldPads.remove(index)
                result.events.append(.padUp(index: index))
            case .controlChange(_, _, let value):
                if value > 0 {
                    heldPads.insert(index)
                    result.events.append(.padDown(index: index, velocity: normalizedVelocity(value)))
                } else {
                    heldPads.remove(index)
                    result.events.append(.padUp(index: index))
                }
            default:
                break
            }
        case .knob(let index):
            guard (0..<8).contains(index) else { return }
            let raw: Int
            switch message {
            case .controlChange(_, _, let value):
                raw = value
            case .noteOn(_, _, let velocity):
                raw = velocity
            default:
                return
            }
            if let event = knobEvent(index: index, raw: raw) {
                result.events.append(event)
            }
        case .joystickX:
            switch message {
            case .pitchBend(_, let value):
                result.events.append(.joystickX(pitchNormalized(value)))
            case .controlChange(_, _, let value):
                result.events.append(.joystickX(bipolarCC(value)))
            default:
                break
            }
        case .joystickY:
            switch message {
            case .pitchBend(_, let value):
                result.events.append(.joystickY(pitchNormalized(value)))
            case .controlChange(_, _, let value):
                result.events.append(.joystickY(bipolarCC(value)))
            default:
                break
            }
        }
    }

    private mutating func knobEvent(index: Int, raw: Int) -> MIDIControlEvent? {
        let definition = knobDefinitions[index] ?? MPKKnobDefinition(
            mode: .absolute, controlChange: 70 + index, minimum: 0, maximum: 127, name: ""
        )
        let previous = knobStates[index]?.lastValue
        let value: Double
        switch definition.mode {
        case .absolute:
            let low = Double(min(definition.minimum, definition.maximum))
            let high = Double(max(definition.minimum, definition.maximum))
            let clamped = clamp(Double(raw), 0, 127)
            value = high > low ? clamp((clamped - low) / (high - low), 0, 1) : 0
        case .relative:
            let signed = raw >= 64 ? raw - 128 : raw
            let span = Double(max(definition.maximum - definition.minimum, 1))
            let base = previous ?? 0.5
            value = clamp(base + Double(signed) / span, 0, 1)
        }
        let delta = previous.map { value - $0 } ?? 0
        knobStates[index] = KnobState(lastValue: value)
        return .knob(index: index, value: value, delta: delta)
    }

    private func normalizedVelocity(_ value: Int) -> Double {
        clamp(Double(value) / 127.0, 0, 1)
    }

    private func pitchNormalized(_ raw: Int) -> Double {
        let value = clamp(raw, 0, 16_383)
        if value == 8192 { return 0 }
        return value < 8192
            ? Double(value - 8192) / 8192.0
            : Double(value - 8192) / 8191.0
    }

    private func bipolarCC(_ raw: Int) -> Double {
        let value = clamp(raw, 0, 127)
        if value == 64 { return 0 }
        return value < 64
            ? Double(value - 64) / 64.0
            : Double(value - 64) / 63.0
    }
}

struct MIDIProgramQueryGate: Sendable {
    var minimumInterval: TimeInterval = 1.0
    private(set) var lastSent: TimeInterval?

    mutating func allow(at now: TimeInterval) -> Bool {
        if let lastSent, now - lastSent < minimumInterval { return false }
        lastSent = now
        return true
    }

    mutating func record(at now: TimeInterval) {
        lastSent = now
    }

    mutating func reset() {
        lastSent = nil
    }
}
