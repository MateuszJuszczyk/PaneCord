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
        defaults.set(next ?? LocalizedString.followSystem,
                     forKey: LocalizedString.languageDefaultsKey)
        if next == nil { defaults.removeObject(forKey: Self.systemLanguagesKey) }
        LocalizedString.invalidateLanguageCache()
        language = next
        nameSystemMenus(defaults: defaults)
        // A store of a test is not the language of the app.
        guard self === Self.shared else { return }
        ChatRenderCaches.languageChanged()
        PluginHost.shared.languageChanged()
        NotificationService.shared.languageChanged()
    }

    /// Where macOS looks for the language of one app.
    static let systemLanguagesKey = "AppleLanguages"

    /// macOS names its own menus (File, Edit, Window) and buttons once, when the app starts.
    /// They follow the interface language when it is stored here before the first menu exists.
    /// Following the system leaves the key alone, so a choice made for PaneCord in System
    /// Settings still counts.
    public func nameSystemMenus(defaults: UserDefaults = .standard) {
        guard let language, defaults.stringArray(forKey: Self.systemLanguagesKey)?.first != language else { return }
        defaults.set([language], forKey: Self.systemLanguagesKey)
    }
}
