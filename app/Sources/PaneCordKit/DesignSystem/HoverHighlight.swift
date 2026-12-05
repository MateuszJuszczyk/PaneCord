import SwiftUI

/// Subtle native hover and selection fill for plain-styled rows and picker cells.
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = LayoutMetrics.rowRadius
    var isSelected: Bool = false
    var selectedFill: Color? = nil
    var onHoverChange: ((Bool) -> Void)? = nil
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(fill)
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { active in
                hovering = active
                onHoverChange?(active)
            }
    }

    private var fill: Color {
        if isSelected { return selectedFill ?? .primary.opacity(0.10) }
        return (hovering && isEnabled) ? .primary.opacity(0.06) : .clear
    }
}

extension View {
    func hoverHighlight(
        cornerRadius: CGFloat = LayoutMetrics.rowRadius,
        isSelected: Bool = false,
        selectedFill: Color? = nil,
        onHoverChange: ((Bool) -> Void)? = nil
    ) -> some View {
        modifier(HoverHighlight(
            cornerRadius: cornerRadius,
            isSelected: isSelected,
            selectedFill: selectedFill,
            onHoverChange: onHoverChange
        ))
    }
}
