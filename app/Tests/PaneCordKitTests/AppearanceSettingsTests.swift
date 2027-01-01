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
    // The one the running app keeps is small, and as sharp as the Dock can show it.
    let dock = try #require(AppIcon.dockImage())
    #expect(dock.representations.map(\.pixelsWide) == [512])
    for level in [SurfaceLevel.sidebar, .panel, .content] {
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light, background: .opaque) == 1)
        #expect(level.veilOpacity(reduceTransparency: true, contrast: .standard, scheme: .dark) == 1)
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .increased, scheme: .light) >= level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .light))
    }
}

@Test func transparencyPreferenceScalesVeilsMonotonically() throws {
    #expect(AppearanceSettings().transparency == 0.5)
    let data = Data(#"{"transparency": 7}"#.utf8)
    #expect(try JSONDecoder().decode(AppearanceSettings.self, from: data).transparency == 1)
    for level in [SurfaceLevel.sidebar, .panel, .content] {
        func veil(_ t: Double) -> Double { level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .dark, transparency: t) }
        // The default keeps the standard look; 0 is opaque; more transparency never thickens the veil.
        #expect(veil(0.5) == level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .dark))
        #expect(veil(0) == 1)
        let steps = stride(from: 0.0, through: 1.0, by: 0.05).map(veil)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0 >= $1 })
        #expect(steps.allSatisfy { (0...1).contains($0) })
        // Increase Contrast ignores the preference.
        #expect(level.veilOpacity(reduceTransparency: false, contrast: .increased, scheme: .dark, transparency: 1)
                == level.veilOpacity(reduceTransparency: false, contrast: .increased, scheme: .dark))
    }
}

@Test func darkWindowIsNearBlackButStillTranslucent() {
    func veil(_ level: SurfaceLevel, themed: Bool = false) -> Double {
        level.veilOpacity(reduceTransparency: false, contrast: .standard, scheme: .dark, themed: themed)
    }
    // The sidebar shows the most wallpaper, the chat the least, and neither hides it.
    #expect(veil(.sidebar) > 0)
    #expect(veil(.sidebar) < veil(.content))
    #expect(veil(.content) < 0.9)
    // Themes bring their own surface colours and keep the sidebar unveiled.
    #expect(veil(.sidebar, themed: true) == 0)
}
