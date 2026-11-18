import Foundation

/// Resolves catalog keys against the PaneCordKit resource bundle. SwiftUI's
/// `LocalizedStringKey` overloads look in the main bundle, which does not carry
/// this target's catalog, so every user-facing string goes through here instead.
enum LocalizedString {
    static let bundle = Bundle.module

    /// The catalog for the user's preferred language. The English source catalog sits at the
    /// bundle root rather than in an `en.lproj` directory, so English resolves there and a
    /// language with no `.lproj` of its own falls back to it.
    static func catalog(for languages: [String] = Locale.preferredLanguages) -> Bundle {
        for language in languages {
            let code = Locale(identifier: language).language.languageCode?.identifier ?? language
            if let path = bundle.path(forResource: code, ofType: "lproj"),
               let catalog = Bundle(path: path) {
                return catalog
            }
            if code == developmentLanguage { return bundle }
        }
        return bundle
    }

    private static let developmentLanguage = bundle.developmentLocalization ?? "en"
    private static let resolvedCatalog = catalog()

    static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: resolvedCatalog, comment: "")
    }

    /// For values assembled at runtime, such as a counter or a version line.
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
