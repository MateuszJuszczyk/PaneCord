import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

struct CommunityThemeTests {
    @Test func bundledPalettesHaveUniqueSlugIDsAndNames() {
        let themes = CommunityThemeCatalog.bundledThemes
        #expect((6...8).contains(themes.count))
        #expect(Set(themes.map(\.id)).count == themes.count)
        #expect(Set(themes.map(\.name)).count == themes.count)
        for theme in themes {
            #expect(ThemePackage.slug(theme.id) == theme.id)
            #expect(!theme.name.isEmpty)
            #expect(theme.light != nil || theme.dark != nil)
        }
    }

    @Test func everyBundledPaletteAppliesAndStaysLegible() {
        for theme in CommunityThemeCatalog.bundledThemes {
            for (scheme, palette) in [(ColorScheme.light, theme.light), (ColorScheme.dark, theme.dark)] {
                #expect(theme.palette(for: scheme, contrast: .standard) == palette)
                #expect(theme.palette(for: scheme, contrast: .increased) == nil)
                guard let palette else { continue }
                #expect(!palette.isEmpty)
                for surface in [palette.base, palette.sidebar, palette.chat, palette.raised] {
                    if let surface {
                        #expect(ThemePalette.surface(surface, for: scheme) != nil)
                    }
                }
                if palette.accent != nil {
                    #expect(palette.tint(for: scheme) != nil)
                }
            }
        }
    }

    @Test func bundledPalettesRoundTripThroughThemePackageWithNewExtension() throws {
        #expect(ThemePackage.fileExtension == "panecord-theme")
        for theme in CommunityThemeCatalog.bundledThemes {
            let decoded = try ThemePackage.decode(ThemePackage.encode(theme))
            #expect(decoded == theme)
        }
    }

    @Test func localSnapshotSurvivesReloadAndCanBeClearedIndependently() throws {
        let theme = CommunityTheme(
            id: "test-colors", name: "Test Colors",
            light: ThemePalette(colors: ["chat": "#F2F4FA"]),
            dark: ThemePalette(colors: ["chat": "#161A28", "accent": "#8FA8FF", "raised": "#001122"]))
        let suite = "PaneCord.CommunityThemeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var original = AppearanceSettings()
        original.mode = .dark
        original.background = .opaque
        original.accent = .custom(0x34_C7_59)
        original.density = .compact
        var themed = original
        themed.communityTheme = theme
        themed.save(to: defaults)

        var restored = AppearanceSettings.load(from: defaults)
        #expect(restored == themed)
        #expect(restored.communityTheme?.palette(for: .light, contrast: .standard)?.chat == 0xF2_F4_FA)
        #expect(restored.communityTheme?.palette(for: .dark, contrast: .standard)?.chat == 0x16_1A_28)
        #expect(restored.communityTheme?.palette(for: .dark, contrast: .increased) == nil)
        #expect(AccentChoice.custom(0x34_C7_59).tint(palette: theme.dark, scheme: .dark) == AccentChoice.custom(0x34_C7_59).color)
        #expect(ThemePalette.surface(0x20_24_38, for: .light) == nil)
        #expect(ThemePalette.surface(0xF5_F7_FF, for: .dark) == nil)
        #expect(ThemePalette.surface(0x20_24_38, for: .dark) != nil)
        #expect(ThemePalette.surface(0xF5_F7_FF, for: .light) != nil)

        restored.communityTheme = nil
        restored.save(to: defaults)
        #expect(AppearanceSettings.load(from: defaults) == original)
    }
}
