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

    /// The chosen language code, or nil to follow the system. A stored code the app no
    /// longer ships is dropped rather than left to resolve to the source catalog silently.
    public private(set) var language: String?

    public init(defaults: UserDefaults = .standard) {
        let stored = defaults.string(forKey: LocalizedString.languageDefaultsKey)
        language = stored.flatMap { Self.isSupported($0) ? $0 : nil }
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
        let next = code.flatMap { Self.isSupported($0) ? $0 : nil }
        guard next != language else { return }
        language = next
        if let next {
            defaults.set(next, forKey: LocalizedString.languageDefaultsKey)
        } else {
            defaults.removeObject(forKey: LocalizedString.languageDefaultsKey)
        }
    }
}
