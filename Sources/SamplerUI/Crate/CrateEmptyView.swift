import SwiftUI

/// Dignified empty record bin matching the warm matte graphite aesthetic:
/// one calm visual, one concise sentence, one primary action.
struct CrateEmptyView: View {
    let isFiltered: Bool
    let onPrimaryAction: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            emptyBinGraphic
                .frame(width: 240, height: 150)
                .accessibilityHidden(true)

            Text(isFiltered ? "没有符合当前筛选条件的采样" : "唱片箱还是空的，去工作台切下第一段采样")
                .font(SK.body)
                .foregroundStyle(SK.inkSecondary)

            Button(isFiltered ? "清除筛选" : "前往工作台", action: onPrimaryAction)
                .buttonStyle(.skKey(light: SK.amber, padding: 14))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyBinGraphic: some View {
        Canvas { context, size in
            let cx = size.width * 0.5
            let topW = size.width * 0.56
            let botW = size.width * 0.84
            let topY: CGFloat = 24
            let botY = size.height - 16

            // Recessed perspective bin trough walls.
            var trough = Path()
            trough.move(to: CGPoint(x: floor(cx - botW * 0.5), y: botY))
            trough.addLine(to: CGPoint(x: floor(cx - topW * 0.5), y: topY))
            trough.addLine(to: CGPoint(x: floor(cx + topW * 0.5), y: topY))
            trough.addLine(to: CGPoint(x: floor(cx + botW * 0.5), y: botY))
            trough.closeSubpath()

            context.fill(trough, with: .linearGradient(
                Gradient(colors: [Color(hex: 0x221F1D), Color(hex: 0x131110)]),
                startPoint: CGPoint(x: cx, y: topY),
                endPoint: CGPoint(x: cx, y: botY)
            ))
            context.stroke(trough, with: .color(Color.white.opacity(0.11)), lineWidth: 1)

            // Subtle floor guide ribs showing empty record slots (1 px integer-aligned fills).
            for slot in 1...4 {
                let frac = CGFloat(slot) / 5.0
                let y = floor(topY + (botY - topY) * frac)
                let halfW = (topW + (botW - topW) * frac) * 0.44
                let x0 = floor(cx - halfW)
                let x1 = ceil(cx + halfW)
                context.fill(
                    Path(CGRect(x: x0, y: y, width: max(x1 - x0, 1), height: 1)),
                    with: .color(Color.white.opacity(0.075))
                )
            }

            // Single matte divider card standing ready in the empty bin.
            let divW = topW * 0.82
            let divH: CGFloat = 54
            let divRect = CGRect(x: floor(cx - divW * 0.5), y: floor(topY + 14), width: floor(divW), height: divH)
            let divPath = RoundedRectangle(cornerRadius: 3, style: .continuous).path(in: divRect)
            context.fill(divPath, with: .color(Color(hex: 0x2D2A27)))
            context.stroke(divPath, with: .color(Color.white.opacity(0.15)), lineWidth: 1)

            let tabRect = CGRect(x: divRect.minX + 12, y: divRect.minY - 12, width: 46, height: 13)
            let tabPath = RoundedRectangle(cornerRadius: 2.5, style: .continuous).path(in: tabRect)
            context.fill(tabPath, with: .color(Color(hex: 0x4A4540)))
            context.stroke(tabPath, with: .color(Color.white.opacity(0.16)), lineWidth: 1)
        }
    }
}
