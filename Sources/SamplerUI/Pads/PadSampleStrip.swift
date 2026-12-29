import AppKit
import SamplerCore
import SwiftUI

/// What the selected pad plays and where it came from. The edges of the lit region drag.
struct PadSampleStrip: View {
    let session: SamplerSession

    @State private var waveform: WaveformPyramid?
    @State private var loadedID: UUID?

    static let height: CGFloat = 64

    var body: some View {
        let pad = session.selectedPad
        let settings = session.project.pads[pad]
        let asset = settings.assetID.flatMap(session.library.asset)
        HStack(spacing: 10) {
            cover(asset)
            VStack(alignment: .leading, spacing: 4) {
                Text(caption(asset))
                    .font(SK.caption)
                    .foregroundStyle(SK.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                GeometryReader { proxy in
                    ZStack {
                        PadWaveform(waveform: loadedID == asset?.id ? waveform : nil,
                                    region: region(settings, asset), color: SK.padColor(settings.colorIndex),
                                    isReversed: settings.reverse)
                        if let asset {
                            SKPlayhead { [engine = session.engine] in
                                var status = engine.status()
                                let position = withUnsafeBytes(of: &status.padPlayhead) { $0.bindMemory(to: Float.self)[pad] }
                                guard position >= 0 else { return nil }
                                let region = region(session.project.pads[pad], asset)
                                let local = settings.reverse ? 1 - Double(position) : Double(position)
                                return region.lowerBound + (region.upperBound - region.lowerBound) * local
                            }
                            handle(asset, settings, isStart: true, width: proxy.size.width)
                            handle(asset, settings, isStart: false, width: proxy.size.width)
                        }
                    }
                }
                .skScreen(radius: 5)
            }
        }
        .frame(height: Self.height)
        .task(id: asset?.id) {
            guard let id = asset?.id else { return loadedID = nil }
            let loaded = try? await session.library.waveform(for: id)
            guard !Task.isCancelled else { return }
            waveform = loaded
            loadedID = id
        }
    }

    private func caption(_ asset: SampleAsset?) -> String {
        guard let source = asset?.source else { return String(localized: "拖入采样或音频文件") }
        return source.artist.isEmpty ? source.title : "\(source.title) · \(source.artist)"
    }

    private func region(_ settings: PadSettings, _ asset: SampleAsset?) -> ClosedRange<Double> {
        guard let asset, asset.frameCount > 0, settings.endFrame > settings.startFrame else { return 0...1 }
        let total = Double(asset.frameCount)
        return Double(settings.startFrame) / total...Double(settings.endFrame) / total
    }

    @ViewBuilder
    private func cover(_ asset: SampleAsset?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Group {
            if let asset, let url = session.library.coverURL(for: asset.source), let image = SKThumbnail.image(url, side: 128) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: asset == nil ? "square.dashed" : "waveform")
                    .font(.system(size: 18, weight: .light))
                    .foregroundStyle(SK.inkTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(SK.well)
            }
        }
        .frame(width: Self.height, height: Self.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .accessibilityHidden(true)
    }

    private func handle(_ asset: SampleAsset, _ settings: PadSettings, isStart: Bool, width: CGFloat) -> some View {
        let region = region(settings, asset)
        let x = (isStart ? region.lowerBound : region.upperBound) * width
        let parameter: KnobParameter = isStart ? .start : .end
        return SKDragSurface(
            capturesPointer: false,
            cursor: .resizeLeftRight,
            onDrag: { delta in
                let current = parameter.normalized(in: session)
                parameter.setNormalized(current + Double(delta.x / max(width, 1)) * (delta.isFine ? 0.1 : 1), in: session)
            },
            onDoubleClick: { parameter.reset(in: session) }
        )
        .frame(width: 10)
        .position(x: min(max(x, 5), width - 5), y: 21)
        .frame(maxHeight: .infinity)
        .accessibilityElement()
        .accessibilityLabel(parameter.title)
        .accessibilityValue(parameter.display(in: session))
    }
}

private struct PadWaveform: View {
    let waveform: WaveformPyramid?
    let region: ClosedRange<Double>
    let color: Color
    let isReversed: Bool

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            guard let waveform, size.width > 1 else { return }
            let count = Int(size.width)
            let bins = waveform.bins(in: 0..<Double(waveform.buffer.frameCount), count: count)
            let peak = max(bins.map { max(abs($0.min), abs($0.max)) }.max() ?? 0, 0.02)
            let mid = size.height / 2
            let scale = (mid - 3) / CGFloat(peak)
            var inside = Path(), outside = Path()
            for (x, bin) in bins.enumerated() {
                let position = Double(x) / Double(count)
                let top = mid - CGFloat(bin.max) * scale
                let height = max(CGFloat(bin.max - bin.min) * scale, 1)
                let column = CGRect(x: CGFloat(x), y: top, width: 1, height: height)
                if region.contains(position) { inside.addRect(column) } else { outside.addRect(column) }
            }
            context.fill(outside, with: .color(SK.inkDisabled))
            context.fill(inside, with: .color(color))
            for edge in [region.lowerBound, region.upperBound] {
                let x = min(max((edge * size.width).rounded(), 0), size.width - 1)
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(SK.ivory.opacity(0.8)))
            }
        }
        .accessibilityHidden(true)
    }
}
