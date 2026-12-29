import Foundation

struct MPKPadDefinition: Equatable, Sendable {
    var note: Int
    var programChange: Int
    var controlChange: Int
}

struct MPKKnobDefinition: Equatable, Sendable {
    enum Mode: Int, Sendable {
        case absolute = 0
        case relative = 1
    }

    var mode: Mode
    var controlChange: Int
    var minimum: Int
    var maximum: Int
    var name: String
}

struct MPKProgram: Equatable, Sendable {
    static let header: [UInt8] = [0xF0, 0x47, 0x00, 0x49, 0x67, 0x01, 0x76]
    static let requestPrefix: [UInt8] = [0xF0, 0x47, 0x7F, 0x49, 0x66, 0x00, 0x01]

    var programNumber: Int
    var name: String
    var padChannel: Int
    var aftertouchMode: Int
    var keyChannel: Int
    var octave: Int
    var pads: [MPKPadDefinition]
    var knobs: [MPKKnobDefinition]
    var transpose: Int

    init(programNumber: Int, name: String, padChannel: Int, aftertouchMode: Int = 0,
         keyChannel: Int, octave: Int = 0, pads: [MPKPadDefinition],
         knobs: [MPKKnobDefinition], transpose: Int = 12) {
        self.programNumber = programNumber
        self.name = name
        self.padChannel = padChannel
        self.aftertouchMode = aftertouchMode
        self.keyChannel = keyChannel
        self.octave = octave
        self.pads = pads
        self.knobs = knobs
        self.transpose = transpose
    }

    static func query(program: Int = 0) -> [UInt8] {
        requestPrefix + [UInt8(clamping: program), 0xF7]
    }

    static func parse(_ bytes: [UInt8]) -> MPKProgram? {
        guard bytes.count == 254,
              Array(bytes.prefix(header.count)) == header,
              bytes.last == 0xF7 else { return nil }
        let padChannel = Int(bytes[24])
        let keyChannel = Int(bytes[26])
        guard (0..<16).contains(padChannel), (0..<16).contains(keyChannel) else { return nil }

        let programName = asciiName(bytes[8..<24])
        var pads: [MPKPadDefinition] = []
        pads.reserveCapacity(16)
        for index in 0..<16 {
            let offset = 44 + index * 3
            pads.append(MPKPadDefinition(
                note: Int(bytes[offset]),
                programChange: Int(bytes[offset + 1]),
                controlChange: Int(bytes[offset + 2])
            ))
        }
        var knobs: [MPKKnobDefinition] = []
        knobs.reserveCapacity(8)
        for index in 0..<8 {
            let offset = 92 + index * 20
            let mode = MPKKnobDefinition.Mode(rawValue: Int(bytes[offset])) ?? .absolute
            let name = asciiName(bytes[(offset + 4)..<(offset + 20)])
            knobs.append(MPKKnobDefinition(
                mode: mode,
                controlChange: Int(bytes[offset + 1]),
                minimum: Int(bytes[offset + 2]),
                maximum: Int(bytes[offset + 3]),
                name: name
            ))
        }
        return MPKProgram(
            programNumber: Int(bytes[7]),
            name: programName,
            padChannel: padChannel,
            aftertouchMode: Int(bytes[25]),
            keyChannel: keyChannel,
            octave: Int(bytes[27]),
            pads: pads,
            knobs: knobs,
            transpose: Int(bytes[252])
        )
    }

    var midiMap: MIDIMap {
        var controls: [MIDIAddress: MIDITarget] = [:]
        for (index, pad) in pads.enumerated() {
            let note = MIDIAddress(kind: .note, channel: padChannel, number: pad.note)
            controls[note] = .pad(index)
            let cc = MIDIAddress(kind: .controlChange, channel: padChannel, number: pad.controlChange)
            controls[cc] = .pad(index)
        }
        for (index, knob) in knobs.enumerated() {
            // CC 1 on the key channel is reserved for the hardware joystick Y (DJ filter).
            if knob.controlChange == 1 { continue }
            let address = MIDIAddress(kind: .controlChange, channel: keyChannel, number: knob.controlChange)
            controls[address] = .knob(index)
        }
        return MIDIMap(programName: name, padChannel: padChannel, keyChannel: keyChannel, controls: controls)
    }

    private static func asciiName(_ slice: ArraySlice<UInt8>) -> String {
        let bytes = slice.prefix { $0 != 0 }
        let text = String(bytes: bytes, encoding: .ascii)
            ?? String(bytes: bytes, encoding: .isoLatin1)
            ?? ""
        return text.trimmingCharacters(in: .whitespaces)
    }
}
