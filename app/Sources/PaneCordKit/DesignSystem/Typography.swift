import Observation
import SwiftUI

/// The type and shape choices a theme or an imported font can change. Row heights depend on
/// it, so it is part of the timeline's layout key.
struct TypographyStyle: Hashable, Sendable {
    /// PostScript names of imported faces; nil keeps San Francisco.
    var textFont: String?
    var codeFont: String?
    /// Multiplies the built-in message sizes.
    var scale: Double = 1
    /// The theme's widget radius; nil keeps each surface's own corner.
    var radius: Double?

    func text(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        guard let textFont else { return .system(size: size * scale, weight: weight) }
        return .custom(textFont, fixedSize: size * scale).weight(weight)
    }

    /// A system label style, unless an imported text font replaces it.
    func label(_ system: Font, size: CGFloat, weight: Font.Weight) -> Font {
        textFont == nil ? system : text(size: size, weight: weight)
    }

    func code(size: CGFloat) -> Font {
        guard let codeFont else { return .system(size: size * scale, design: .monospaced) }
        return .custom(codeFont, fixedSize: size * scale)
    }

    /// `base` scaled by how far the theme's radius is from the standard 8 points.
    func cornerRadius(_ base: CGFloat) -> CGFloat {
        radius.map { base * CGFloat($0) / 8 } ?? base
    }
}

@MainActor @Observable
final class Typography {
    static let shared = Typography()
    var style = TypographyStyle()

    /// Theme packages give the body size in points; 15 is their default.
    func apply(theme: CommunityTheme?) {
        style.scale = theme?.bodySize.map { min(28, max(10, $0)) / 15 } ?? 1
        style.radius = theme?.radius.map { min(24, max(0, $0)) }
    }
}
