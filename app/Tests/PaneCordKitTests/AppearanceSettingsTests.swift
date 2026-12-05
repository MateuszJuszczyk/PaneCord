import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@Test func appearanceDefaultsAndTolerantDecoding() throws {
    let defaults = AppearanceSettings()
    #expect(defaults.mode == .system && defaults.background == .system)
    #expect(defaults.accent == .monochrome && defaults.density == .cozy)
    let decoded = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"mode":"future","background":"future","accent":"future","density":"future"}"#.utf8))
    #expect(decoded == defaults)
    let legacySystem = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"accent":"system"}"#.utf8))
    #expect(legacySystem.accent == .monochrome)
    let partial = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"accent":"purple"}"#.utf8))
    #expect(partial.accent == .custom(0xAF_52_DE) && partial.background == .system)
    let custom = try JSONDecoder().decode(AppearanceSettings.self, from: Data(##"{"accent":"#12AB34"}"##.utf8))
    #expect(custom.accent == .custom(0x12_AB_34))
}

@Test func appearancePersistenceAndSurfaceOverrides() throws {
    let suite = "PaneCord.AppearanceTests.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    var settings = AppearanceSettings()
    settings.accent = .custom(0x34_C7_59)
    settings.background = .opaque
    settings.save(to: store)
    #expect(AppearanceSettings.load(from: store) == settings)
    AppearanceSettings().save(to: store)
    #expect(AppearanceSettings.load(from: store) == AppearanceSettings())
    #expect(AppIcon.image() != nil)
    for level in [SurfaceLevel.sidebar, .panel, .content] {
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light, background: .opaque) == 1)
        #expect(level.veilOpacity(reduceTransparency: true, contrast: .standard, scheme: .dark) == 1)
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .increased, scheme: .light) >= level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light))
    }
}
