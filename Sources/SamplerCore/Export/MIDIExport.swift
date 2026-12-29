import Foundation

enum MIDIExport {
    private struct NoteEvent {
        var tick: Int
        var priority: Int
        var order: Int
        var status: UInt8
        var note: UInt8
        var velocity: UInt8
    }

    static func data(project: SamplerProject, range: ExportRequest.Range,
                     padNames: [Int: String]) throws -> Data {
        let plan = try ExportPlanBuilder.build(project, range: range)
        let anySolo = project.pads.contains(where: \.solo)
        var padNotes: [Int: [NoteEvent]] = [:]
        var order = 0

        for occurrence in plan.occurrences {
            let pattern = plan.patterns[occurrence.patternSlot]
            for event in pattern.events {
                guard event.probability > 0,
                      event.pad >= 0, event.pad < SamplerConstants.padCount,
                      event.tick >= 0, event.tick < pattern.lengthTicks,
                      !occurrence.mutedPads.contains(event.pad) else { continue }
                let settings = project.pads.indices.contains(event.pad) ? project.pads[event.pad] : PadSettings()
                guard !settings.mute, !anySolo || settings.solo else { continue }

                let swung = ExportPlanBuilder.swungTick(event.tick, swing: project.swing)
                let base = occurrence.startTick + swung
                let span = event.duration > 0 ? event.duration : SamplerConstants.ppq / 4
                let ratchets = min(max(event.ratchet, 1), 8)
                let spacing = Double(span) / Double(ratchets)
                let note = UInt8(min(127, max(0, 36 + event.pad)))
                let rawVelocity = event.velocity.isFinite ? event.velocity : 0
                guard rawVelocity > 0 else { continue }
                let velocity = UInt8(min(127, max(1, Int((rawVelocity * 127).rounded()))))
                let eventEnd = min(plan.totalTicks, base + span)

                for ratchet in 0..<ratchets {
                    let start = base + Int((Double(ratchet) * spacing).rounded())
                    guard start >= 0, start < plan.totalTicks else { continue }
                    let nextStart = ratchet + 1 < ratchets
                        ? base + Int((Double(ratchet + 1) * spacing).rounded())
                        : eventEnd
                    let end = min(plan.totalTicks, max(start + 1, min(nextStart, eventEnd)))
                    guard end > start else { continue }
                    padNotes[event.pad, default: []].append(NoteEvent(
                        tick: start, priority: 1, order: order, status: 0x90,
                        note: note, velocity: velocity
                    ))
                    order += 1
                    padNotes[event.pad, default: []].append(NoteEvent(
                        tick: end, priority: 0, order: order, status: 0x80,
                        note: note, velocity: 0
                    ))
                    order += 1
                }
            }
        }

        let usedPads = padNotes.keys.sorted()
        guard !usedPads.isEmpty else { throw ExportError.nothingToRender }

        var output = Data()
        appendBytes(Array("MThd".utf8), to: &output)
        appendBigEndian(UInt32(6), to: &output)
        appendBigEndian(UInt16(1), to: &output)
        appendBigEndian(UInt16(usedPads.count + 1), to: &output)
        appendBigEndian(UInt16(SamplerConstants.ppq), to: &output)

        var tempoTrack = Data()
        let microseconds = UInt32(min(0xFF_FFFF, max(1, Int((60_000_000.0 / project.bpm).rounded()))))
        appendVariableLength(0, to: &tempoTrack)
        tempoTrack.append(0xFF)
        tempoTrack.append(0x51)
        tempoTrack.append(0x03)
        tempoTrack.append(UInt8((microseconds >> 16) & 0xFF))
        tempoTrack.append(UInt8((microseconds >> 8) & 0xFF))
        tempoTrack.append(UInt8(microseconds & 0xFF))
        appendVariableLength(plan.totalTicks, to: &tempoTrack)
        tempoTrack.append(contentsOf: [0xFF, 0x2F, 0x00])
        appendTrack(tempoTrack, to: &output)

        for pad in usedPads {
            var track = Data()
            let name = trackName(pad: pad, project: project, padNames: padNames)
            let nameBytes = Array(name.utf8)
            appendVariableLength(0, to: &track)
            track.append(0xFF)
            track.append(0x03)
            appendVariableLength(nameBytes.count, to: &track)
            track.append(contentsOf: nameBytes)

            let events = padNotes[pad, default: []].sorted {
                if $0.tick != $1.tick { return $0.tick < $1.tick }
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.order < $1.order
            }
            var previousTick = 0
            for event in events {
                appendVariableLength(max(0, event.tick - previousTick), to: &track)
                track.append(event.status | 0x00)
                track.append(event.note)
                track.append(event.velocity)
                previousTick = event.tick
            }
            appendVariableLength(max(0, plan.totalTicks - previousTick), to: &track)
            track.append(contentsOf: [0xFF, 0x2F, 0x00])
            appendTrack(track, to: &output)
        }
        return output
    }

    private static func trackName(pad: Int, project: SamplerProject,
                                  padNames: [Int: String]) -> String {
        if let name = padNames[pad], !name.isEmpty { return name }
        if project.pads.indices.contains(pad), let label = project.pads[pad].label, !label.isEmpty { return label }
        return String(localized: "打击垫 \(pad + 1)")
    }

    private static func appendTrack(_ track: Data, to output: inout Data) {
        appendBytes(Array("MTrk".utf8), to: &output)
        appendBigEndian(UInt32(track.count), to: &output)
        output.append(track)
    }

    private static func appendVariableLength(_ value: Int, to data: inout Data) {
        var number = UInt32(max(0, min(value, 0x0FFF_FFFF)))
        var buffer = [UInt8]()
        buffer.append(UInt8(number & 0x7F))
        number >>= 7
        while number > 0 {
            buffer.append(UInt8((number & 0x7F) | 0x80))
            number >>= 7
        }
        data.append(contentsOf: buffer.reversed())
    }

    private static func appendBigEndian(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8(value & 0xFF))
    }

    private static func appendBytes(_ bytes: [UInt8], to data: inout Data) {
        data.append(contentsOf: bytes)
    }
}
