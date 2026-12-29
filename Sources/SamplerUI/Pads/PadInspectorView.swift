import SamplerCore
import SwiftUI

/// Sound of the selected pad: eight knobs laid out like the MPK's, plus switches.
struct PadInspectorView: View {
    let session: SamplerSession

    var body: some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        VStack(spacing: SK.gap) {
            HStack(spacing: 10) {
                Circle()
                    .fill(SK.padColor(settings.colorIndex))
                    .frame(width: 8, height: 8)
                Text(session.knobPage == .master ? String(localized: "总线") : session.padName(pad))
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                SKSegmented(options: KnobPage.allCases, selection: Bindable(session).knobPage, light: SK.amber) { $0.title }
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
        Grid(horizontalSpacing: 4, verticalSpacing: 6) {
            ForEach(0..<2, id: \.self) { row in
                GridRow {
                    ForEach(session.knobPage.parameters[(row * 4)..<(row * 4 + 4)]) { parameter in
                        SKKnob(title: parameter.title, value: parameter.normalized(in: session),
                               display: parameter.display(in: session), isBipolar: parameter.isBipolar,
                               isEnabled: isEnabled,
                               onChange: { parameter.setNormalized($0, in: session) },
                               onReset: { parameter.reset(in: session) })
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .frame(maxHeight: .infinity)
        .skWell()
    }

    @ViewBuilder
    private func switches(pad: Int, settings: PadSettings) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                SKSegmented(options: PlayMode.allCases,
                            selection: Binding(get: { settings.playMode }, set: { mode in session.editPad(pad) { $0.playMode = mode } })) {
                    switch $0 {
                    case .oneShot: return String(localized: "单次")
                    case .gate: return String(localized: "按住")
                    case .loop: return String(localized: "循环")
                    }
                }
                Spacer(minLength: 0)
                Button("反转") { session.editPad(pad) { $0.reverse.toggle() } }
                    .buttonStyle(.skKey(isOn: settings.reverse))
                Button("静音") { session.editPad(pad) { $0.mute.toggle() } }
                    .buttonStyle(.skKey(isOn: settings.mute, light: SK.accent))
                Button("独奏") { session.editPad(pad) { $0.solo.toggle() } }
                    .buttonStyle(.skKey(isOn: settings.solo, light: SK.amber))
            }
            HStack(spacing: 8) {
                SKSegmented(options: FilterType.allCases,
                            selection: Binding(get: { settings.filter }, set: { type in session.editPad(pad) { $0.filter = type } })) {
                    switch $0 {
                    case .off: return String(localized: "直通")
                    case .lowPass: return String(localized: "低通")
                    case .highPass: return String(localized: "高通")
                    case .bandPass: return String(localized: "带通")
                    }
                }
                Spacer(minLength: 0)
                Button("跟随速度") {
                    session.editPad(pad) { $0.stretch = $0.stretch == .tempoSync ? .varispeed : .tempoSync }
                }
                .buttonStyle(.skKey(isOn: settings.stretch == .tempoSync))
                .disabled(session.library.asset(settings.assetID ?? UUID())?.bpm == nil)
                .help("按工程速度拉伸长度，音高保持不变。需要采样带有 BPM。")
            }
        }
    }
}
