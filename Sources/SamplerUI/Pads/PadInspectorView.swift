import AppKit
import SamplerCore
import SwiftUI

/// Sound of the selected pad: eight knobs laid out like the MPK's, plus switches.
/// When a pad belongs to a group (1–8), sound and performance parameters sync across the group
/// (hold Option while editing to adjust only the selected pad).
struct PadInspectorView: View {
    let session: SamplerSession

    private var shouldSyncGroup: Bool {
        !NSEvent.modifierFlags.contains(.option)
    }

    var body: some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let group = settings.chokeGroup
        let groupCount = group > 0 ? session.chokeGroupMembers(group).count : 0

        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(SK.padColor(settings.colorIndex))
                    .frame(width: 8, height: 8)
                Text(session.knobPage == .master ? String(localized: "总线") : session.padName(pad))
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                    .lineLimit(1)
                if session.knobPage != .master, group > 0, groupCount > 1 {
                    let groupColor = SK.padColor(group - 1)
                    Text("组\(group) 同步")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(SK.ivory)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(groupColor.opacity(0.32))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(groupColor.opacity(0.85), lineWidth: 0.85)
                                }
                        }
                        .fixedSize()
                        .help("同组 \(groupCount) 个打击垫的参数同步联动（起点/终点仍各自独立；按住 ⌥ 仅调当前打击垫）")
                }
                Spacer(minLength: 4)
                SKSegmented(options: KnobPage.allCases, selection: Bindable(session).knobPage, light: SK.amber, horizontalPadding: 8) { $0.title }
            }
            .frame(height: SK.keyHeight)
            PadSampleStrip(session: session)
            knobs(isEnabled: session.knobPage == .master || !settings.isEmpty)
            switches(pad: pad, settings: settings)
                .disabled(settings.isEmpty)
        }
        .padding(SK.inset)
        .skModule()
    }

    private func knobs(isEnabled: Bool) -> some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(session.knobPage.parameters[(row * 4)..<(row * 4 + 4)]) { parameter in
                        SKKnob(title: parameter.title, value: parameter.normalized(in: session),
                               display: parameter.display(in: session), isBipolar: parameter.isBipolar,
                               isEnabled: isEnabled, diameter: 40,
                               onChange: { parameter.setNormalized($0, in: session, syncGroup: shouldSyncGroup) },
                               onReset: { parameter.reset(in: session, syncGroup: shouldSyncGroup) })
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .skWell()
    }

    @ViewBuilder
    private func switches(pad: Int, settings: PadSettings) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                SKSegmented(
                    options: PlayMode.allCases,
                    selection: Binding(
                        get: { settings.playMode },
                        set: { mode in
                            session.editPad(pad, syncGroup: shouldSyncGroup) { $0.playMode = mode }
                        }
                    ),
                    light: SK.amber
                ) {
                    switch $0 {
                    case .oneShot: return String(localized: "单次")
                    case .gate: return String(localized: "按住")
                    case .loop: return String(localized: "循环")
                    }
                }
                Spacer(minLength: 0)
                Button("反转") {
                    let target = !settings.reverse
                    session.editPad(pad, syncGroup: shouldSyncGroup) { $0.reverse = target }
                }
                .buttonStyle(.skKey(isOn: settings.reverse, light: SK.amber))
                Button("静音") {
                    let target = !settings.mute
                    session.editPad(pad, syncGroup: shouldSyncGroup) { $0.mute = target }
                }
                .buttonStyle(.skKey(isOn: settings.mute, light: SK.accent))
                Button("独奏") {
                    let target = !settings.solo
                    session.editPad(pad, syncGroup: shouldSyncGroup) { $0.solo = target }
                }
                .buttonStyle(.skKey(isOn: settings.solo, light: SK.amber))
            }
            HStack(spacing: 8) {
                SKSegmented(
                    options: FilterType.allCases,
                    selection: Binding(
                        get: { settings.filter },
                        set: { type in
                            session.editPad(pad, syncGroup: shouldSyncGroup) { $0.filter = type }
                        }
                    ),
                    light: SK.amber
                ) {
                    switch $0 {
                    case .off: return String(localized: "直通")
                    case .lowPass: return String(localized: "低通")
                    case .highPass: return String(localized: "高通")
                    case .bandPass: return String(localized: "带通")
                    }
                }
                Spacer(minLength: 0)
                Button("跟随速度") {
                    let target: StretchMode = settings.stretch == .tempoSync ? .varispeed : .tempoSync
                    session.editPad(pad, syncGroup: shouldSyncGroup) { $0.stretch = target }
                }
                .buttonStyle(.skKey(isOn: settings.stretch == .tempoSync, light: SK.amber))
                .disabled(session.library.asset(settings.assetID ?? UUID())?.bpm == nil)
                .help("按工程速度拉伸长度，音高保持不变。需要采样带有 BPM。")
            }
            HStack(spacing: 8) {
                Text("分组")
                    .font(SK.label)
                    .foregroundStyle(settings.isEmpty ? SK.inkDisabled : SK.inkSecondary)
                    .fixedSize()
                ChokeGroupStrip(
                    selection: Binding(
                        get: { settings.chokeGroup },
                        set: { session.setChokeGroup($0, for: pad) }
                    ),
                    allowsToggleOff: true
                )
                .opacity(settings.isEmpty ? 0.45 : 1)
            }
            .help("同一分组内的打击垫发声互斥（同时只响一个）且调整参数时自动同步；按住 ⌥ 可仅调当前打击垫")
        }
    }
}
