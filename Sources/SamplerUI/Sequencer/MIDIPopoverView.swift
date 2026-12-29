import SamplerCore
import SwiftUI

/// Popover showing connected MIDI controller status, program name, an interactive MPK mini
/// layout for MIDI learn, and mapping reset.
struct MIDIPopoverView: View {
    let session: SamplerSession

    @State private var padBank = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var midi: MIDIController { session.midi }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let target = midi.learnTarget {
                learnBanner(target: target)
            }
            hardwareSurface
            footer
        }
        .padding(14)
        .frame(width: 528)
        .background { SKChassis() }
        .environment(\.colorScheme, .dark)
        .tint(SK.amber)
        .focusEffectDisabled()
    }

    private var header: some View {
        HStack(spacing: 10) {
            SKLamp(isOn: midi.activeDevice != nil, color: SK.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(midi.activeDevice?.name ?? String(localized: "未连接 MIDI 控制器"))
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let program = midi.programName, !program.isEmpty {
                        Text("程序：\(program)")
                            .font(SK.caption)
                            .foregroundStyle(SK.amber)
                    } else {
                        Text(midi.activeDevice != nil ? String(localized: "已读取默认映射") : String(localized: "插入 MPK mini 或其他控制器后自动识别"))
                            .font(SK.caption)
                            .foregroundStyle(SK.inkSecondary)
                    }
                    if midi.devices.count > 1 {
                        Text("共 \(midi.devices.count) 台设备")
                            .font(SK.caption)
                            .foregroundStyle(SK.inkTertiary)
                    }
                }
            }
            Spacer(minLength: 8)
            SKSegmented(options: [0, 1], selection: $padBank, light: SK.ivory) { bank in
                bank == 0 ? String(localized: "库 A") : String(localized: "库 B")
            }
            .accessibilityLabel("硬件打击垫库")
        }
    }

    private func learnBanner(target: MIDITarget) -> some View {
        HStack(spacing: 8) {
            SKLamp(isOn: true, color: SK.amber)
            Text("正在学习「\(targetName(target))」，请触发硬件上的目标控件")
                .font(SK.label)
                .foregroundStyle(SK.ivory)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("取消") { midi.learnTarget = nil }
                .buttonStyle(.skKey(height: 22, padding: 8))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .skWell(radius: 7)
    }

    /// Schematic drawing of the MPK mini's joystick, 2x4 pads and 2x4 knobs.
    private var hardwareSurface: some View {
        HStack(alignment: .center, spacing: 12) {
            joystickColumn
            padsSection
            knobsSection
        }
        .padding(12)
        .skModule(radius: 10)
    }

    private var joystickColumn: some View {
        VStack(spacing: 8) {
            Text("摇杆")
                .font(SK.caption)
                .foregroundStyle(SK.inkTertiary)
            ZStack {
                Circle()
                    .fill(SK.well)
                    .frame(width: 52, height: 52)
                    .overlay { Circle().stroke(SK.hairline, lineWidth: 1) }
                Circle()
                    .fill(LinearGradient(colors: [Color(hex: 0xE8594F), Color(hex: 0xA8322C)], startPoint: .top, endPoint: .bottom))
                    .frame(width: 24, height: 24)
                    .overlay { Circle().stroke(Color.black.opacity(0.6), lineWidth: 1) }
                    .shadow(color: .black.opacity(0.5), radius: 3, y: 2)
            }
            VStack(spacing: 4) {
                joystickKey(title: "左右弯音", target: .joystickX)
                joystickKey(title: "上下滤波", target: .joystickY)
            }
        }
        .frame(width: 66)
    }

    private func joystickKey(title: LocalizedStringKey, target: MIDITarget) -> some View {
        let learning = midi.learnTarget == target
        return Button { toggleLearn(target) } label: {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                if let address = addressLabel(for: target) {
                    Text(address)
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(learning ? SK.amber : SK.inkTertiary)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.skKey(isOn: learning, light: SK.amber, height: 26, padding: 4))
        .accessibilityLabel(Text(targetName(target)))
        .accessibilityAddTraits(learning ? .isSelected : [])
    }

    private var padsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(padBank == 0 ? "打击垫 1–8" : "打击垫 9–16")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                Spacer(minLength: 0)
            }
            VStack(spacing: 6) {
                // Top row: pads 5-8 (or 13-16); Bottom row: pads 1-4 (or 9-12), matching hardware.
                ForEach([1, 0], id: \.self) { row in
                    HStack(spacing: 6) {
                        ForEach(0..<4, id: \.self) { col in
                            let index = padBank * 8 + row * 4 + col
                            mpkPadButton(index: index)
                        }
                    }
                }
            }
            .padding(6)
            .skWell(radius: 7)
        }
    }

    private func mpkPadButton(index: Int) -> some View {
        let target = MIDITarget.pad(index)
        let learning = midi.learnTarget == target
        let mapped = addressLabel(for: target)
        let color = SK.padColor(index / 2)
        return Button { toggleLearn(target) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("P\(index + 1)")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(learning ? SK.amber : SK.ink)
                Spacer(minLength: 0)
                Text(mapped ?? "—")
                    .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                    .foregroundStyle(learning ? SK.amber : SK.inkTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(5)
            .frame(width: 42, height: 42, alignment: .topLeading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                shape
                    .fill(LinearGradient(colors: [SK.rubberTop, SK.rubberBottom], startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(learning ? SK.amber : color.opacity(0.85))
                            .frame(height: 2.5)
                            .padding(.horizontal, 5)
                            .padding(.bottom, 3)
                    }
                    .overlay {
                        shape.strokeBorder(learning ? SK.amber : SK.seam, lineWidth: learning ? 1.5 : 1)
                    }
            }
            .shadow(color: learning && !reduceMotion ? SK.amber.opacity(0.45) : .clear, radius: 4)
        }
        .buttonStyle(.plain)
        .help("点击开始学习打击垫 \(index + 1)")
        .accessibilityLabel(Text("打击垫 \(index + 1)，\(mapped ?? String(localized: "未映射"))"))
        .accessibilityAddTraits(learning ? .isSelected : [])
    }

    private var knobsSection: some View {
        let params = session.knobPage.parameters
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("旋钮 1–8")
                    .font(SK.caption)
                    .foregroundStyle(SK.inkTertiary)
                Spacer(minLength: 0)
                Text(session.knobPage.title)
                    .font(SK.caption)
                    .foregroundStyle(SK.amber)
            }
            VStack(spacing: 8) {
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 8) {
                        ForEach(0..<4, id: \.self) { col in
                            let index = row * 4 + col
                            let paramTitle = params.indices.contains(index) ? params[index].title : "K\(index + 1)"
                            mpkKnobButton(index: index, paramTitle: paramTitle)
                        }
                    }
                }
            }
            .padding(8)
            .skWell(radius: 7)
        }
    }

    private func mpkKnobButton(index: Int, paramTitle: String) -> some View {
        let target = MIDITarget.knob(index)
        let learning = midi.learnTarget == target
        let mapped = addressLabel(for: target)
        return Button { toggleLearn(target) } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Color(hex: 0x56504A), Color(hex: 0x2B2825)], startPoint: .top, endPoint: .bottom))
                        .frame(width: 26, height: 26)
                        .overlay {
                            Circle().stroke(learning ? SK.amber : Color.black.opacity(0.75), lineWidth: learning ? 1.5 : 1)
                        }
                    Capsule()
                        .fill(learning ? SK.amber : SK.ivory)
                        .frame(width: 2, height: 7)
                        .offset(y: -5)
                }
                .shadow(color: learning && !reduceMotion ? SK.amber.opacity(0.55) : .clear, radius: 4)
                Text(mapped ?? "K\(index + 1)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(learning ? SK.amber : SK.inkSecondary)
                    .lineLimit(1)
            }
            .frame(width: 34)
        }
        .buttonStyle(.plain)
        .help("点击学习旋钮 \(index + 1)（当前页：\(paramTitle)）")
        .accessibilityLabel(Text("旋钮 \(index + 1)，\(paramTitle)，\(mapped ?? String(localized: "未映射"))"))
        .accessibilityAddTraits(learning ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text("点击任意打击垫、旋钮或摇杆方向即可进入 MIDI 学习")
                .font(SK.caption)
                .foregroundStyle(SK.inkTertiary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("恢复默认映射") {
                midi.learnTarget = nil
                midi.resetBindings()
            }
            .buttonStyle(.skKey(height: 26, padding: 10))
            .disabled(!midi.hasCustomBindings && midi.learnTarget == nil)
        }
    }

    private func toggleLearn(_ target: MIDITarget) {
        midi.learnTarget = (midi.learnTarget == target) ? nil : target
    }

    private func addressLabel(for target: MIDITarget) -> String? {
        guard let map = midi.map,
              let address = map.controls.first(where: { $0.value == target })?.key else {
            return nil
        }
        switch address.kind {
        case .note: return "N\(address.number)"
        case .controlChange: return "CC\(address.number)"
        case .pitchBend: return "PB"
        }
    }

    private func targetName(_ target: MIDITarget) -> String {
        switch target {
        case .pad(let index): return String(localized: "打击垫 \(index + 1)")
        case .knob(let index): return String(localized: "旋钮 \(index + 1)")
        case .joystickX: return String(localized: "摇杆左右弯音")
        case .joystickY: return String(localized: "摇杆上下滤波")
        }
    }
}
