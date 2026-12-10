import Foundation

/// The theme package format community themes use (a JSON file with the catalog's extension): a manifest and
/// a `theme` object with colour tokens for each appearance and optional style metrics.
enum ThemePackage {
    static var fileExtension: String { CommunityThemeCatalog.packageExtension }
    /// Packages may embed background images, which PaneCord ignores.
    static let sizeLimit = 12 * 1024 * 1024

    enum Failure: Error, Equatable {
        case tooLarge, notATheme

        var message: String {
            switch self {
            case .tooLarge: LocalizedString.string("themeEditor.error.size")
            case .notATheme: LocalizedString.string("themeEditor.error.format")
            }
        }
    }

    private struct Package: Codable {
        struct Manifest: Codable {
            var api_version: Int
            var id: String
            var name: String
            var version: String?
            var author: String?
            var license: String?
            var source: String?
            var kind: String
            var capabilities: [String]?
            var actions: [String]?
        }
        struct Variant: Codable { var colors: [String: String]? }
        struct Style: Codable {
            var body_size: Double?
            var widget_radius: Double?
        }
        struct Theme: Codable {
            var light: Variant?
            var dark: Variant?
            var style: Style?
        }
        var manifest: Manifest
        var theme: Theme
    }

    static func decode(_ data: Data) throws -> CommunityTheme {
        guard data.count <= sizeLimit else { throw Failure.tooLarge }
        guard let package = try? JSONDecoder().decode(Package.self, from: data),
              package.manifest.api_version == 1, package.manifest.kind == "theme",
              package.manifest.capabilities?.isEmpty != false, package.manifest.actions?.isEmpty != false,
              !package.manifest.name.isEmpty, package.manifest.name.count <= 128 else { throw Failure.notATheme }
        let palette: (Package.Variant?) -> ThemePalette? = { variant in
            variant?.colors.map(ThemePalette.init(colors:)).flatMap { $0.isEmpty ? nil : $0 }
        }
        let light = palette(package.theme.light), dark = palette(package.theme.dark)
        let style = package.theme.style
        guard light != nil || dark != nil || style?.body_size != nil || style?.widget_radius != nil else {
            throw Failure.notATheme
        }
        return CommunityTheme(id: slug(package.manifest.id), name: package.manifest.name, light: light, dark: dark,
                              bodySize: style?.body_size, radius: style?.widget_radius)
    }

    static func encode(_ theme: CommunityTheme) throws -> Data {
        let variant: (ThemePalette?) -> Package.Variant? = { palette in
            palette.flatMap { $0.isEmpty ? nil : Package.Variant(colors: $0.colors) }
        }
        let style = theme.bodySize == nil && theme.radius == nil ? nil
            : Package.Style(body_size: theme.bodySize?.rounded(), widget_radius: theme.radius?.rounded())
        let package = Package(
            manifest: .init(api_version: 1, id: slug(theme.id), name: theme.name, version: "1.0.0", author: "",
                            license: "", source: "", kind: "theme", capabilities: [], actions: []),
            theme: .init(light: variant(theme.light), dark: variant(theme.dark), style: style))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(package)
    }

    /// Lowercase ASCII letters, digits, `-` and `_`, as package ids require.
    static func slug(_ value: String) -> String {
        let mapped = value.lowercased().unicodeScalars.map { scalar -> Character in
            switch scalar {
            case "a"..."z", "0"..."9", "-", "_": Character(scalar)
            default: "-"
            }
        }
        let trimmed = String(mapped.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "theme" : trimmed
    }
}
