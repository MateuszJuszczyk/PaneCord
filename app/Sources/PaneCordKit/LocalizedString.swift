import Foundation

/// Resolves catalog keys against the PaneCordKit resource bundle. SwiftUI's
/// `LocalizedStringKey` overloads look in the main bundle, which does not carry
/// this target's catalog, so every user-facing string goes through here instead.
public enum LocalizedString {
    static let bundle = Bundle.module

    /// The languages the app ships a catalog for, in the order the picker lists them. The
    /// names are endonyms, so they are never translated.
    static let supportedLanguages: [(code: String, name: String)] = [
        ("en", "English"),
        ("pl", "Polski"),
        ("de", "Deutsch"),
    ]

    /// Where the interface language is stored. Nil means follow the system.
    static let languageDefaultsKey = "PaneCord.language"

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

    /// The language the interface was switched to, or nil to follow the system. Read from the
    /// defaults on every resolve rather than held in a static, so a service that builds an
    /// error message off the main actor cannot race the picker and no test can leak a switch
    /// into another test running beside it.
    static var override: String? {
        guard let code = UserDefaults.standard.string(forKey: languageDefaultsKey),
              supportedLanguages.contains(where: { $0.code == code }) else { return nil }
        return code
    }

    /// The last table built, and the language it was built for. A language switch drops it.
    nonisolated(unsafe) private static var cached: (language: String?, table: [String: String])?
    private static let lock = NSLock()

    /// Read once per language. `NSLocalizedString` searches the bundle's preferred
    /// localization, which is not the same thing as the language this type resolved, so the
    /// table is loaded by path instead. `NSDictionary(contentsOf:)` stops at the first entry
    /// it cannot read, so the parser is the same one the tests use.
    private static func table(for language: String?) -> [String: String] {
        if let cached, cached.language == language { return cached.table }
        let catalog = language.map { catalog(for: [$0]) } ?? resolvedCatalog
        let table: [String: String] = {
            guard let url = catalog.resourceURL?.appendingPathComponent("Localizable.strings"),
                  let data = try? Data(contentsOf: url),
                  let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let entries = parsed as? [String: String] else { return [:] }
            return entries
        }()
        lock.withLock { cached = (language, table) }
        return table
    }

    public static func string(_ key: String) -> String {
        string(key, language: override)
    }

    /// For values assembled at runtime, such as a counter or a version line.
    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }

    /// Resolve against an explicit language, so a test can check a translation without
    /// switching the interface for every other test running beside it.
    static func string(_ key: String, language: String?) -> String {
        table(for: language)[key] ?? key
    }
}
