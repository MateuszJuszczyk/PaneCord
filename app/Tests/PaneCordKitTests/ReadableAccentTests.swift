import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct ReadableAccentTests {
    private func luminance(_ color: Color, _ appearance: NSAppearance.Name) throws -> Double {
        var rgb: UInt32?
        try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance { rgb = AccentChoice.rgb(from: color) }
        let value = try #require(rgb)
        return try #require(ThemePalette.luminance(value))
    }

    /// Teal on white was 1.5:1, so links, mentions and buttons could hardly be read in light mode.
    @Test(arguments: [UInt32(0x5EEAD4), 0xFFE066, 0xFFFFFF, 0x3B82F6, 0x000000])
    func anAccentIsReadableInLightModeAndUnchangedInDarkMode(rgb: UInt32) throws {
        let accent = AccentChoice.custom(rgb)
        #expect(1.05 / (try luminance(accent.color, .aqua) + 0.05) >= 4.5)
        let picked = try #require(ThemePalette.luminance(rgb))
        #expect(abs(try luminance(accent.color, .darkAqua) - picked) < 0.005)
        // The colour well must not hand the darker colour back as the choice.
        for scheme in [ColorScheme.light, .dark] {
            #expect(AccentChoice.rgb(from: accent.picked(palette: nil, scheme: scheme)) == rgb)
        }
        // What stands on it can be read too.
        for mode in [NSAppearance.Name.aqua, .darkAqua] {
            let pair = [try luminance(accent.color, mode), try luminance(accent.contrastingForeground, mode)].sorted()
            #expect((pair[1] + 0.05) / (pair[0] + 0.05) >= 3)
        }
    }
}
