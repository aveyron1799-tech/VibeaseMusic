import SwiftUI

/// Rotary control. Drag up or down, scroll, or double-click to reset; Shift is fine.
struct SKKnob: View {
    let title: String
    /// 0...1
    let value: Double
    let display: String
    var isBipolar = false
    var isEnabled = true
    var light: Color = SK.amber
    var diameter: CGFloat = 46
    let onChange: (Double) -> Void
    let onReset: () -> Void

    @State private var isTouched = false
    @State private var isHovered = false
    @State private var accumulated = 0.0

    private static let sweep = 270.0

    var body: some View {
        VStack(spacing: 5) {
            Text(title)
                .font(SK.label)
                .foregroundStyle(isEnabled ? SK.inkSecondary : SK.inkDisabled)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            dial
                .frame(width: diameter + 12, height: diameter + 8)
                .overlay {
                    SKDragSurface(
                        onBegin: {
                            accumulated = value
                            isTouched = true
                        },
                        onDrag: { delta in
                            accumulated += Double(delta.y + delta.x * 0.5) / (delta.isFine ? 1600 : 180)
                            accumulated = min(max(accumulated, 0), 1)
                            onChange(accumulated)
                        },
                        onEnd: { isTouched = false },
                        onDoubleClick: onReset,
                        onScroll: { step, fine in onChange(min(max(value + Double(step) / (fine ? 2400 : 300), 0), 1)) }
                    )
                }
                .onHover { isHovered = $0 }
            Text(display)
                .font(SK.readout)
                .foregroundStyle(!isEnabled ? SK.inkDisabled : isTouched ? light : SK.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .allowsHitTesting(isEnabled)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(display)
        .accessibilityAdjustableAction { direction in
            onChange(min(max(value + (direction == .increment ? 0.05 : -0.05), 0), 1))
        }
    }

    private var dial: some View {
        let clamped = min(max(value, 0), 1)
        let angle = Angle.degrees(-Self.sweep / 2 + Self.sweep * clamped)
        return ZStack {
            // The value ring sits in a groove around the cap.
            SKArc(from: 0, to: 1)
                .stroke(Color.white.opacity(0.08), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            if isEnabled {
                SKArc(from: isBipolar ? min(0.5, clamped) : 0, to: isBipolar ? max(0.5, clamped) : clamped)
                    .stroke(light.opacity(isTouched || isHovered ? 1 : 0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .shadow(color: light.opacity(isTouched ? 0.8 : 0.35), radius: isTouched ? 5 : 3)
            }
            cap(angle)
                .padding(7)
        }
        .frame(width: diameter + 8, height: diameter + 8)
    }

    private func cap(_ angle: Angle) -> some View {
        Circle()
            .fill(LinearGradient(colors: [Color(hex: 0x5A544E), Color(hex: 0x2B2825)], startPoint: .top, endPoint: .bottom))
            .overlay {
                Circle()
                    .fill(LinearGradient(colors: [Color(hex: 0x34302D), Color(hex: 0x413C37)], startPoint: .top, endPoint: .bottom))
                    .padding(3)
            }
            .overlay {
                Capsule()
                    .fill(isEnabled ? SK.ivory : SK.inkDisabled)
                    .frame(width: 2.5, height: diameter * 0.2)
                    .offset(y: -diameter * 0.25)
                    .rotationEffect(angle)
            }
            .overlay { Circle().stroke(.black.opacity(0.7), lineWidth: 1) }
            .shadow(color: .black.opacity(0.55), radius: 4, y: 3)
    }
}

/// Part of the 270 degree knob travel, 0...1 clockwise from lower left.
private struct SKArc: Shape {
    var from: Double
    var to: Double

    func path(in rect: CGRect) -> Path {
        Path { path in
            path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2 - 2,
                        startAngle: .degrees(135 + 270 * from), endAngle: .degrees(135 + 270 * to), clockwise: false)
        }
    }
}
