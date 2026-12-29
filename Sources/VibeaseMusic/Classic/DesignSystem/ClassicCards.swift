// Classic theme: the original interface, kept intact alongside Washi.
import AppKit
import SwiftUI

// MARK: - Cover card (playlists / albums)

struct ClassicCoverCard: View {
    let coverURL: URL?
    let title: String
    var subtitle: String?
    var playCount: Int = 0
    var size: CGFloat = ClassicTheme.Layout.cardSize
    var onPlay: (() -> Void)?
    let onOpen: () -> Void

    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Button(action: onOpen) {
                ClassicCoverCardBody(
                    coverURL: coverURL,
                    title: title,
                    subtitle: subtitle,
                    playCount: playCount,
                    size: size
                )
            }
            .buttonStyle(.classicInteractiveCard)

            if let onPlay, isHovering {
                ClassicPlayOverlayButton(action: onPlay)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                    .padding(8)
                    .frame(width: size, height: size, alignment: .bottomLeading)
                    .zIndex(1)
            }
        }
        .onSettledHover { isHovering = $0 }
        .animation(ClassicAnimation.spring, value: isHovering)
    }
}

/// A navigable card with its play button outside the NavigationLink hit region.
/// Keeping the two controls as siblings prevents a play click from also routing.
struct ClassicNavigationCoverCard: View {
    let destination: Destination
    let coverURL: URL?
    let title: String
    var subtitle: String?
    var playCount: Int = 0
    var onPlay: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            NavigationLink(value: destination) {
                ClassicCoverCardBody(
                    coverURL: coverURL,
                    title: title,
                    subtitle: subtitle,
                    playCount: playCount
                )
            }
            .buttonStyle(.classicInteractiveCard)

            if let onPlay, isHovering {
                ClassicPlayOverlayButton(action: onPlay)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
                    .padding(8)
                    .frame(width: ClassicTheme.Layout.cardSize, height: ClassicTheme.Layout.cardSize, alignment: .bottomLeading)
                    .zIndex(1)
            }
        }
        .onSettledHover { isHovering = $0 }
        .animation(ClassicAnimation.spring, value: isHovering)
    }
}

// MARK: - Artist card (circular)

struct ClassicArtistCard: View {
    let artist: ArtistSummary
    var size: CGFloat = 128
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 10) {
                CachedAsyncImage(url: artist.picUrl?.resizedImageURL(256))
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                Text(artist.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            .frame(width: size + 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.classicInteractiveCard)
    }
}

// MARK: - Horizontal shelf

/// A horizontal scroll section whose track reaches the column edges;
/// the resting inset lives inside the HStack (kaset's slide-under trick).
struct ClassicShelf<Content: View>: View {
    let title: LocalizedStringKey
    var destination: Destination?
    var seeAll: (() -> Void)?
    var spacing: CGFloat = 16
    @ViewBuilder var content: () -> Content

    @State private var controller = ShelfScrollController()

    private var contentHeight: CGFloat { ClassicTheme.Layout.cardSize + 68 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                ClassicSectionHeader(title: title, destination: destination, action: seeAll)
                if let destination {
                    Spacer()
                    NavigationLink(value: destination) {
                        HStack(spacing: 3) {
                            Text("全部")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, ClassicTheme.Layout.contentInset)

            ShelfScrollView(contentHeight: contentHeight, controller: controller) {
                HStack(alignment: .top, spacing: spacing) {
                    Spacer().frame(width: ClassicTheme.Layout.contentInset - spacing)
                    content()
                    Spacer().frame(width: ClassicTheme.Layout.contentInset - spacing)
                }
                // Room for hover scale (1.02) and shadow without clipping at the top edge.
                .padding(.top, 8)
            }
            .frame(height: contentHeight)
            .overlay {
                ClassicShelfPagerOverlay(controller: controller)
            }
        }
    }
}

private struct ClassicShelfPagerOverlay: View {
    let controller: ShelfScrollController
    @State private var isHovering = false

    var body: some View {
        HStack {
            pagerButton(direction: -1, available: controller.canScrollLeft)
            Spacer()
            pagerButton(direction: 1, available: controller.canScrollRight)
        }
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onUnoccludedHover { isHovering = $0 }
    }

    private func pagerButton(direction: Int, available: Bool) -> some View {
        let visible = isHovering && available
        let label: LocalizedStringKey = direction < 0 ? "上一页" : "下一页"
        return Button {
            controller.scrollByPage(direction: direction)
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 30, height: 30)
                .classicCompatGlass(interactive: true, in: Circle())
                .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .accessibilityLabel(label)
        .help(label)
        .animation(ClassicAnimation.quick, value: visible)
        .padding(.horizontal, 6)
    }
}

// MARK: - AppKit horizontal shelf scroll view


// MARK: - Adaptive card grid

struct ClassicCardGrid<Content: View>: View {
    var minWidth: CGFloat = ClassicTheme.Layout.cardSize
    @ViewBuilder var content: () -> Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: minWidth, maximum: minWidth + 40),
                               spacing: 20, alignment: .top)],
            alignment: .leading, spacing: 24
        ) {
            content()
        }
    }
}

// MARK: - Error / empty states

struct ClassicErrorStateView: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("加载失败", systemImage: "wifi.exclamationmark")
        } description: {
            Text(message)
        } actions: {
            Button("重试", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(ClassicTheme.accent)
        }
    }
}

struct ClassicEmptyStateView: View {
    let icon: String
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title)
                .font(.headline)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
