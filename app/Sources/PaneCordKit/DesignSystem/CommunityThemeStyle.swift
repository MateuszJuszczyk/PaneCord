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

extension AccentChoice {
    func tint(palette: ThemePalette?, scheme: ColorScheme) -> Color {
        switch self {
        case .monochrome:
            palette?.tint(for: scheme) ?? Self.monochromeTint(for: scheme)
        case .custom(let rgb):
            Color(rgb: rgb & 0xFF_FF_FF)
        }
    }
}
