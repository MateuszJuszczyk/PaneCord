import Foundation

/// Profile theme colours hidden in a bio, the way Vencord's fakeProfileThemes writes them:
/// the text `[#rrggbb,#rrggbb]` shifted into the invisible Unicode tag block (U+E0000).
enum ProfileThemeCode {
    private static let pattern = try! NSRegularExpression(pattern: #"\[#([a-fA-F0-9]{1,6}),#([a-fA-F0-9]{1,6})\]"#)

    static func decode(_ bio: String) -> [UInt32]? {
        let hidden = String(String.UnicodeScalarView(bio.unicodeScalars.compactMap { scalar in
            (0xE0000...0xE007F).contains(scalar.value) ? UnicodeScalar(scalar.value - 0xE0000) : nil
        }))
        let range = NSRange(location: 0, length: (hidden as NSString).length)
        guard let match = pattern.firstMatch(in: hidden, range: range),
              let primary = UInt32((hidden as NSString).substring(with: match.range(at: 1)), radix: 16),
              let accent = UInt32((hidden as NSString).substring(with: match.range(at: 2)), radix: 16) else { return nil }
        return [primary, accent]
    }

    /// The invisible suffix to paste at the end of a bio.
    static func encode(primary: UInt32, accent: UInt32) -> String {
        let message = String(format: "[#%06x,#%06x]", primary & 0xFFFFFF, accent & 0xFFFFFF)
        return " " + String(String.UnicodeScalarView(message.unicodeScalars.compactMap { UnicodeScalar($0.value + 0xE0000) }))
    }
}

/// Shows profile theme colours other plugin users hid in their bio. Off by default.
@MainActor
final class FakeProfileThemesPlugin: PaneCordPlugin {
    nonisolated static let id = "fakeProfileThemes"
    private var runtime: PluginRuntime?

    private(set) var manifest = makeManifest()
    func languageChanged() { manifest = Self.makeManifest() }

    private static func makeManifest() -> PluginManifest { PluginManifest(
        id: FakeProfileThemesPlugin.id, name: "FakeProfileThemes",
        summary: LocalizedString.string("plugins.fakeProfileThemes.summary"), author: "PaneCord (after Vencord)", version: "1.0",
        settings: [
            PluginSetting(key: "nitroFirst", title: LocalizedString.string("plugins.fakeProfileThemes.nitroFirst"),
                          kind: .choice([
                              .init(value: .bool(true), label: LocalizedString.string("plugins.fakeProfileThemes.nitroColors")),
                              .init(value: .bool(false), label: LocalizedString.string("plugins.fakeProfileThemes.fakeColors")),
                          ]), defaultValue: .bool(true)),
        ],
        isBuiltIn: true) }

    func start(runtime: PluginRuntime) { self.runtime = runtime }
    func stop() { runtime = nil }

    func transformProfile(_ profile: inout UserProfile) -> Bool {
        let nitroFirst = runtime?.value("nitroFirst")?.boolValue ?? true
        if nitroFirst, profile.themeColors.count >= 2 { return false }
        guard let colors = ProfileThemeCode.decode(profile.bio ?? ""), colors != profile.themeColors else { return false }
        profile.themeColors = colors
        return true
    }
}
