import Foundation

/// PaneCord's own palettes, bundled with the app. No network fetch is involved:
/// applying one stores the palette snapshot in `AppearanceSettings`.
enum CommunityThemeCatalog {
    static let bundledThemes: [CommunityTheme] = [
        CommunityTheme(id: "midnight", name: "Midnight",
                       light: palette(["base": "#EDEFF6", "sidebar": "#DDE1EE", "chat": "#F2F4FA",
                                       "raised": "#FFFFFF", "accent": "#3B4ED8"]),
                       dark: palette(["base": "#11141F", "sidebar": "#0D1019", "chat": "#161A28",
                                      "raised": "#1E2436", "accent": "#8FA8FF"])),
        CommunityTheme(id: "forest", name: "Forest",
                       light: palette(["base": "#E9F3EA", "sidebar": "#D8E8D9", "chat": "#F2F8F1",
                                       "raised": "#FFFFFF", "accent": "#1E7A3C"]),
                       dark: palette(["base": "#0F1F16", "sidebar": "#0B1811", "chat": "#14271B",
                                      "raised": "#1C3526", "accent": "#7BD88F"])),
        CommunityTheme(id: "ocean", name: "Ocean",
                       light: palette(["base": "#E6F2F7", "sidebar": "#D3E7EF", "chat": "#F0F8FB",
                                       "raised": "#FFFFFF", "accent": "#0B6E99"]),
                       dark: palette(["base": "#0B1E2A", "sidebar": "#08161F", "chat": "#102A3A",
                                      "raised": "#17384E", "accent": "#6EC6E8"])),
        CommunityTheme(id: "rose", name: "Rose",
                       light: palette(["base": "#FBEFF3", "sidebar": "#F4DCE5", "chat": "#FFF5F8",
                                       "raised": "#FFFFFF", "accent": "#B03060"]),
                       dark: palette(["base": "#24121E", "sidebar": "#1B0E17", "chat": "#301826",
                                      "raised": "#3E2032", "accent": "#F59AB8"]),
                       radius: 12),
        CommunityTheme(id: "latte", name: "Latte",
                       light: palette(["base": "#F3EAD9", "sidebar": "#EFE3CB", "chat": "#FAF4E8",
                                       "raised": "#FFFFFF", "accent": "#8A5A2B"]),
                       dark: nil),
        CommunityTheme(id: "graphite", name: "Graphite",
                       light: nil,
                       dark: palette(["base": "#17181A", "sidebar": "#121315", "chat": "#1E2023",
                                      "raised": "#2A2C30", "accent": "#C8CDD4"])),
        CommunityTheme(id: "sand", name: "Sand",
                       light: palette(["base": "#F1E6D0", "sidebar": "#F0E2C4", "chat": "#F8F1DF",
                                       "raised": "#FFFFFF", "accent": "#96650F"]),
                       dark: nil,
                       bodySize: 16),
    ]

    private static func palette(_ colors: [String: String]) -> ThemePalette {
        ThemePalette(colors: colors)
    }
}
