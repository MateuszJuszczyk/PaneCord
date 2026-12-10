import Foundation
import Observation

/// The language the app's own interface is drawn in.
///
/// This is not the account's Discord locale. That one is a server preference and travels
/// through the profile patch; this one only decides which catalog `LocalizedString` reads,
/// so a user on a Polish system can run the interface in English without changing what
/// Discord sends them.
@MainActor
@Observable
public final class LocalizationStore {
    /// The one store the app reads. A view that reads `language` redraws when it changes.
    public static let shared = LocalizationStore()

    /// The languages the app ships a catalog for, in the order the picker lists them.
    public static var supported: [(code: String, name: String)] { LocalizedString.supportedLanguages }

    /// The chosen language code, or nil to follow the system. Nothing stored means English,
    /// which is the language this app is written in.
    public private(set) var language: String?

    public init(defaults: UserDefaults = .standard) {
        language = Self.resolve(defaults.string(forKey: LocalizedString.languageDefaultsKey))
    }

    /// The language a stored value stands for. Absent means English; the sentinel means the
    /// system; a code the app no longer ships falls back to English rather than to a catalog
    /// that is not there.
    static func resolve(_ stored: String?) -> String? {
        guard let stored else { return LocalizedString.defaultLanguage }
        if stored == LocalizedString.followSystem { return nil }
        return isSupported(stored) ? stored : LocalizedString.defaultLanguage
    }

    public static func isSupported(_ code: String) -> Bool {
        supported.contains { $0.code == code }
    }

    /// The name of a language in its own language, for the picker.
    public static func name(of code: String) -> String {
        supported.first { $0.code == code }?.name ?? code
    }

    /// Switch the interface language. Nil follows the system again. An unsupported code is
    /// ignored rather than stored, so the picker cannot leave the app on a missing catalog.
    public func setLanguage(_ code: String?, defaults: UserDefaults = .standard) {
        let next: String?
        if let code {
            guard Self.isSupported(code) else { return }
            next = code
        } else {
            next = nil
        }
        guard next != language else { return }
        language = next
        defaults.set(next ?? LocalizedString.followSystem,
                     forKey: LocalizedString.languageDefaultsKey)
        LocalizedString.invalidateLanguageCache()
    }
}
