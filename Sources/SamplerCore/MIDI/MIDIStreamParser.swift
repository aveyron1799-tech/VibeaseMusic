import Foundation

enum ParsedMIDIMessage: Equatable, Sendable {
    case noteOff(channel: Int, note: Int)
    case noteOn(channel: Int, note: Int, velocity: Int)
    case polyPressure(channel: Int, note: Int, value: Int)
    case controlChange(channel: Int, controller: Int, value: Int)
    case programChange(channel: Int, program: Int)
    case channelPressure(channel: Int, value: Int)
    /// Raw 14-bit value, 0...16383, centre 8192.
    case pitchBend(channel: Int, value: Int)
    /// Complete message including F0 and F7.
    case sysEx([UInt8])
}

struct MIDIStreamParser {
    static let maxSysExLength = 65_536

    private var runningStatus: UInt8?
    private var activeStatus: UInt8?
    private var expectedData = 0
    private var data: [UInt8] = []
    private var inSysEx = false
    private var droppingSysEx = false
    private var sysExData: [UInt8] = []

    init() {
        data.reserveCapacity(2)
        sysExData.reserveCapacity(256)
    }

    static func parse(_ bytes: [UInt8]) -> [ParsedMIDIMessage] {
        var parser = MIDIStreamParser()
        return parser.consume(bytes)
    }

    mutating func consume<S: Sequence>(_ bytes: S) -> [ParsedMIDIMessage] where S.Element == UInt8 {
        var output: [ParsedMIDIMessage] = []
        for byte in bytes {
            process(byte, into: &output)
        }
        return output
    }

    mutating func consume(_ bytes: UnsafeRawBufferPointer) -> [ParsedMIDIMessage] {
        var output: [ParsedMIDIMessage] = []
        for byte in bytes {
            process(byte, into: &output)
        }
        return output
    }

    private mutating func process(_ byte: UInt8, into output: inout [ParsedMIDIMessage]) {
        if byte >= 0xF8 { return }

        if inSysEx {
            if byte == 0xF7 {
                if !droppingSysEx, sysExData.count < Self.maxSysExLength {
                    sysExData.append(byte)
                    output.append(.sysEx(sysExData))
                }
                sysExData.removeAll(keepingCapacity: true)
                inSysEx = false
                droppingSysEx = false
                runningStatus = nil
                activeStatus = nil
                return
            }
            if byte == 0xF0 {
                sysExData.removeAll(keepingCapacity: true)
                sysExData.append(byte)
                droppingSysEx = false
                return
            }
            if byte < 0x80 {
                if !droppingSysEx {
                    if sysExData.count + 1 < Self.maxSysExLength {
                        sysExData.append(byte)
                    } else {
                        sysExData.removeAll(keepingCapacity: true)
                        droppingSysEx = true
                    }
                }
                return
            }
            sysExData.removeAll(keepingCapacity: true)
            inSysEx = false
            droppingSysEx = false
            runningStatus = nil
            activeStatus = nil
        }

        if byte >= 0x80 {
            let statusType = byte & 0xF0
            if (0x80...0xE0).contains(statusType) {
                runningStatus = byte
                activeStatus = byte
                expectedData = dataByteCount(for: byte)
                data.removeAll(keepingCapacity: true)
                return
            }
            runningStatus = nil
            activeStatus = nil
            data.removeAll(keepingCapacity: true)
            switch byte {
            case 0xF0:
                inSysEx = true
                droppingSysEx = false
                sysExData.removeAll(keepingCapacity: true)
                sysExData.append(byte)
            case 0xF1, 0xF3:
                activeStatus = byte
                expectedData = 1
            case 0xF2:
                activeStatus = byte
                expectedData = 2
            default:
                break
            }
            return
        }

        if activeStatus == nil, let running = runningStatus {
            activeStatus = running
            expectedData = dataByteCount(for: running)
            data.removeAll(keepingCapacity: true)
        }
        guard let status = activeStatus else { return }
        data.append(byte)
        guard data.count >= expectedData else { return }
        defer {
            activeStatus = nil
            data.removeAll(keepingCapacity: true)
        }
        if status >= 0xF0 { return }

        let channel = Int(status & 0x0F)
        switch status & 0xF0 {
        case 0x80:
            output.append(.noteOff(channel: channel, note: Int(data[0])))
        case 0x90:
            if data[1] == 0 {
                output.append(.noteOff(channel: channel, note: Int(data[0])))
            } else {
                output.append(.noteOn(channel: channel, note: Int(data[0]), velocity: Int(data[1])))
            }
        case 0xA0:
            output.append(.polyPressure(channel: channel, note: Int(data[0]), value: Int(data[1])))
        case 0xB0:
            output.append(.controlChange(channel: channel, controller: Int(data[0]), value: Int(data[1])))
        case 0xC0:
            output.append(.programChange(channel: channel, program: Int(data[0])))
        case 0xD0:
            output.append(.channelPressure(channel: channel, value: Int(data[0])))
        case 0xE0:
            let value = (Int(data[1]) << 7) | Int(data[0])
            output.append(.pitchBend(channel: channel, value: value))
        default:
            break
        }
    }

    private func dataByteCount(for status: UInt8) -> Int {
        let high = status & 0xF0
        return high == 0xC0 || high == 0xD0 ? 1 : 2
    }
}
