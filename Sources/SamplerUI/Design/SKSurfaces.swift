import SwiftUI

extension View {
    /// A raised module bolted to the chassis, with an optional subtle focus halo when active.
    func skModule(radius: CGFloat = SK.moduleRadius, isFocused: Bool = false, focusColor: Color = SK.amber) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape
                .fill(LinearGradient(colors: [SK.panelTop, SK.panelBottom], startPoint: .top, endPoint: .bottom))
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: isFocused ? [focusColor.opacity(0.28), .clear] : [SK.highlight, .clear],
                            startPoint: .top, endPoint: .center
                        ),
                        lineWidth: 1
                    )
                }
                .overlay { shape.stroke(SK.seam, lineWidth: 1) }
                .shadow(color: .black.opacity(0.35), radius: 5, y: 3)
                .shadow(color: isFocused ? focusColor.opacity(0.24) : .clear, radius: isFocused ? 10 : 0, y: 0)
        }
        .overlay {
            shape
                .strokeBorder(focusColor.opacity(isFocused ? 0.52 : 0), lineWidth: 1.25)
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.16), value: isFocused)
    }

    /// A recess cut into a module.
    func skWell(radius: CGFloat = SK.wellRadius, fill: Color = SK.well) -> some View {
        background {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            shape
                .fill(fill.shadow(.inner(color: .black.opacity(0.7), radius: 3, y: 1.5)))
                .overlay {
                    // Light catches the lower lip of a recess, not the upper one.
                    shape.strokeBorder(
                        LinearGradient(colors: [.black.opacity(0.5), SK.highlight], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                }
        }
    }

    /// Glass over a dark display: waveform, readouts.
    func skScreen(radius: CGFloat = SK.wellRadius) -> some View {
        skWell(radius: radius, fill: SK.screen)
    }
}

/// The body every module sits on.
struct SKChassis: View {
    var body: some View {
        LinearGradient(colors: [SK.chassisTop, SK.chassis, SK.chassisBottom], startPoint: .top, endPoint: .bottom)
            .overlay {
                Image(nsImage: SKGrain.image)
                    .resizable(resizingMode: .tile)
                    .opacity(0.05)
                    .blendMode(.overlay)
            }
            .ignoresSafeArea()
    }
}

/// Fine powder-coat texture, generated once.
private enum SKGrain {
    static let image: NSImage = {
        let side = 128
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: side * side)
        for index in pixels.indices { pixels[index] = UInt8.random(in: 0...255, using: &generator) }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side,
                            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        return NSImage(cgImage: image, size: NSSize(width: side / 2, height: side / 2))
    }()
}

struct SKModuleHeader<Trailing: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(SK.moduleTitle)
                .foregroundStyle(SK.inkSecondary)
            Spacer(minLength: 0)
            trailing
        }
        .frame(height: SK.keyHeight)
    }
}

extension SKModuleHeader where Trailing == EmptyView {
    init(title: LocalizedStringKey) { self.init(title: title) { EmptyView() } }
}
