import SamplerCore
import SwiftUI

/// Idle, fetching, analysing and error overlays rendered inside the deck's `.skScreen()`.
struct DeckStateOverlay: View {
    let phase: SourceDeck.Phase
    let sourceTitle: String?
    let hasWaveform: Bool
    let onLoadCurrentSong: () -> Void
    let onRetry: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch phase {
        case .empty:
            emptyScreen
        case .fetching(let progress):
            fetchingScreen(progress: progress)
        case .analyzing:
            if !hasWaveform {
                analyzingScreen
            } else {
                analyzingCornerBanner
            }
        case .failed(let message):
            failureScreen(message: message)
        case .ready:
            EmptyView()
        }
    }

    // MARK: - Idle Powered-On Screen Backdrop

    private var idleGridBackdrop: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let rulerH = WaveformCanvasNSView.rulerHeight
            let waveH = max(h - rulerH, 1)
            let midY = floor(rulerH + waveH * 0.5)
            let qOffset = floor(waveH * 0.23)

            ZStack(alignment: .topLeading) {
                // Ruler strip
                Rectangle()
                    .fill(Color(hex: 0x151311))
                    .frame(width: w, height: rulerH)
                Rectangle()
                    .fill(SK.ivory.opacity(0.11))
                    .frame(width: w, height: 1)
                    .offset(y: rulerH - 1)

                // Faint vertical grid ticks
                ForEach(1..<8, id: \.self) { col in
                    let x = floor(w * CGFloat(col) / 8.0)
                    Rectangle()
                        .fill(SK.ivory.opacity(0.035))
                        .frame(width: 1, height: waveH)
                        .offset(x: x, y: rulerH)
                }

                // Barely visible dB guide lines + centre zero line
                Rectangle()
                    .fill(SK.ivory.opacity(0.08))
                    .frame(width: w, height: 1)
                    .offset(y: midY)
                if qOffset > 14 {
                    Rectangle()
                        .fill(SK.ivory.opacity(0.035))
                        .frame(width: w, height: 1)
                        .offset(y: midY - qOffset)
                    Rectangle()
                        .fill(SK.ivory.opacity(0.035))
                        .frame(width: w, height: 1)
                        .offset(y: midY + qOffset)
                }
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Empty State

    private var emptyScreen: some View {
        ZStack {
            idleGridBackdrop
            VStack(spacing: 12) {
                Text("载入当前歌曲、拖入音频文件，或打开录音切片")
                    .font(SK.body)
                    .foregroundStyle(SK.inkSecondary)
                Button(action: onLoadCurrentSong) {
                    Label("取当前歌曲", systemImage: "music.note")
                        .labelStyle(DeckKeyLabelStyle())
                }
                .buttonStyle(.skKey(light: SK.ivory, padding: 12))
                .accessibilityLabel("取当前歌曲")
            }
            .padding(.top, WaveformCanvasNSView.rulerHeight * 0.5)
        }
    }

    // MARK: - Fetching State

    private func fetchingScreen(progress: Double?) -> some View {
        ZStack {
            idleGridBackdrop
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    SKLamp(isOn: true, color: SK.amber)
                    Text(sourceTitle.map { "正在获取「\($0)」…" } ?? "正在获取音频…")
                        .font(SK.body)
                        .foregroundStyle(SK.ink)
                        .lineLimit(1)
                }
                HStack(spacing: 10) {
                    DeckProgressBar(progress: progress, reduceMotion: reduceMotion)
                        .frame(width: 240, height: 6)
                    if let progress {
                        Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                            .font(SK.readout)
                            .foregroundStyle(SK.inkSecondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
            .padding(.top, WaveformCanvasNSView.rulerHeight * 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在获取音频")
        .accessibilityValue(progress.map { "\(Int(($0 * 100).rounded()))%" } ?? String(localized: "进行中"))
    }

    // MARK: - Analyzing State

    private var analyzingScreen: some View {
        ZStack {
            idleGridBackdrop
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    SKLamp(isOn: true, color: SK.amber)
                    Text("正在解码并生成波形…")
                        .font(SK.body)
                        .foregroundStyle(SK.ink)
                }
                DeckProgressBar(progress: nil, reduceMotion: reduceMotion)
                    .frame(width: 220, height: 6)
            }
            .padding(.top, WaveformCanvasNSView.rulerHeight * 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在解码并生成波形")
    }

    /// Shown non-blockingly once the waveform has already appeared while tempo/key/onsets fill in.
    private var analyzingCornerBanner: some View {
        VStack {
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    SKLamp(isOn: true, color: SK.amber)
                    Text("分析节拍与调性…")
                        .font(SK.caption)
                        .foregroundStyle(SK.inkSecondary)
                }
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(SK.screen.opacity(0.88))
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(SK.hairline, lineWidth: 1)
                        }
                }
                .padding(.top, WaveformCanvasNSView.rulerHeight + 6)
                .padding(.trailing, 8)
            }
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Failure State

    private func failureScreen(message: String) -> some View {
        ZStack {
            idleGridBackdrop
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(SK.amber)
                    Text(message)
                        .font(SK.body)
                        .foregroundStyle(SK.ink)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: 460)
                Button("重试", action: onRetry)
                    .buttonStyle(.skKey(light: SK.ivory, padding: 14))
                    .accessibilityLabel("重试载入音频")
            }
            .padding(.top, WaveformCanvasNSView.rulerHeight * 0.5)
        }
    }
}

/// Hardware-styled linear progress bar (determinate or gentle indeterminate sweep).
private struct DeckProgressBar: View {
    let progress: Double?
    let reduceMotion: Bool

    @State private var sweep: CGFloat = -0.35

    var body: some View {
        GeometryReader { proxy in
            let w = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(SK.well)
                    .overlay {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(SK.hairline, lineWidth: 1)
                    }
                if let progress {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(SK.amber)
                        .frame(width: max(w * CGFloat(min(max(progress, 0), 1)), 4))
                } else if reduceMotion {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(SK.amber.opacity(0.75))
                        .frame(width: w * 0.45)
                        .offset(x: w * 0.275)
                } else {
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(SK.amber)
                        .frame(width: w * 0.34)
                        .offset(x: sweep * w)
                        .onAppear {
                            sweep = -0.34
                            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                                sweep = 1.0
                            }
                        }
                        .onDisappear {
                            var transaction = Transaction(animation: nil)
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { sweep = -0.34 }
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        }
    }
}
