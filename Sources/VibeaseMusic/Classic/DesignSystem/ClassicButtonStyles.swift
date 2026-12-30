// Classic theme: the original interface, kept intact alongside Washi.
import SwiftUI

/// Cards that scale up on hover, scale down on press, with a soft shadow.
struct ClassicInteractiveCardStyle: ButtonStyle {
    var showShadow = true
    var hoverScale: CGFloat = 1.02
    var pressScale: CGFloat = 0.98
    var externalHover: Bool? = nil

    func makeBody(configuration: Configuration) -> some View {
        BodyView(
            configuration: configuration,
            showShadow: showShadow,
            hoverScale: hoverScale,
            pressScale: pressScale,
            externalHover: externalHover
        )
    }

    private struct BodyView: View {
        let configuration: Configuration
        let showShadow: Bool
        let hoverScale: CGFloat
        let pressScale: CGFloat
        let externalHover: Bool?
        @State private var isSelfHovering = false

        private var isHovering: Bool { externalHover ?? isSelfHovering }

        var body: some View {
            let styled = configuration.label
                .scaleEffect(configuration.isPressed ? pressScale : (isHovering ? hoverScale : 1.0))
                .shadow(
                    color: showShadow && isHovering ? .black.opacity(0.15) : .clear,
                    radius: isHovering ? 12 : 0,
                    x: 0,
                    y: isHovering ? 4 : 0
                )
                .animation(ClassicAnimation.spring, value: configuration.isPressed)
                .animation(ClassicAnimation.spring, value: isHovering)

            if externalHover == nil {
                styled.onSettledHover { isSelfHovering = $0 }
            } else {
                styled
            }
        }
    }
}

/// List rows with a hover background highlight.
struct ClassicInteractiveRowStyle: ButtonStyle {
    var cornerRadius: CGFloat = ClassicTheme.Radius.standard
    var hoverColor: Color = .primary.opacity(0.06)

    func makeBody(configuration: Configuration) -> some View {
        BodyView(configuration: configuration, cornerRadius: cornerRadius, hoverColor: hoverColor)
    }

    private struct BodyView: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let hoverColor: Color
        @State private var isHovering = false

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(isHovering || configuration.isPressed ? hoverColor : .clear)
                )
                .opacity(configuration.isPressed ? 0.8 : 1.0)
                .animation(ClassicAnimation.quick, value: configuration.isPressed)
                .animation(ClassicAnimation.quick, value: isHovering)
                .onSettledHover { isHovering = $0 }
        }
    }
}

/// Subtle press feedback for icon buttons.
struct ClassicPressableButtonStyle: ButtonStyle {
    var pressScale: CGFloat = 0.9

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? pressScale : 1.0)
            .opacity(configuration.isPressed ? 0.7 : 1.0)
            .animation(ClassicAnimation.quick, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ClassicInteractiveCardStyle {
    static var classicInteractiveCard: ClassicInteractiveCardStyle { ClassicInteractiveCardStyle() }
    static func classicInteractiveCard(isHovering: Bool) -> ClassicInteractiveCardStyle {
        ClassicInteractiveCardStyle(externalHover: isHovering)
    }
}

extension ButtonStyle where Self == ClassicInteractiveRowStyle {
    static var classicInteractiveRow: ClassicInteractiveRowStyle { ClassicInteractiveRowStyle() }
}

extension ButtonStyle where Self == ClassicPressableButtonStyle {
    static var classicPressable: ClassicPressableButtonStyle { ClassicPressableButtonStyle() }
}

extension ButtonStyle where Self == LiquidGlassChipButtonStyle {
    static func classicChip(isSelected: Bool) -> LiquidGlassChipButtonStyle {
        LiquidGlassChipButtonStyle(isSelected: isSelected)
    }
}
