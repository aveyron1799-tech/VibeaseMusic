import SwiftUI

/// A physical key. Active keys illuminate with a warm backlit keycap glow and crisp rim.
struct SKKeyStyle: ButtonStyle {
    var isOn = false
    var light: Color = SK.ivory
    var height: CGFloat = SK.keyHeight
    var horizontalPadding: CGFloat = 10

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isDown = configuration.isPressed
        let lit = isOn && isEnabled
        let shape = RoundedRectangle(cornerRadius: SK.keyRadius, style: .continuous)
        configuration.label
            .font(lit ? .system(size: 11, weight: .semibold) : SK.label)
            .foregroundStyle(!isEnabled ? SK.inkDisabled : lit ? Color.white : SK.ink.opacity(0.86))
            .shadow(color: lit ? light.opacity(0.55) : .clear, radius: 4)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background {
                ZStack {
                    shape
                        .fill(LinearGradient(
                            colors: isDown ? [SK.panelBottom, SK.panelBottom]
                                : lit ? [SK.panelTop, SK.panelBottom]
                                : [SK.keyTop, SK.keyBottom],
                            startPoint: .top, endPoint: .bottom
                        ))
                    if lit {
                        shape
                            .fill(LinearGradient(
                                colors: [light.opacity(0.32), light.opacity(0.16)],
                                startPoint: .top, endPoint: .bottom
                            ))
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        lit
                            ? LinearGradient(colors: [light.opacity(0.92), light.opacity(0.55)],
                                             startPoint: .top, endPoint: .bottom)
                            : LinearGradient(colors: [isDown ? .black.opacity(0.4) : .white.opacity(0.13), .clear],
                                             startPoint: .top, endPoint: .bottom),
                        lineWidth: lit ? 1.15 : 1
                    )
                }
                .overlay { shape.stroke(SK.seam, lineWidth: 1) }
                .shadow(color: lit ? light.opacity(0.28) : .black.opacity(isDown ? 0 : 0.4),
                        radius: lit ? 5 : 1.5, y: lit ? 0 : 1.5)
            }
            .offset(y: isDown ? 1 : 0)
            .animation(isDown ? nil : SK.release, value: isDown)
            .contentShape(shape)
    }
}

extension ButtonStyle where Self == SKKeyStyle {
    static func skKey(isOn: Bool = false, light: Color = SK.ivory, height: CGFloat = SK.keyHeight,
                      padding: CGFloat = 10) -> SKKeyStyle {
        SKKeyStyle(isOn: isOn, light: light, height: height, horizontalPadding: padding)
    }
}

/// Square key with a symbol. `help` doubles as the accessibility label.
struct SKIconKey: View {
    let systemName: String
    let help: LocalizedStringKey
    var isOn = false
    var light: Color = SK.ivory
    var size: CGFloat = 12
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .frame(width: 16)
        }
        .buttonStyle(.skKey(isOn: isOn, light: light, padding: 6))
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Mutually exclusive keys sharing one well.
struct SKSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    var light: Color = SK.ivory
    var horizontalPadding: CGFloat = 10
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isOn = option == selection
                let shape = RoundedRectangle(cornerRadius: SK.keyRadius - 1, style: .continuous)
                Button { selection = option } label: {
                    Text(title(option))
                        .font(isOn ? .system(size: 11, weight: .semibold) : SK.label)
                        .foregroundStyle(isOn ? Color.white : SK.inkSecondary)
                        .shadow(color: isOn ? light.opacity(0.45) : .clear, radius: 3)
                        .padding(.horizontal, horizontalPadding)
                        .frame(height: SK.keyHeight - 4)
                        .background {
                            if isOn {
                                ZStack {
                                    shape.fill(LinearGradient(colors: [SK.keyTop, SK.keyBottom], startPoint: .top, endPoint: .bottom))
                                    shape.fill(LinearGradient(colors: [light.opacity(0.28), light.opacity(0.14)], startPoint: .top, endPoint: .bottom))
                                }
                                .overlay {
                                    shape.strokeBorder(light.opacity(0.76), lineWidth: 1)
                                }
                                .shadow(color: light.opacity(0.20), radius: 3.5, y: 0)
                                .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .skWell(radius: SK.keyRadius + 1)
        .fixedSize()
        // A label set by the caller names the group; without this it replaces every key's own.
        .accessibilityElement(children: .contain)
    }
}

/// A number on a display. Drag vertically or scroll to change, double-click to type.
struct SKReadout: View {
    let value: Double
    let range: ClosedRange<Double>
    /// Value change per point dragged.
    var speed: Double = 0.25
    /// Optional value change per scroll wheel step (defaults to `speed`).
    var scrollStep: Double? = nil
    var font: Font = SK.readoutLarge
    var foregroundColor: Color = SK.ivory
    var width: CGFloat = 76
    let accessibilityLabel: LocalizedStringKey
    let format: (Double) -> String
    let onChange: (Double) -> Void

    @State private var accumulated = 0.0
    @State private var isTyping = false
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack {
            if isTyping {
                TextField("", text: $text)
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.center)
                    .focused($isFocused)
                    .onSubmit(commit)
                    .onExitCommand { isTyping = false }
                    .onChange(of: isFocused) { _, focused in if !focused, isTyping { commit() } }
            } else {
                Text(format(value))
                    .overlay {
                        SKDragSurface(
                            cursor: .resizeUpDown,
                            onBegin: { accumulated = value },
                            onDrag: { delta in
                                accumulated += Double(delta.y) * speed * (delta.isFine ? 0.1 : 1)
                                accumulated = min(max(accumulated, range.lowerBound), range.upperBound)
                                onChange(accumulated)
                            },
                            onDoubleClick: {
                                text = format(value)
                                isTyping = true
                                isFocused = true
                            },
                            onScroll: { step, fine in
                                let stepSize = scrollStep ?? speed
                                onChange(min(max(value + Double(step) * stepSize * (fine ? 0.1 : 1), range.lowerBound), range.upperBound))
                            }
                        )
                        .padding(-6)
                    }
            }
        }
        .font(font)
        .foregroundStyle(foregroundColor)
        .frame(width: width)
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            let stepSize = scrollStep ?? (speed * 4)
            onChange(min(max(value + (direction == .increment ? 1 : -1) * stepSize, range.lowerBound), range.upperBound))
        }
    }

    private func commit() {
        isTyping = false
        // The formatted text may carry a unit or a placeholder around what was typed.
        if let match = text.firstMatch(of: #/[+-]?\d+(?:\.\d+)?/#), let typed = Double(match.output) {
            onChange(min(max(typed, range.lowerBound), range.upperBound))
        }
    }
}

struct SKLamp: View {
    var isOn: Bool
    var color: Color = SK.accent

    var body: some View {
        Circle()
            .fill(isOn ? color : SK.screen)
            .frame(width: 6.5, height: 6.5)
            .overlay {
                if isOn {
                    Circle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 2.5, height: 2.5)
                        .offset(x: -0.7, y: -0.7)
                }
            }
            .overlay { Circle().stroke(isOn ? color.opacity(0.9) : .white.opacity(0.14), lineWidth: 0.6) }
            .shadow(color: isOn ? color.opacity(0.9) : .clear, radius: 4.5)
            .accessibilityHidden(true)
    }
}
