// Classic theme: Liquid Glass QR login sheet matching ClassicSettingsView.
import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct ClassicLoginSheet: View {
    private enum Phase: Equatable {
        case loading
        case waiting          // 801
        case scanned(String)  // 802, nickname
        case expired          // 800
        case success
        case failed(String)
    }

    @State private var phase: Phase = .loading
    @State private var qrImage: NSImage?
    @State private var pollTask: Task<Void, Never>?

    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        let sheetRadius: CGFloat = 20
        let sheetShape = RoundedRectangle(cornerRadius: sheetRadius, style: .continuous)
        let qrRadius: CGFloat = 18
        let qrShape = RoundedRectangle(cornerRadius: qrRadius, style: .continuous)

        ZStack {
            BehindWindowLiquidGlass(style: .regular, cornerRadius: sheetRadius, isDark: isDark)

            LinearGradient(
                stops: isDark
                    ? [
                        .init(color: Color(white: 0.11).opacity(0.56), location: 0.0),
                        .init(color: Color(white: 0.085).opacity(0.68), location: 1.0),
                    ]
                    : [
                        .init(color: Color.white.opacity(0.76), location: 0.0),
                        .init(color: Color(white: 0.95).opacity(0.80), location: 1.0),
                    ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)

            LinearGradient(
                stops: [
                    .init(color: .white.opacity(isDark ? 0.06 : 0.44), location: 0.0),
                    .init(color: .white.opacity(isDark ? 0.015 : 0.12), location: 0.28),
                    .init(color: .clear, location: 0.56),
                    .init(color: .white.opacity(isDark ? 0.025 : 0.14), location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .allowsHitTesting(false)

            VStack(spacing: 18) {
                HStack(alignment: .top) {
                    Color.clear.frame(width: 26, height: 26)
                    Spacer(minLength: 0)
                    VStack(spacing: 5) {
                        Text("登录网易云音乐")
                            .font(.system(size: 16.5, weight: .semibold))
                            .foregroundStyle(isDark ? Color.white.opacity(0.96) : Color.black.opacity(0.90))
                        Text("使用网易云音乐 App 扫码登录")
                            .font(.system(size: 12))
                            .foregroundStyle(isDark ? Color.white.opacity(0.62) : Color.black.opacity(0.56))
                    }
                    Spacer(minLength: 0)
                    LiquidGlassBareGlyphButton(
                        systemName: "xmark",
                        size: 11,
                        weight: .semibold,
                        hitSize: 26
                    ) {
                        dismiss()
                    }
                    .help("关闭")
                }
                .padding(.horizontal, 16)
                .padding(.top, 18)

                ZStack {
                    qrShape
                        .fill(.white)
                        .frame(width: 214, height: 214)
                        .overlay(
                            qrShape.strokeBorder(
                                LinearGradient(
                                    colors: [
                                        .white.opacity(isDark ? 0.44 : 0.96),
                                        .black.opacity(isDark ? 0.14 : 0.08),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.85
                            )
                        )
                        .shadow(color: .black.opacity(isDark ? 0.34 : 0.10), radius: 16, y: 6)

                    if let qrImage {
                        Image(nsImage: qrImage)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: 182, height: 182)
                            .blur(radius: overlayVisible ? 3.5 : 0)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.black)
                    }

                    if overlayVisible {
                        VStack(spacing: 10) {
                            switch phase {
                            case .expired:
                                Image(systemName: "arrow.clockwise.circle.fill")
                                    .font(.system(size: 32, weight: .medium))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.92) : Color.black.opacity(0.84))
                                Text("二维码已失效")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.88))
                                LiquidGlassCapsuleButton("刷新", role: .prominent, size: .compact) {
                                    startLogin()
                                }
                            case .scanned(let nickname):
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 32))
                                    .foregroundStyle(Color(red: 0.20, green: 0.82, blue: 0.38))
                                Text("已扫码")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.95) : Color.black.opacity(0.90))
                                Text(nickname.isEmpty
                                     ? String(localized: "请在手机上确认")
                                     : String(localized: "\(nickname)，请在手机上确认"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(isDark ? Color.white.opacity(0.68) : Color.black.opacity(0.60))
                            default:
                                EmptyView()
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                        .background {
                            LiquidGlassCardSurface(cornerRadius: 14)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: .black.opacity(isDark ? 0.32 : 0.12), radius: 12, y: 4)
                    }
                }
                .padding(.vertical, 2)

                statusPill

                HStack(spacing: 10) {
                    if case .failed = phase {
                        LiquidGlassCapsuleButton("重试", role: .prominent, size: .compact) {
                            startLogin()
                        }
                    }
                    LiquidGlassCapsuleButton("取消", role: .secondary, size: .compact) {
                        dismiss()
                    }
                }
                .padding(.bottom, 20)
            }
        }
        .frame(width: 332)
        .clipShape(sheetShape)
        .overlay(DualSpecularRim(cornerRadius: sheetRadius, tone: .adaptive(colorScheme)))
        .background(LoginSheetWindowConfigurator())
        .focusEffectDisabled()
        .onAppear { startLogin() }
        .onDisappear { pollTask?.cancel() }
    }

    private var statusPill: some View {
        let message: String = {
            switch phase {
            case .loading: return String(localized: "正在获取二维码…")
            case .waiting: return String(localized: "打开网易云音乐 App，扫一扫登录")
            case .scanned: return String(localized: "等待手机确认…")
            case .expired: return String(localized: "二维码已失效，请刷新")
            case .success: return String(localized: "登录成功！")
            case .failed(let msg): return msg
            }
        }()

        let isError: Bool = {
            if case .failed = phase { return true }
            return false
        }()

        return HStack(spacing: 6) {
            if isError {
                Image(systemName: "exclamationmark.circle")
                    .font(.system(size: 11, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 11.5, weight: isError ? .medium : .regular))
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(
            isDark
                ? Color.white.opacity(isError ? 0.90 : 0.64)
                : Color.black.opacity(isError ? 0.86 : 0.56)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background {
            Capsule()
                .fill(isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.045))
                .overlay(
                    Capsule().strokeBorder(
                        isDark ? Color.white.opacity(0.12) : Color.black.opacity(0.06),
                        lineWidth: 0.55
                    )
                )
        }
        .padding(.horizontal, 18)
    }

    private var overlayVisible: Bool {
        switch phase {
        case .expired, .scanned: return true
        default: return false
        }
    }

    private func startLogin() {
        pollTask?.cancel()
        phase = .loading
        qrImage = nil
        pollTask = Task {
            do {
                let unikey = try await NeteaseAPI.qrKey()
                let url = NeteaseAPI.qrLoginURL(unikey: unikey)
                qrImage = Self.generateQR(from: url)
                phase = .waiting

                var consecutiveErrors = 0
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1.2))
                    let check: NeteaseAPI.QRCheckResponse
                    do {
                        check = try await NeteaseAPI.qrCheck(unikey: unikey)
                        consecutiveErrors = 0
                    } catch {
                        // Ride out transient network blips; the QR code stays valid meanwhile.
                        consecutiveErrors += 1
                        if Task.isCancelled || consecutiveErrors >= 5 { throw error }
                        continue
                    }
                    switch check.code {
                    case 800:
                        phase = .expired
                        return
                    case 801:
                        if case .waiting = phase {} else { phase = .waiting }
                    case 802:
                        phase = .scanned(check.nickname ?? "")
                    case 803:
                        phase = .success
                        await account.bootstrap()
                        ToastCenter.shared.show(String(localized: "欢迎回来，\(account.profile?.nickname ?? "")"))
                        dismiss()
                        return
                    default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled {
                    phase = .failed(error.localizedDescription)
                }
            }
        }
    }

    private static func generateQR(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 180, height: 180))
    }
}

private struct LoginSheetWindowConfigurator: NSViewRepresentable {
    final class ViewHost: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            if window.isOpaque { window.isOpaque = false }
            if window.backgroundColor != .clear { window.backgroundColor = .clear }
        }
    }

    func makeNSView(context: Context) -> ViewHost { ViewHost() }
    func updateNSView(_ nsView: ViewHost, context: Context) { nsView.apply() }
}
