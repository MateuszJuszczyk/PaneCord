import Foundation

/// Resolves catalog keys against the PaneCordKit resource bundle. SwiftUI's
/// `LocalizedStringKey` overloads look in the main bundle, which does not carry
/// this target's catalog, so every user-facing string goes through here instead.
enum LocalizedString {
    static let bundle = Bundle.module

    /// The catalog for the user's preferred language. Every language, English included, lives in
    /// its own `.lproj` directory, so a language with no directory of its own falls back to the
    /// source catalog rather than to whichever directory the bundle happens to list first.
    static func catalog(for languages: [String] = Locale.preferredLanguages) -> Bundle {
        for language in languages {
            let code = Locale(identifier: language).language.languageCode?.identifier ?? language
            if let path = bundle.path(forResource: code, ofType: "lproj"),
               let catalog = Bundle(path: path) {
                return catalog
            }
        }
        return sourceCatalog
    }

    /// The English source catalog, which is also the fallback for every untranslated language.
    static let sourceCatalog: Bundle = {
        let code = bundle.developmentLocalization ?? "en"
        guard let path = bundle.path(forResource: code, ofType: "lproj"),
              let catalog = Bundle(path: path) else { return bundle }
        return catalog
    }()

    private static let resolvedCatalog = catalog()

    /// Read once. `NSLocalizedString` searches the bundle's preferred localization, which is not
    /// the same thing as the language this type resolved, so the table is loaded by path instead.
    /// `NSDictionary(contentsOf:)` stops at the first entry it cannot read, so the parser is the
    /// same one the tests use.
    private static let table: [String: String] = {
        guard let url = resolvedCatalog.resourceURL?.appendingPathComponent("Localizable.strings"),
              let data = try? Data(contentsOf: url),
              let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let entries = parsed as? [String: String] else { return [:] }
        return entries
    }()

    static func string(_ key: String) -> String {
        table[key] ?? key
    }

    /// For values assembled at runtime, such as a counter or a version line.
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
