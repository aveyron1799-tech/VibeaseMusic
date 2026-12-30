import SamplerCore
import SwiftUI

public struct SamplerRootView: View {
    let session: SamplerSession

    @State private var isFullScreen = false

    public init(session: SamplerSession) { self.session = session }

    public var body: some View {
        VStack(spacing: SK.gap) {
            TransportBarView(session: session, isFullScreen: isFullScreen)
            Group {
                switch session.page {
                case .workbench: workbench
                case .arrange: ArrangeView(session: session)
                case .crate: crate
                }
            }
            .transition(.opacity)
        }
        .animation(SK.page, value: session.page)
        .padding([.horizontal, .bottom], SK.gap)
        .ignoresSafeArea(.container, edges: isFullScreen ? [] : .top)
        .background {
            SKChassis()
            TransportWindowBridge(
                allowsWindowDrag: false,
                managesToolbar: true,
                onVisibilityChange: { visible in
                    session.setWindowVisible(visible)
                }
            ) { fullScreen in
                isFullScreen = fullScreen
            }
        }
        .overlay(alignment: .bottom) { NoticeView(session: session) }
        .environment(\.colorScheme, .dark)
        .tint(SK.amber)
        .focusEffectDisabled()
        .frame(minWidth: SK.minWindow.width, minHeight: SK.minWindow.height)
    }

    private var workbench: some View {
        VStack(spacing: SK.gap) {
            WaveformDeckView(session: session)
                .frame(minHeight: 250, maxHeight: .infinity)
            HStack(alignment: .top, spacing: SK.gap) {
                PadGridView(session: session)
                StepSequencerView(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                PadInspectorView(session: session)
                    .frame(width: 330)
            }
            .frame(height: 420)
        }
    }

    private var crate: some View {
        VStack(spacing: SK.gap) {
            CrateView(session: session)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            PadStripView(session: session)
        }
    }
}

private struct NoticeView: View {
    let session: SamplerSession
    @State private var shown: SamplerNotice?

    var body: some View {
        ZStack {
            if let shown {
                HStack(spacing: 8) {
                    SKLamp(isOn: true, color: shown.tone == .failure ? SK.accent : shown.tone == .success ? SK.green : SK.amber)
                    Text(shown.message).font(SK.body).foregroundStyle(SK.ink)
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .skModule(radius: 10)
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityAddTraits(.updatesFrequently)
            }
        }
        .animation(SK.panel, value: shown)
        .allowsHitTesting(false)
        .task(id: session.notice?.id) {
            guard let notice = session.notice else { return }
            shown = notice
            try? await Task.sleep(for: .seconds(notice.tone == .failure ? 5 : 2.6))
            guard !Task.isCancelled else { return }
            shown = nil
        }
    }
}
