import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

struct CommunityThemeTests {
    private let commit = String(repeating: "a", count: 40)
    private let manifest: [String: Any] = [
        "api_version": 1, "id": "test-colors", "kind": "theme", "version": "1.0.0",
        "name": "Test Colors", "author": "Contributor", "license": "MIT", "source": "https://github.com/ViceVerse-cz/Serein",
    ]

    @Test func catalogAcceptsOnlyBoundedThemePackagesFromPinnedRepositoryPaths() throws {
        let body = try package()
        let valid = entry(for: body)
        let plugin = entry(for: body, manifest: manifest.merging(["kind": "plugin"]) { _, rhs in rhs })
        let capability = entry(for: body, manifest: manifest.merging(["capabilities": ["timeline"]]) { _, rhs in rhs })
        let invalidReleases = [
            "https://example.com/ViceVerse-cz/Serein/\(commit)/extensions/themes/test.serein-extension",
            "https://raw.githubusercontent.com/ViceVerse-cz/Serein/main/extensions/themes/test.serein-extension",
            "https://raw.githubusercontent.com/ViceVerse-cz/Serein/\(commit)/extensions/plugins/test.serein-extension",
            "https://raw.githubusercontent.com/ViceVerse-cz/Serein/\(commit)/extensions/themes/test.serein-extension?other=1",
        ].map { entry(for: body, overrides: ["release_url": $0]) }
        let oversized = entry(for: body, overrides: ["download_bytes": 1_000_000])
        let noDigest = entry(for: body, overrides: ["sha256": "abc"])
        let rejected = try CommunityThemeCatalog.entries(from: catalog([plugin, capability, oversized, noDigest] + invalidReleases))
        #expect(rejected.isEmpty)
        let entries = try CommunityThemeCatalog.entries(from: catalog([valid, valid]))
        #expect(entries.map(\.id) == ["test-colors"])
    }

    @Test func verificationRequiresBothExactBytesAndMatchingThemeManifest() throws {
        let body = try package()
        let valid = try readEntry(entry(for: body))
        let theme = try CommunityThemeCatalog.theme(from: body, entry: valid)
        #expect(theme.light?.chat == 0xF5_F7_FF)
        #expect(theme.dark?.accent == 0xA8_B8_FF)
        #expect(theme.dark?.raised == nil)

        var tampered = body
        tampered[tampered.startIndex] ^= 1
        #expect(throws: CommunityThemeCatalog.Failure.invalidPackage) {
            try CommunityThemeCatalog.theme(from: tampered, entry: valid)
        }
        #expect(throws: CommunityThemeCatalog.Failure.invalidPackage) {
            try CommunityThemeCatalog.theme(from: body + Data([32]), entry: valid)
        }
        let mismatched = try package(overrides: ["manifest": manifest.merging(["version": "2.0.0"]) { _, rhs in rhs }])
        #expect(throws: CommunityThemeCatalog.Failure.invalidPackage) {
            try CommunityThemeCatalog.theme(from: mismatched, entry: readEntry(entry(for: mismatched)))
        }
        let executable = try package(overrides: ["wasm": [0, 97, 115, 109]])
        #expect(throws: CommunityThemeCatalog.Failure.invalidPackage) {
            try CommunityThemeCatalog.theme(from: executable, entry: readEntry(entry(for: executable)))
        }
    }

    @Test func localSnapshotSurvivesReloadAndCanBeClearedIndependently() throws {
        let body = try package()
        let theme = try CommunityThemeCatalog.theme(from: body, entry: readEntry(entry(for: body)))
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
        #expect(restored.communityTheme?.palette(for: .light, contrast: .standard)?.chat == 0xF5_F7_FF)
        #expect(restored.communityTheme?.palette(for: .dark, contrast: .standard)?.chat == 0x20_24_38)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PANECORD_NETWORK_TESTS"] == "1"))
    func liveCatalogDownloadsAndVerifiesMidnightAndForest() async throws {
        let entries = try await CommunityThemeCatalog.browse()
        let midnight = try #require(entries.first { $0.id == "serein-midnight" })
        let forest = try #require(entries.first { $0.id == "serein-forest" })
        #expect(!entries.contains { $0.id == "custom-rpc" || $0.id == "forest-piano" })
        async let midnightTheme = CommunityThemeCatalog.preview(midnight)
        async let forestTheme = CommunityThemeCatalog.preview(forest)
        for theme in try await [midnightTheme, forestTheme] {
            #expect(theme.light != nil)
            #expect(theme.dark != nil)
            #expect(theme.light?.chat != theme.dark?.chat)
        }
    }

    private func package(overrides: [String: Any] = [:]) throws -> Data {
        let value: [String: Any] = [
            "manifest": manifest,
            "theme": [
                "light": ["colors": ["chat": "#F5F7FF"]],
                "dark": ["colors": ["chat": "#202438", "accent": "#A8B8FFFF", "raised": "#00112255"]],
            ],
        ]
        return try JSONSerialization.data(withJSONObject: value.merging(overrides) { _, rhs in rhs })
    }

    private func entry(for data: Data, manifest: [String: Any]? = nil, overrides: [String: Any] = [:]) -> [String: Any] {
        let value: [String: Any] = [
            "manifest": manifest ?? self.manifest,
            "release_url": "https://raw.githubusercontent.com/ViceVerse-cz/Serein/\(commit)/extensions/themes/test.serein-extension",
            "source_commit": commit,
            "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
            "download_bytes": data.count,
        ]
        return value.merging(overrides) { _, rhs in rhs }
    }

    private func catalog(_ entries: [[String: Any]]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["api_version": 1, "entries": entries])
    }

    private func readEntry(_ value: [String: Any]) throws -> CommunityThemeCatalog.Entry {
        try #require(CommunityThemeCatalog.entries(from: catalog([value])).first)
    }
}
