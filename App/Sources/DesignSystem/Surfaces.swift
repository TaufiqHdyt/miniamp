import SwiftUI

extension View {
    func elevation(_ level: Theme.Elevation) -> some View {
        shadow(color: .black.opacity(level.opacity), radius: level.radius, y: level.y)
    }

    func hoverAnimation(_ hovering: Bool) -> some View {
        modifier(HoverAnimation(hovering: hovering))
    }

    func panelSurface() -> some View {
        modifier(OutlinedSurface(radius: Theme.Radius.large, kind: .panel))
    }

    func fieldSurface(_ fill: Color = .clear, focused: Bool = false) -> some View {
        modifier(OutlinedSurface(radius: Theme.Radius.medium, kind: .field(fill, focused: focused)))
    }

    func interactiveSurface(hovered: Bool, selected: Bool = false, radius: CGFloat = Theme.Radius.medium) -> some View {
        modifier(InteractiveSurface(hovered: hovered, selected: selected, radius: radius))
    }
}

private struct OutlinedSurface: ViewModifier {
    enum Kind {
        case panel
        case field(Color, focused: Bool)
    }

    let radius: CGFloat
    let kind: Kind
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let fill: Color
        let focused: Bool
        switch kind {
        case .panel:
            fill = Theme.Palette.panel(contrast)
            focused = false
        case .field(let color, let hasFocus):
            fill = color
            focused = hasFocus
        }
        let shape = RoundedRectangle(cornerRadius: radius)
        return content.background(fill, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Color.accentColor : Theme.Palette.border(contrast),
                                   lineWidth: focused && contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct HoverAnimation: ViewModifier {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : Theme.Motion.hover, value: hovering)
    }
}

private struct InteractiveSurface: ViewModifier {
    let hovered: Bool
    let selected: Bool
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let fill = selected ? Theme.Palette.selection(contrast) : (hovered ? Theme.Palette.hover(contrast) : .clear)
        content.background(fill, in: RoundedRectangle(cornerRadius: radius))
    }
}
