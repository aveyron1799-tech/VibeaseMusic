// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

struct ClassicDailySongsView: View {
    @State private var tracks: [Track] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    @Environment(PlayerService.self) private var player
    @Environment(AccountStore.self) private var account
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                    .padding(.horizontal, ClassicTheme.Layout.contentInset)
                    .padding(.top, 16)

                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 300)
                } else if let errorMessage {
                    ClassicErrorStateView(message: errorMessage) {
                        Task { await load() }
                    }
                    .frame(minHeight: 300)
                } else if tracks.isEmpty {
                    ClassicEmptyStateView(icon: "calendar.badge.clock", title: "暂无每日推荐",
                                   subtitle: "多听几首歌培养口味，每天 6:00 更新")
                        .frame(minHeight: 300)
                } else {
                    ClassicTrackListView(tracks: tracks, source: .daily)
                        .padding(.horizontal, ClassicTheme.Layout.contentInset - 10)
                }
                Color.clear.frame(height: 8)
            }
        }
        .classicHoverScrollIndicators()
        .navigationTitle("每日推荐")
        .task(id: account.sessionVersion) {
            tracks = []
            await load()
        }
    }

    private var header: some View {
        let radius: CGFloat = 20
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        return ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(url: tracks.first?.album.picUrl?.resizedImageURL(1024))
                .frame(height: 220)
                .frame(maxWidth: .infinity)
                .clipped()
            LinearGradient(colors: [.black.opacity(0.18), .black.opacity(0.74)],
                           startPoint: .top, endPoint: .bottom)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar")
                            .font(.system(size: 26, weight: .medium))
                        Text(dateString)
                            .font(.system(size: 14, weight: .medium))
                            .opacity(0.85)
                    }
                    Text("每日推荐")
                        .font(.system(size: 30, weight: .bold))
                    Text("根据你的音乐口味 · 每天 6:00 更新")
                        .font(.system(size: 12))
                        .opacity(0.74)
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)

                Spacer()

                LiquidGlassCapsuleButton(
                    "播放全部",
                    systemImage: "play.fill",
                    role: .onDarkMedia,
                    disabled: tracks.isEmpty
                ) {
                    player.play(tracks: tracks, source: .daily)
                }
            }
            .padding(22)
        }
        .clipShape(shape)
        .overlay(DualSpecularRim(cornerRadius: radius, tone: .adaptive(colorScheme)))
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.30 : 0.10),
            radius: 14,
            y: 5
        )
    }

    private static let dateFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = .current
        fmt.setLocalizedDateFormatFromTemplate("MMMdEEEE")
        return fmt
    }()

    private var dateString: String {
        Self.dateFormatter.string(from: .now)
    }

    private func load() async {
        let version = account.sessionVersion
        guard account.isLoggedIn else {
            isLoading = false
            errorMessage = String(localized: "登录后才能查看每日推荐")
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            let result = try await NeteaseAPI.dailyRecommendSongs()
            guard !Task.isCancelled, version == account.sessionVersion else { return }
            tracks = result
            isLoading = false
        } catch {
            guard !Task.isCancelled, version == account.sessionVersion else { return }
            isLoading = false
            errorMessage = error.localizedDescription
        }
    }
}
