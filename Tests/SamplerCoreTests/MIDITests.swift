import CoreMIDI
import Foundation
import Testing
@testable import SamplerCore

private func fixtureBytes(_ program: Int) throws -> [UInt8] {
    let name = "mpk-program-\(program)"
    let url = Bundle.module.url(forResource: name, withExtension: "hex", subdirectory: "Fixtures")
        ?? Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: "hex")
    let fixture = try #require(url)
    let text = try String(contentsOf: fixture, encoding: .utf8)
    return text.split(whereSeparator: \.isWhitespace).compactMap { UInt8($0, radix: 16) }
}

private func relativeKnobProgram() -> MPKProgram {
    MPKProgram(
        programNumber: 3,
        name: "TEST",
        padChannel: 9,
        keyChannel: 0,
        pads: (0..<16).map {
            MPKPadDefinition(note: 36 + $0, programChange: $0, controlChange: 16 + $0)
        },
        knobs: [
            MPKKnobDefinition(mode: .absolute, controlChange: 70, minimum: 10, maximum: 110, name: "Abs"),
            MPKKnobDefinition(mode: .relative, controlChange: 71, minimum: 0, maximum: 127, name: "Rel"),
        ]
    )
}

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var realtime: [MIDIControlEvent] = []
    private var main: [MIDIControlEvent] = []

    func appendRealtime(_ event: MIDIControlEvent) {
        lock.lock()
        realtime.append(event)
        lock.unlock()
    }

    func appendMain(_ event: MIDIControlEvent) {
        lock.lock()
        main.append(event)
        lock.unlock()
    }

    func snapshot() -> (realtime: [MIDIControlEvent], main: [MIDIControlEvent]) {
        lock.lock()
        defer { lock.unlock() }
        return (realtime, main)
    }
}

private func sendPackets(_ chunks: [[UInt8]], from source: MIDIEndpointRef) -> OSStatus {
    let capacity = 8192
    let raw = UnsafeMutableRawPointer.allocate(
        byteCount: capacity,
        alignment: MemoryLayout<MIDIPacketList>.alignment
    )
    defer { raw.deallocate() }
    let list = raw.bindMemory(to: MIDIPacketList.self, capacity: 1)
    var packet = MIDIPacketListInit(list)
    for chunk in chunks {
        packet = chunk.withUnsafeBufferPointer { buffer in
            MIDIPacketListAdd(list, capacity, packet, 0, buffer.count, buffer.baseAddress!)
        }
    }
    return MIDIReceived(source, list)
}

@Suite(.serialized)
struct MIDITests {
    @Test
    func parserHandlesRunningStatusMultipleMessagesAndZeroVelocity() {
        var parser = MIDIStreamParser()
        #expect(parser.consume([0x90, 60]).isEmpty)
        let messages = parser.consume([100, 64, 0, 0xB0, 7, 127, 0xC0, 5, 6, 0xD0, 80, 0xE0, 0, 64,
                                       0xA0, 60, 50, 0x90, 0xF8, 62, 90])
        #expect(messages == [
            .noteOn(channel: 0, note: 60, velocity: 100),
            .noteOff(channel: 0, note: 64),
            .controlChange(channel: 0, controller: 7, value: 127),
            .programChange(channel: 0, program: 5),
            .programChange(channel: 0, program: 6),
            .channelPressure(channel: 0, value: 80),
            .pitchBend(channel: 0, value: 8192),
            .polyPressure(channel: 0, note: 60, value: 50),
            .noteOn(channel: 0, note: 62, velocity: 90),
        ])
        #expect(MIDIStreamParser.parse([0x90, 36, 100, 36, 0, 0xB0, 1, 64]) == [
            .noteOn(channel: 0, note: 36, velocity: 100),
            .noteOff(channel: 0, note: 36),
            .controlChange(channel: 0, controller: 1, value: 64),
        ])
    }

    @Test
    func parserAccumulatesSysExAcrossPacketsAndIgnoresRealtime() {
        var parser = MIDIStreamParser()
        #expect(parser.consume([0xF0, 0x47, 0x00, 0xF8, 0x49, 0x67]).isEmpty)
        let messages = parser.consume([0x01, 0xFF, 0x76, 0x00, 0xF7])
        #expect(messages == [
            .sysEx([0xF0, 0x47, 0x00, 0x49, 0x67, 0x01, 0x76, 0x00, 0xF7]),
        ])
        #expect(parser.consume([0x90, 36, 100]) == [
            .noteOn(channel: 0, note: 36, velocity: 100),
        ])
    }

    @Test
    func mpkProgramsParseAllFourFixtures() throws {
        struct Expected {
            var number: Int
            var name: String
            var padNotes: [Int]
            var padCCs: [Int]
            var knobCCs: [Int]
            var knobNames: [String]
        }

        let expected: [Expected] = [
            Expected(
                number: 0,
                name: "PGM:MPC",
                padNotes: Array(36...51),
                padCCs: Array(16...31),
                knobCCs: Array(70...77),
                knobNames: ["QLINK5", "QLINK6", "QLINK7", "QLINK8",
                            "QLINK1", "QLINK2", "QLINK3", "QLINK4"]
            ),
            Expected(
                number: 2,
                name: "PGM:AbletonLive",
                padNotes: Array(36...51),
                padCCs: Array(16...31),
                knobCCs: Array(1...8),
                knobNames: ["Knob1", "Knob2", "Knob3", "Knob4",
                            "Knob5", "Knob6", "Knob7", "Knob8"]
            ),
            Expected(
                number: 4,
                name: "FL20_Oxygen61",
                padNotes: [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71, 72, 74],
                padCCs: [117, 116, 118, 111, 114, 115, 113, 110,
                         120, 121, 122, 123, 124, 125, 126, 127],
                knobCCs: Array(70...77),
                knobNames: ["KNOB 1", "KNOB 2", "KNOB 3", "KNOB 4",
                            "KNOB 5", "KNOB 6", "KNOB 7", "KNOB 8"]
            ),
            Expected(
                number: 7,
                name: "PGM:MajorPads",
                padNotes: [48, 50, 52, 53, 55, 57, 59, 60, 62, 64, 65, 67, 69, 71, 72, 74],
                padCCs: Array(16...31),
                knobCCs: Array(70...77),
                knobNames: ["Knob1", "Knob2", "Knob3", "Knob4",
                            "Knob5", "Knob6", "Knob7", "Knob8"]
            ),
        ]

        for item in expected {
            let bytes = try fixtureBytes(item.number)
            #expect(bytes.count == 254)
            let program = try #require(MPKProgram.parse(bytes))
            #expect(program.programNumber == item.number)
            #expect(program.name == item.name)
            #expect(program.padChannel == 9)
            #expect(program.aftertouchMode == 1)
            #expect(program.keyChannel == 0)
            #expect(program.octave == 4)
            #expect(program.transpose == 12)
            #expect(program.pads.map(\.note) == item.padNotes)
            #expect(program.pads.map(\.controlChange) == item.padCCs)
            #expect(program.pads.map(\.programChange) == Array(0..<16))
            #expect(program.knobs.map(\.controlChange) == item.knobCCs)
            #expect(program.knobs.map(\.name) == item.knobNames)
            #expect(program.knobs.allSatisfy { $0.mode == .absolute })
            #expect(program.knobs.allSatisfy { $0.minimum == 0 && $0.maximum == 127 })
        }

        #expect(MPKProgram.query(program: 0) == [0xF0, 0x47, 0x7F, 0x49, 0x66, 0x00, 0x01, 0x00, 0xF7])
        #expect(MPKProgram.parse(Array(try fixtureBytes(0).dropLast())) == nil)
    }

    @Test
    func streamParserAssemblesAllFourFixtureReplies() throws {
        for program in [0, 2, 4, 7] {
            let bytes = try fixtureBytes(program)
            var parser = MIDIStreamParser()
            var messages: [ParsedMIDIMessage] = []
            var chunk: [UInt8] = []
            for (index, byte) in bytes.enumerated() {
                chunk.append(byte)
                if index % 63 == 62 {
                    chunk.append(0xF8)
                    messages.append(contentsOf: parser.consume(chunk))
                    chunk.removeAll(keepingCapacity: true)
                }
            }
            if !chunk.isEmpty {
                messages.append(contentsOf: parser.consume(chunk))
            }
            #expect(messages.count == 1)
            guard case .sysEx(let sysEx) = messages.first else {
                Issue.record("fixture \(program) did not produce SysEx")
                continue
            }
            #expect(sysEx == bytes)
            let parsed = try #require(MPKProgram.parse(sysEx))
            #expect(parsed.programNumber == program)
        }
    }

    @Test
    func mpkProgramBuildsMapFromReply() throws {
        let program0 = try #require(MPKProgram.parse(try fixtureBytes(0)))
        let map0 = program0.midiMap
        #expect(map0.programName == "PGM:MPC")
        #expect(map0.padChannel == 9)
        #expect(map0.keyChannel == 0)
        #expect(map0.controls[MIDIAddress(kind: .note, channel: 9, number: 36)] == .pad(0))
        #expect(map0.controls[MIDIAddress(kind: .note, channel: 9, number: 51)] == .pad(15))
        #expect(map0.controls[MIDIAddress(kind: .controlChange, channel: 9, number: 16)] == .pad(0))
        #expect(map0.controls[MIDIAddress(kind: .controlChange, channel: 9, number: 31)] == .pad(15))
        #expect(map0.controls[MIDIAddress(kind: .controlChange, channel: 0, number: 70)] == .knob(0))
        #expect(map0.controls[MIDIAddress(kind: .controlChange, channel: 0, number: 77)] == .knob(7))

        let program4 = try #require(MPKProgram.parse(try fixtureBytes(4)))
        let map4 = program4.midiMap
        #expect(map4.controls[MIDIAddress(kind: .note, channel: 9, number: 48)] == .pad(0))
        #expect(map4.controls[MIDIAddress(kind: .note, channel: 9, number: 74)] == .pad(15))
        #expect(map4.controls[MIDIAddress(kind: .controlChange, channel: 9, number: 117)] == .pad(0))
        #expect(map4.controls[MIDIAddress(kind: .controlChange, channel: 9, number: 127)] == .pad(15))
    }

    @Test
    func inputProcessorMapsMPKControlsAndDetectsUnknownMessages() throws {
        var processor = MIDIInputProcessor.generic()
        processor.install(program: try #require(MPKProgram.parse(try fixtureBytes(0))))

        let pad = processor.ingest([0x99, 36, 127])
        #expect(pad.events == [.padDown(index: 0, velocity: 1)])
        #expect(pad.needsProgramQuery == false)
        #expect(processor.ingest([0x99, 36, 0]).events == [.padUp(index: 0)])

        let padCC = processor.ingest([0xB9, 16, 100])
        #expect(padCC.events.count == 1)
        if case .padDown(let index, let velocity) = padCC.events.first {
            #expect(index == 0)
            #expect(abs(velocity - 100.0 / 127.0) < 1e-9)
        } else {
            Issue.record("expected padDown from pad CC")
        }
        #expect(processor.ingest([0xB9, 16, 0]).events == [.padUp(index: 0)])

        let key = processor.ingest([0x90, 60, 80])
        if case .keyDown(let note, let velocity) = key.events.first {
            #expect(note == 60)
            #expect(abs(velocity - 80.0 / 127.0) < 1e-9)
        } else {
            Issue.record("expected keyDown")
        }
        #expect(key.needsProgramQuery == false)
        #expect(processor.ingest([0x90, 60, 0]).events == [.keyUp(note: 60)])

        let bendDown = processor.ingest([0xE0, 0, 0])
        #expect(bendDown.events == [.joystickX(-1)])
        #expect(processor.ingest([0xE0, 0, 64]).events == [.joystickX(0)])
        #expect(processor.ingest([0xE0, 127, 127]).events == [.joystickX(1)])

        let ccDown = processor.ingest([0xB0, 1, 0])
        #expect(ccDown.events == [.joystickY(-1)])
        #expect(!ccDown.needsProgramQuery)
        #expect(processor.ingest([0xB0, 1, 64]).events == [.joystickY(0)])
        #expect(processor.ingest([0xB0, 1, 127]).events == [.joystickY(1)])

        let unknownNote = processor.ingest([0x99, 80, 100])
        #expect(unknownNote.events.isEmpty)
        #expect(unknownNote.needsProgramQuery)
        let unknownCC = processor.ingest([0xB0, 50, 100])
        #expect(unknownCC.events.isEmpty)
        #expect(unknownCC.needsProgramQuery)

        let reply = processor.ingest(try fixtureBytes(4))
        #expect(reply.program?.name == "FL20_Oxygen61")
        #expect(processor.ingest([0x99, 48, 100]).events == [.padDown(index: 0, velocity: 100.0 / 127.0)])
        #expect(processor.ingest([0x99, 49, 100]).needsProgramQuery)
    }

    @Test
    func inputProcessorMapsGenericDevice() {
        var processor = MIDIInputProcessor.generic()
        #expect(processor.ingest([0x99, 36, 100]).events == [.padDown(index: 0, velocity: 100.0 / 127.0)])
        #expect(processor.ingest([0x99, 51, 0]).events == [.padUp(index: 15)])
        #expect(processor.ingest([0x90, 60, 64]).events == [.keyDown(note: 60, velocity: 64.0 / 127.0)])
        #expect(processor.ingest([0x90, 60, 0]).events == [.keyUp(note: 60)])
        #expect(processor.ingest([0xB0, 70, 127]).events == [.knob(index: 0, value: 1, delta: 0)])
        #expect(processor.ingest([0xB0, 70, 0]).events == [.knob(index: 0, value: 0, delta: -1)])
        #expect(processor.ingest([0xE0, 0, 64]).events == [.joystickX(0)])
        #expect(processor.ingest([0xB0, 1, 127]).events == [.joystickY(1)])
        #expect(processor.ingest([0x99, 80, 100]).needsProgramQuery == false)
    }

    @Test
    func knobsSupportAbsoluteAndRelativeModes() {
        var processor = MIDIInputProcessor.generic()
        processor.install(program: relativeKnobProgram())

        let absoluteFirst = processor.ingest([0xB0, 70, 60])
        #expect(absoluteFirst.events == [.knob(index: 0, value: 0.5, delta: 0)])
        let absoluteNext = processor.ingest([0xB0, 70, 110])
        #expect(absoluteNext.events == [.knob(index: 0, value: 1, delta: 0.5)])

        let relativeFirst = processor.ingest([0xB0, 71, 1])
        if case .knob(let index, let value, let delta) = relativeFirst.events.first {
            #expect(index == 1)
            #expect(abs(value - (0.5 + 1.0 / 127.0)) < 1e-9)
            #expect(delta == 0)
        } else {
            Issue.record("expected relative knob")
        }
        let relativeNext = processor.ingest([0xB0, 71, 127])
        if case .knob(_, let value, let delta) = relativeNext.events.first {
            #expect(abs(value - 0.5) < 1e-9)
            #expect(abs(delta + 1.0 / 127.0) < 1e-9)
        } else {
            Issue.record("expected relative knob")
        }

        processor.install(program: relativeKnobProgram())
        let relativeReset = processor.ingest([0xB0, 71, 64])
        if case .knob(_, let value, let delta) = relativeReset.events.first {
            #expect(value == 0)
            #expect(delta == 0)
        } else {
            Issue.record("expected relative knob after reconnect")
        }
    }

    @Test
    func learnBindsNextControlAndRemovesConflicts() throws {
        var processor = MIDIInputProcessor.generic()
        processor.install(program: try #require(MPKProgram.parse(try fixtureBytes(0))))
        processor.setLearnTarget(.pad(0))

        let learned = processor.ingest([0x99, 60, 100])
        #expect(learned.events.isEmpty)
        #expect(learned.learned?.address == MIDIAddress(kind: .note, channel: 9, number: 60))
        #expect(learned.learned?.target == .pad(0))
        #expect(processor.learnTarget == nil)

        let oldAddress = processor.ingest([0x99, 36, 100])
        #expect(oldAddress.events.isEmpty)
        #expect(oldAddress.needsProgramQuery)
        #expect(processor.ingest([0x99, 60, 100]).events == [.padDown(index: 0, velocity: 100.0 / 127.0)])

        processor.setLearnTarget(.pad(2))
        let rebound = processor.ingest([0x99, 60, 100])
        #expect(rebound.learned?.target == .pad(2))
        #expect(processor.ingest([0x99, 60, 100]).events == [.padDown(index: 2, velocity: 100.0 / 127.0)])

        var layer = MIDIBindingLayer()
        var baseMap = program0Map()
        layer.bind(MIDIAddress(kind: .note, channel: 9, number: 40), to: .pad(0), base: baseMap)
        let afterFirst = layer.applying(to: baseMap)
        #expect(afterFirst.controls[MIDIAddress(kind: .note, channel: 9, number: 36)] == nil)
        #expect(afterFirst.controls[MIDIAddress(kind: .controlChange, channel: 9, number: 16)] == nil)
        #expect(afterFirst.controls[MIDIAddress(kind: .note, channel: 9, number: 40)] == .pad(0))

        layer.bind(MIDIAddress(kind: .note, channel: 9, number: 40), to: .pad(1), base: baseMap)
        let afterSecond = layer.applying(to: baseMap)
        #expect(afterSecond.controls[MIDIAddress(kind: .note, channel: 9, number: 37)] == nil)
        #expect(afterSecond.controls[MIDIAddress(kind: .note, channel: 9, number: 40)] == .pad(1))

        baseMap = afterSecond
        #expect(baseMap.controls[MIDIAddress(kind: .note, channel: 9, number: 40)] == .pad(1))
    }

    @Test
    func bindingsPersistPerDeviceName() throws {
        let suite = "SamplerMIDITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var layer = MIDIBindingLayer()
        layer.bind(MIDIAddress(kind: .controlChange, channel: 0, number: 20),
                   to: .knob(3), base: MIDIGenericMap.make())
        MIDIBindingStore.save(layer, for: "Device A", defaults: defaults)
        #expect(MIDIBindingStore.load(for: "Device A", defaults: defaults) == layer)
        #expect(MIDIBindingStore.load(for: "Device B", defaults: defaults).isEmpty)

        let stored = try JSONDecoder().decode(
            StoredMIDIBindings.self,
            from: try #require(defaults.data(forKey: MIDIBindingStore.key(for: "Device A")))
        )
        #expect(stored.layer() == layer)

        MIDIBindingStore.remove(for: "Device A", defaults: defaults)
        #expect(MIDIBindingStore.load(for: "Device A", defaults: defaults).isEmpty)
    }

    @Test
    func mainQueueCoalescesKnobFloodAndKeepsOrder() {
        let suite = "SamplerMIDITests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = MIDIEngine(defaults: defaults)
        var knobFlood: [MIDIControlEvent] = []
        for step in 0..<200 {
            knobFlood.append(.knob(index: 0, value: Double(step) / 199.0, delta: 1.0 / 199.0))
        }
        engine.enqueueMain(
            [.padDown(index: 0, velocity: 1)] + knobFlood + [.padUp(index: 0)],
            stateChanged: false
        )
        let first = engine.takePendingMainEvents().events
        #expect(first.count == 3)
        #expect(first.first == .padDown(index: 0, velocity: 1))
        #expect(first.last == .padUp(index: 0))
        if case .knob(0, let value, let delta) = first[1] {
            #expect(abs(value - 1.0) < 1e-9)
            #expect(abs(delta - 200.0 / 199.0) < 1e-6)
        } else {
            Issue.record("expected coalesced knob event with accumulated delta")
        }

        engine.enqueueMain([
            .knob(index: 0, value: 0.2, delta: 0.2),
            .knob(index: 1, value: 0.4, delta: 0.4),
            .knob(index: 0, value: 0.6, delta: 0.4),
        ], stateChanged: false)
        let second = engine.takePendingMainEvents().events
        #expect(second.count == 3)
        if case .knob(0, let value, _) = second.last {
            #expect(value == 0.6)
        } else {
            Issue.record("expected final knob value")
        }
    }

    @Test @MainActor
    func virtualSourceDeliversEventsAndLearnsBindings() async throws {
        let sourceName = "VibeaseMusic Test MIDI \(UUID().uuidString.prefix(6))"
        let suite = "SamplerMIDITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var sourceClient: MIDIClientRef = 0
        guard MIDIClientCreate("SamplerMIDITestSource" as CFString, nil, nil, &sourceClient) == noErr,
              sourceClient != 0 else {
            return
        }
        var source: MIDIEndpointRef = 0
        guard MIDISourceCreate(sourceClient, sourceName as CFString, &source) == noErr,
              source != 0 else {
            MIDIClientDispose(sourceClient)
            return
        }
        defer {
            MIDIEndpointDispose(source)
            MIDIClientDispose(sourceClient)
        }

        let controller = MIDIController(defaults: defaults)
        let log = EventLog()
        controller.start()
        defer { controller.stop() }
        #expect(controller.connectForTesting(sourceName: sourceName))
        #expect(controller.activeDevice?.name == sourceName)
        try? await Task.sleep(for: .milliseconds(50))
        controller.realtimeHandler = { event in log.appendRealtime(event) }
        controller.onEvent = { event in log.appendMain(event) }

        let chord: [UInt8] = [
            0x99, 36, 100,
            0x99, 37, 90,
            0x99, 36, 0,
            0x99, 37, 0,
        ]
        #expect(sendPackets([chord], from: source) == noErr)
        let receivedChord = await waitUntil {
            log.snapshot().main.count >= 4
        }
        #expect(receivedChord)
        let chordState = log.snapshot()
        #expect(chordState.main.prefix(4) == [
            .padDown(index: 0, velocity: 100.0 / 127.0),
            .padDown(index: 1, velocity: 90.0 / 127.0),
            .padUp(index: 0),
            .padUp(index: 1),
        ])
        #expect(chordState.realtime.count >= 4)
        #expect(Array(chordState.realtime.prefix(4)) == Array(chordState.main.prefix(4)))

        let floodBefore = log.snapshot().main.count
        var flood: [UInt8] = []
        for value in 0...120 {
            flood.append(contentsOf: [0xB0, 70, UInt8(value)])
        }
        #expect(sendPackets([flood], from: source) == noErr)
        let receivedFlood = await waitUntil {
            log.snapshot().main.count > floodBefore
        }
        #expect(receivedFlood)
        let floodMain = Array(log.snapshot().main.dropFirst(floodBefore))
        #expect(floodMain.count < 121)
        if case .knob(let index, let value, _) = floodMain.last {
            #expect(index == 0)
            #expect(value == Double(120) / 127.0)
        } else {
            Issue.record("expected final knob state after flood")
        }
        #expect(log.snapshot().realtime.count >= 4 + 121)

        controller.learnTarget = .pad(5)
        let beforeLearn = log.snapshot().main.count
        #expect(sendPackets([[0x90, 60, 100]], from: source) == noErr)
        let learned = await waitUntil {
            controller.learnTarget == nil && controller.hasCustomBindings
        }
        #expect(learned)
        #expect(log.snapshot().main.count == beforeLearn)
        let persisted = await waitUntil {
            defaults.data(forKey: MIDIBindingStore.key(for: sourceName)) != nil
        }
        #expect(persisted)

        #expect(sendPackets([[0x90, 60, 100]], from: source) == noErr)
        let bound = await waitUntil {
            log.snapshot().main.count > beforeLearn
        }
        #expect(bound)
        let boundMain = Array(log.snapshot().main.dropFirst(beforeLearn))
        #expect(boundMain.first == .padDown(index: 5, velocity: 100.0 / 127.0))

        controller.resetBindings()
        #expect(controller.hasCustomBindings == false)
        #expect(defaults.data(forKey: MIDIBindingStore.key(for: sourceName)) == nil)

        let beforeStop = log.snapshot().main.count
        #expect(sendPackets([[0x90, 62, 100]], from: source) == noErr)
        #expect(await waitUntil { log.snapshot().main.count > beforeStop })
        controller.stop()
        #expect(await waitUntil {
            log.snapshot().main.count >= beforeStop + 3
        })
        let afterStop = Array(log.snapshot().main.dropFirst(beforeStop))
        #expect(afterStop.contains(.keyUp(note: 62)))
        #expect(afterStop.contains(.disconnected))
    }

    @Test @MainActor
    func virtualSourceRemovalDeliversDisconnected() async throws {
        let sourceName = "VibeaseMusic Unplug MIDI \(UUID().uuidString.prefix(6))"
        let suite = "SamplerMIDITests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var sourceClient: MIDIClientRef = 0
        guard MIDIClientCreate("SamplerMIDIUnplugSource" as CFString, nil, nil, &sourceClient) == noErr,
              sourceClient != 0 else {
            return
        }
        var source: MIDIEndpointRef = 0
        guard MIDISourceCreate(sourceClient, sourceName as CFString, &source) == noErr,
              source != 0 else {
            MIDIClientDispose(sourceClient)
            return
        }
        var sourceDisposed = false
        defer {
            if !sourceDisposed { MIDIEndpointDispose(source) }
            MIDIClientDispose(sourceClient)
        }

        let controller = MIDIController(defaults: defaults)
        let log = EventLog()
        controller.start()
        defer { controller.stop() }
        #expect(controller.connectForTesting(sourceName: sourceName))
        controller.onEvent = { event in log.appendMain(event) }

        MIDIEndpointDispose(source)
        sourceDisposed = true
        let disconnected = await waitUntil {
            log.snapshot().main.contains(.disconnected)
        }
        #expect(disconnected)
    }

    @Test
    func sysExCapAndPitchBendLearnAndAbletonCC1JoystickY() throws {
        var parser = MIDIStreamParser()
        var oversized: [UInt8] = [0xF0]
        oversized.append(contentsOf: repeatElement(0x01, count: MIDIStreamParser.maxSysExLength + 64))
        oversized.append(0xF7)
        #expect(parser.consume(oversized).isEmpty)
        #expect(parser.consume([0x90, 60, 100]) == [.noteOn(channel: 0, note: 60, velocity: 100)])

        var processor = MIDIInputProcessor.provisionalMPK()
        let program2 = try #require(MPKProgram.parse(try fixtureBytes(2)))
        _ = processor.ingest(try fixtureBytes(2))
        #expect(program2.name == "PGM:AbletonLive")
        let joy = processor.ingest([0xB0, 1, 127])
        #expect(joy.events == [.joystickY(1)])
        #expect(!joy.needsProgramQuery)

        processor.setLearnTarget(.joystickX)
        let learned = processor.ingest([0xE0, 0, 127])
        #expect(learned.learned?.0 == MIDIAddress(kind: .pitchBend, channel: 0, number: 0))
        #expect(learned.learned?.1 == .joystickX)
        #expect(processor.learnTarget == nil)
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 2.0,
                           _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }
}

private func program0Map() -> MIDIMap {
    MPKProgram.parse((try? fixtureBytes(0)) ?? [])?.midiMap
        ?? MIDIGenericMap.make()
}
