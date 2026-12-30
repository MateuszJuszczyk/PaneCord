import SwiftUI

private struct CommunityThemePaletteKey: EnvironmentKey {
    static let defaultValue: ThemePalette? = nil
}

extension EnvironmentValues {
    var communityThemePalette: ThemePalette? {
        get { self[CommunityThemePaletteKey.self] }
        set { self[CommunityThemePaletteKey.self] = newValue }
    }
}

extension CommunityTheme {
    func palette(for scheme: ColorScheme, contrast: ColorSchemeContrast) -> ThemePalette? {
        guard contrast != .increased else { return nil }
        return scheme == .dark ? dark : light
    }
}

extension ThemePalette {
    func windowColor(for scheme: ColorScheme, background: BackgroundStyle, reduceTransparency: Bool) -> Color? {
        Self.surface(base, for: scheme)?.opacity(reduceTransparency || background == .opaque ? 1 : 0.52)
    }

    /// Keep the native labels legible against community surfaces in the current appearance.
    static func surface(_ rgb: UInt32?, for scheme: ColorScheme) -> Color? {
        guard let rgb, let luminance = luminance(rgb) else { return nil }
        guard scheme == .dark ? luminance <= 0.10 : luminance >= 0.72 else { return nil }
        return Color(rgb: rgb)
    }

    func tint(for scheme: ColorScheme) -> Color? {
        guard let accent, let luminance = Self.luminance(accent) else { return nil }
        guard scheme == .dark ? luminance >= 0.26 : luminance <= 0.26 else { return nil }
        return Color(rgb: accent)
    }

    static func luminance(_ rgb: UInt32) -> Double? {
        guard rgb <= 0xFF_FF_FF else { return nil }
        func linearComponent(_ shift: Int) -> Double {
            let component = Double((rgb >> shift) & 0xFF) / 255
            return component <= 0.04045 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearComponent(16) + 0.7152 * linearComponent(8) + 0.0722 * linearComponent(0)
    }
}

/// A custom theme's text colours, already checked for legibility in the current appearance.
struct ThemeTextColors: Equatable {
    var primary: UInt32?
    var muted: UInt32?

    init?(_ palette: ThemePalette?) {
        guard let palette, palette.text != nil || palette.muted != nil else { return nil }
        primary = palette.text
        muted = palette.muted
    }
}

extension ThemePalette {
    /// Whether text of this colour stays readable on the surfaces the appearance allows.
    static func readable(_ rgb: UInt32?, muted: Bool, for scheme: ColorScheme) -> Color? {
        guard let rgb, let luminance = luminance(rgb) else { return nil }
        let ok = scheme == .dark ? luminance >= (muted ? 0.16 : 0.45) : luminance <= (muted ? 0.30 : 0.18)
        return ok ? Color(rgb: rgb) : nil
    }
}

private struct ThemedText: ViewModifier {
    var colors: ThemeTextColors?
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let primary = ThemePalette.readable(colors?.primary, muted: false, for: scheme)
        let muted = ThemePalette.readable(colors?.muted, muted: true, for: scheme)
        // Hierarchical styles keep `.secondary` descendants on the theme's muted colour.
        content.foregroundStyle(primary ?? Color.primary, muted ?? Color.secondary)
    }
}

extension View {
    func themedText(_ colors: ThemeTextColors?) -> some View { modifier(ThemedText(colors: colors)) }
}

extension AccentChoice {
    func tint(palette: ThemePalette?, scheme: ColorScheme) -> Color {
        switch self {
        case .monochrome:
            palette?.tint(for: scheme) ?? Self.monochromeTint(for: scheme)
        case .custom(let rgb):
            Self.readable(rgb & 0xFF_FF_FF)
        }
    }

    /// The colour as it was picked, for the colour well. In light mode `tint` can be darker, and
    /// the well would hand that back as the new choice.
    func picked(palette: ThemePalette?, scheme: ColorScheme) -> Color {
        if case .custom(let rgb) = self { Color(rgb: rgb & 0xFF_FF_FF) } else { tint(palette: palette, scheme: scheme) }
    }
}
