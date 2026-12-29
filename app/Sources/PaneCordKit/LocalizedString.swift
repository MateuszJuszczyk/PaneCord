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
        ("es", "Español"),
        ("fr", "Français"),
        ("ru", "Русский"),
        ("pt-BR", "Português (Brasil)"),
        ("tr", "Türkçe"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("it", "Italiano"),
        ("cs", "Čeština"),
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("vi", "Tiếng Việt"),
        ("sl", "Slovenščina"),
    ]

    /// Where the interface language is stored. Nothing stored means English, which is the
    /// language this app is written in; `followSystem` is the explicit choice to follow the
    /// operating system instead.
    static let languageDefaultsKey = "PaneCord.language"

    /// The stored value that means "follow the operating system". A sentinel rather than an
    /// absent key, because an absent key now means English.
    static let followSystem = "system"

    /// The language the app falls back to when nothing was chosen.
    static let defaultLanguage = "en"

    /// The catalog for the user's preferred language. Every language, English included, lives in
    /// its own `.lproj` directory, so a language with no directory of its own falls back to the
    /// source catalog rather than to whichever directory the bundle happens to list first.
    static func catalog(for languages: [String] = Locale.preferredLanguages) -> Bundle {
        for language in languages {
            for name in catalogNames(for: language) {
                if let path = catalogPath(name),
                   let catalog = Bundle(path: path) {
                    return catalog
                }
            }
        }
        return sourceCatalog
    }

    /// Where a catalog's `.lproj` directory is. SwiftPM before 6.4 writes the names in lower
    /// case (`zh-hans.lproj`), and bundle lookups are case-sensitive.
    static func catalogPath(_ name: String, in bundle: Bundle = bundle) -> String? {
        bundle.path(forResource: name, ofType: "lproj")
            ?? bundle.path(forResource: name.lowercased(), ofType: "lproj")
    }

    /// The `.lproj` names that can serve `language`, best first. Chinese is split by script, so
    /// `zh-TW` reads Traditional Chinese, and every Portuguese reads the Brazilian catalog.
    static func catalogNames(for language: String) -> [String] {
        let value = Locale.Language(identifier: language)
        guard let code = value.languageCode?.identifier else { return [language] }
        switch code {
        case "zh":
            let script = Locale.Language(identifier: value.maximalIdentifier).script?.identifier ?? "Hans"
            return ["zh-\(script)"]
        case "pt":
            return ["pt-BR"]
        default:
            return [code]
        }
    }

    /// The English source catalog, which is also the fallback for every untranslated language.
    static let sourceCatalog: Bundle = {
        let code = bundle.developmentLocalization ?? "en"
        guard let path = bundle.path(forResource: code, ofType: "lproj"),
              let catalog = Bundle(path: path) else { return bundle }
        return catalog
    }()

    private static let resolvedCatalog = catalog()

    /// The language the interface was switched to, or nil to follow the system.
    ///
    /// Nothing stored means English: this app is written in English, so a Polish or German
    /// system does not silently translate it. Following the system is an explicit choice.
    ///
    /// Resolved from the standard defaults once and then held under `lock`, because every
    /// rendered string goes through here. `LocalizationStore.setLanguage` and any write to
    /// the standard defaults (observed through `UserDefaults.didChangeNotification`) drop
    /// the cached value, so a switch is picked up on the next resolve.
    static var override: String? {
        installDefaultsObserver
        if let cached = lock.withLock({ cachedOverride }) { return cached.value }
        let value = resolveOverride(UserDefaults.standard.string(forKey: languageDefaultsKey))
        lock.withLock { cachedOverride = CachedOverride(value: value) }
        return value
    }

    static func resolveOverride(_ stored: String?) -> String? {
        guard let stored else { return defaultLanguage }
        if stored == followSystem { return nil }
        return supportedLanguages.contains(where: { $0.code == stored }) ? stored : defaultLanguage
    }

    private struct CachedOverride { let value: String? }
    nonisolated(unsafe) private static var cachedOverride: CachedOverride?

    /// Drops the cached interface language so the next resolve rereads the defaults.
    public static func invalidateLanguageCache() {
        lock.withLock { cachedOverride = nil }
    }

    private static let installDefaultsObserver: Void = {
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { _ in LocalizedString.invalidateLanguageCache() }
    }()

    /// Cached catalog tables by language key, always read and written under `lock`.
    nonisolated(unsafe) private static var tables: [String?: [String: String]] = [:]
    private static let lock = NSLock()

    /// Read once per language. `NSLocalizedString` searches the bundle's preferred
    /// localization, which is not the same thing as the language this type resolved, so the
    /// table is loaded by path instead. `NSDictionary(contentsOf:)` stops at the first entry
    /// it cannot read, so the parser is the same one the tests use.
    private static func table(for language: String?) -> [String: String] {
        if let hit = lock.withLock({ tables[language] }) { return hit }
        let bundle = language.map { Self.catalog(for: [$0]) } ?? resolvedCatalog
        let table: [String: String] = {
            guard let url = bundle.resourceURL?.appendingPathComponent("Localizable.strings"),
                  let data = try? Data(contentsOf: url),
                  let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let entries = parsed as? [String: String] else { return [:] }
            return entries
        }()
        lock.withLock { tables[language] = table }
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
