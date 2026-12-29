import SamplerCore
import SwiftUI

/// Right-click popover for editing a single lit step's velocity, pitch, probability,
/// ratchet count, gate duration, and micro-timing offset.
struct StepInspectorPopoverView: View {
    let session: SamplerSession
    let eventID: UUID
    let stepIndex: Int
    let padName: String
    let padColor: Color
    let onClose: () -> Void

    private var event: NoteEvent? {
        session.selectedPattern.events.first { $0.id == eventID }
    }

    private var gridTicks: Int { session.grid.ticks }

    var body: some View {
        if let event {
            let nominalTick = stepIndex * gridTicks
            let rawOffset = microOffset(eventTick: event.tick, nominalTick: nominalTick, lengthTicks: session.selectedPattern.lengthTicks)
            let maxOffset = max(gridTicks / 2 - 2, 1)
            let minOffset = nominalTick == 0 ? 0 : -maxOffset

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(padColor)
                        .frame(width: 8, height: 8)
                    Text("\(padName) · 第 \(stepIndex + 1) 步")
                        .font(SK.bodyStrong)
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Button("重置") {
                        session.editEvent(eventID) { item in
                            item.velocity = 0.8
                            item.semitones = 0
                            item.probability = 1
                            item.ratchet = 1
                            item.duration = gridTicks
                            item.tick = nominalTick
                        }
                    }
                    .buttonStyle(.skKey(height: 22, padding: 8))
                    .help("恢复此步默认参数")
                }

                VStack(spacing: 8) {
                    sliderRow(
                        title: "力度",
                        valueText: "\(Int((event.velocity * 100).rounded()))%",
                        value: Binding(
                            get: { event.velocity },
                            set: { next in
                                session.editEvent(eventID, coalesce: "vel") { $0.velocity = min(max(next, 0.05), 1) }
                            }
                        ),
                        range: 0.05...1.0,
                        accent: padColor
                    )

                    sliderRow(
                        title: "音高",
                        valueText: event.semitones == 0 ? "0 st" : String(format: "%+d st", Int(event.semitones.rounded())),
                        value: Binding(
                            get: { event.semitones },
                            set: { next in
                                session.editEvent(eventID, coalesce: "pitch") { $0.semitones = next.rounded() }
                            }
                        ),
                        range: -24...24,
                        accent: SK.amber
                    )

                    sliderRow(
                        title: "概率",
                        valueText: "\(Int((event.probability * 100).rounded()))%",
                        value: Binding(
                            get: { event.probability },
                            set: { next in
                                session.editEvent(eventID, coalesce: "prob") { $0.probability = (next * 20).rounded() / 20 }
                            }
                        ),
                        range: 0.05...1.0,
                        accent: SK.ivory
                    )

                    HStack(spacing: 8) {
                        Text("连击")
                            .font(SK.label)
                            .foregroundStyle(SK.inkSecondary)
                            .frame(width: 36, alignment: .leading)
                        HStack(spacing: 3) {
                            ForEach([1, 2, 3, 4, 6, 8], id: \.self) { count in
                                Button("\(count)x") {
                                    session.editEvent(eventID) { $0.ratchet = count }
                                }
                                .buttonStyle(.skKey(isOn: event.ratchet == count, light: SK.amber, height: 22, padding: 6))
                            }
                        }
                        Spacer(minLength: 0)
                    }

                    sliderRow(
                        title: "长度",
                        valueText: formatDuration(event.duration),
                        value: Binding(
                            get: { Double(event.duration) },
                            set: { next in
                                let maxDur = max(session.selectedPattern.lengthTicks, gridTicks)
                                session.editEvent(eventID, coalesce: "dur") {
                                    $0.duration = min(max(Int(next.rounded()), 30), maxDur)
                                }
                            }
                        ),
                        range: 30...Double(min(max(gridTicks * 8, 960), session.selectedPattern.lengthTicks)),
                        accent: SK.ivory
                    )

                    sliderRow(
                        title: "微移",
                        valueText: rawOffset == 0 ? "0 tick" : String(format: "%+d tick", rawOffset),
                        value: Binding(
                            get: { Double(rawOffset) },
                            set: { next in
                                let clamped = min(max(Int(next.rounded()), minOffset), maxOffset)
                                session.editEvent(eventID, coalesce: "nudge") {
                                    $0.tick = max(0, nominalTick + clamped)
                                }
                            }
                        ),
                        range: Double(minOffset)...Double(maxOffset),
                        accent: SK.amber
                    )
                }
                .padding(10)
                .skWell(radius: 8)

                HStack {
                    Spacer(minLength: 0)
                    Button("删除此音符") {
                        session.editPattern { pattern in
                            pattern.events.removeAll { $0.id == eventID }
                        }
                        onClose()
                    }
                    .buttonStyle(.skKey(light: SK.accent, height: 24, padding: 10))
                }
            }
            .padding(12)
            .frame(width: 288)
            .background { SKChassis() }
            .environment(\.colorScheme, .dark)
            .tint(SK.amber)
            .focusEffectDisabled()
        } else {
            Text("该音符已移除")
                .font(SK.label)
                .foregroundStyle(SK.inkSecondary)
                .padding(14)
                .background { SKChassis() }
        }
    }

    private func sliderRow(title: LocalizedStringKey, valueText: String, value: Binding<Double>,
                           range: ClosedRange<Double>, accent: Color) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(SK.label)
                .foregroundStyle(SK.inkSecondary)
                .frame(width: 36, alignment: .leading)
            Slider(value: value, in: range)
                .tint(accent)
            Text(valueText)
                .font(SK.readout)
                .foregroundStyle(SK.ivory)
                .frame(width: 62, alignment: .trailing)
        }
    }

    private func microOffset(eventTick: Int, nominalTick: Int, lengthTicks: Int) -> Int {
        var diff = eventTick - nominalTick
        if diff > lengthTicks / 2 { diff -= lengthTicks }
        if diff < -lengthTicks / 2 { diff += lengthTicks }
        return diff
    }

    private func formatDuration(_ ticks: Int) -> String {
        let ratio = Double(ticks) / Double(max(gridTicks, 1))
        if abs(ratio - ratio.rounded()) < 0.08 && ratio >= 1 {
            return "\(Int(ratio.rounded())) 格"
        }
        return String(format: "%.2f 格", ratio)
    }
}
