import SamplerCore
import SwiftUI

/// Popover for audio engine status, error recovery, and output buffer size selection.
struct AudioStatusPopoverView: View {
    let session: SamplerSession

    @State private var bufferSize: Int

    init(session: SamplerSession) {
        self.session = session
        _bufferSize = State(initialValue: session.engine.preferredBufferSize)
    }

    var body: some View {
        let status = session.engine.status()
        let sampleRate = session.engine.sampleRate
        let hasError = session.engineError != nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SKLamp(isOn: hasError || session.engine.isRunning, color: hasError ? SK.accent : SK.green)
                Text("音频引擎")
                    .font(SK.bodyStrong)
                    .foregroundStyle(SK.ink)
                Spacer(minLength: 8)
                Text(
                    hasError
                        ? String(localized: "输出异常")
                        : (session.engine.isRunning
                           ? (session.engine.isStandby ? String(localized: "运行中 · 节能待机") : String(localized: "运行中"))
                           : String(localized: "未启动"))
                )
                    .font(SK.label)
                    .foregroundStyle(hasError ? SK.accent : (session.engine.isRunning ? SK.green : SK.inkSecondary))
            }

            if let error = session.engineError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error)
                        .font(SK.label)
                        .foregroundStyle(SK.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer(minLength: 0)
                        Button("重试启动") { session.startEngine() }
                            .buttonStyle(.skKey(isOn: true, light: SK.accent, height: 26, padding: 12))
                    }
                }
                .padding(10)
                .skWell(radius: 8)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("缓冲大小（采样）")
                    .font(SK.label)
                    .foregroundStyle(SK.inkSecondary)
                SKSegmented(
                    options: SamplerEngine.bufferSizes,
                    selection: Binding(
                        get: { bufferSize },
                        set: { next in
                            bufferSize = next
                            applyBufferSize(next)
                        }
                    ),
                    light: SK.amber
                ) { size in
                    "\(size)"
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("音频缓冲大小")
            }

            HStack(spacing: 12) {
                metric(title: "采样率", value: formatSampleRate(sampleRate))
                metric(title: "输出延迟", value: formatLatency(sampleRate: sampleRate))
                metric(title: "渲染负载", value: "\(Int((Double(status.renderLoad) * 100).rounded()))%")
            }
            .padding(10)
            .skWell(radius: 8)
        }
        .padding(14)
        .frame(width: 300)
        .background { SKChassis() }
        .environment(\.colorScheme, .dark)
        .tint(SK.amber)
        .focusEffectDisabled()
        .onAppear {
            bufferSize = session.engine.preferredBufferSize
        }
    }

    private func metric(title: LocalizedStringKey, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(SK.caption)
                .foregroundStyle(SK.inkTertiary)
            Text(value)
                .font(SK.readout)
                .foregroundStyle(SK.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func applyBufferSize(_ size: Int) {
        let wasRunning = session.engine.isRunning
        session.engine.preferredBufferSize = size
        if wasRunning || session.engineError != nil {
            session.engine.stop()
            session.startEngine()
        }
    }

    private func formatSampleRate(_ rate: Double) -> String {
        let khz = rate / 1000
        return abs(khz.rounded() - khz) < 0.05
            ? String(format: "%.0f kHz", khz)
            : String(format: "%.1f kHz", khz)
    }

    private func formatLatency(sampleRate: Double) -> String {
        let reported = session.engine.outputLatency
        let seconds = reported > 0 ? reported : Double(bufferSize) / max(sampleRate, 1)
        return String(format: "%.1f ms", seconds * 1000)
    }
}
