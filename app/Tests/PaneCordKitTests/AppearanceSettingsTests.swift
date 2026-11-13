import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@Test func appearanceDefaultsAndTolerantDecoding() throws {
    let defaults = AppearanceSettings()
    #expect(defaults.mode == .system && defaults.background == .system)
    #expect(defaults.accent == .system && defaults.density == .cozy)
    let decoded = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"mode":"future","background":"future","accent":"future","density":"future"}"#.utf8))
    #expect(decoded == defaults)
    let partial = try JSONDecoder().decode(AppearanceSettings.self, from: Data(#"{"accent":"purple"}"#.utf8))
    #expect(partial.accent == .purple && partial.background == .system)
}

@Test func appearancePersistenceAndSurfaceOverrides() throws {
    let suite = "PaneCord.AppearanceTests.\(UUID().uuidString)"
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    var settings = AppearanceSettings()
    settings.accent = .green
    settings.background = .opaque
    settings.save(to: store)
    #expect(AppearanceSettings.load(from: store) == settings)
    AppearanceSettings().save(to: store)
    #expect(AppearanceSettings.load(from: store) == AppearanceSettings())
    for level in [SurfaceLevel.sidebar, .panel, .content] {
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light, background: .opaque) == 1)
        #expect(level.veilOpacity(reduceTransparency: true, contrast: .standard, scheme: .dark) == 1)
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .increased, scheme: .light) >= level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light))
    }
}
