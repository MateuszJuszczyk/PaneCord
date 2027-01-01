import Foundation
import Testing
@testable import PaneCordKit

/// The interface language is a local preference, so it is checked against a scratch
/// defaults domain rather than the one the app runs on.
@MainActor
@Suite("Interface language")
struct LocalizationStoreTests {
    /// A defaults domain of its own, so a test cannot leave a language behind for the next
    /// one or for the app.
    private func scratch() -> UserDefaults {
        let name = "PaneCordTests.language.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func aFreshInstallStartsInEnglish() {
        let store = LocalizationStore(defaults: scratch())
        #expect(store.language == "en")
        #expect(LocalizedString.defaultLanguage == "en")
    }

    @Test func aChosenLanguageIsStoredAndReadBack() {
        let defaults = scratch()
        let store = LocalizationStore(defaults: defaults)
        store.setLanguage("pl", defaults: defaults)
        #expect(store.language == "pl")
        #expect(defaults.string(forKey: LocalizedString.languageDefaultsKey) == "pl")
        // A relaunch reads the same choice.
        #expect(LocalizationStore(defaults: defaults).language == "pl")
    }

    @Test func followingTheSystemIsAnExplicitChoice() {
        let defaults = scratch()
        let store = LocalizationStore(defaults: defaults)
        store.setLanguage("de", defaults: defaults)
        store.setLanguage(nil, defaults: defaults)
        #expect(store.language == nil)
        // The sentinel, not an absent key: absent now means English.
        #expect(defaults.string(forKey: LocalizedString.languageDefaultsKey)
                == LocalizedString.followSystem)
        #expect(LocalizationStore(defaults: defaults).language == nil)
    }

    @Test func anUnsupportedLanguageIsIgnoredRatherThanStored() {
        let defaults = scratch()
        let store = LocalizationStore(defaults: defaults)
        store.setLanguage("nl", defaults: defaults)
        #expect(store.language == "en")
        #expect(defaults.string(forKey: LocalizedString.languageDefaultsKey) == nil)
    }

    @Test func aStoredLanguageTheAppNoLongerShipsFallsBackToEnglish() {
        let defaults = scratch()
        defaults.set("nl", forKey: LocalizedString.languageDefaultsKey)
        #expect(LocalizationStore(defaults: defaults).language == "en")
    }

    @Test func theStoredValueResolvesToTheLanguageItStandsFor() {
        #expect(LocalizationStore.resolve(nil) == "en")
        #expect(LocalizationStore.resolve(LocalizedString.followSystem) == nil)
        #expect(LocalizationStore.resolve("pl") == "pl")
        #expect(LocalizationStore.resolve("de") == "de")
        #expect(LocalizationStore.resolve("sl") == "sl")
        #expect(LocalizationStore.resolve("nl") == "en")
    }

    @Test func everyShippedLanguageHasACatalogAndADistinctName() {
        #expect(LocalizationStore.supported.map(\.code).starts(with: ["en", "pl", "de"]))
        #expect(Set(LocalizationStore.supported.map(\.name)).count == LocalizationStore.supported.count)
        for language in LocalizationStore.supported {
            #expect(LocalizedString.catalogPath(language.code) != nil,
                    "\(language.code) has no catalog")
            #expect(LocalizationStore.isSupported(language.code))
            #expect(LocalizationStore.name(of: language.code) == language.name)
        }
        #expect(!LocalizationStore.isSupported("nl"))
        #expect(LocalizationStore.name(of: "nl") == "nl")
    }

    @Test func catalogsWithLowercasedNamesAreFound() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "Catalogs-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "zh-hans.lproj"), withIntermediateDirectories: true)
        let bundle = try #require(Bundle(url: root))
        #expect(LocalizedString.catalogPath("zh-Hans", in: bundle) != nil)
        #expect(LocalizedString.catalogPath("zh-Hant", in: bundle) == nil)
    }

    @Test func aKeyResolvesInTheLanguageAskedFor() {
        // The same key, four catalogs, distinct strings.
        let english = LocalizedString.string("settings.tab.language", language: "en")
        let polish = LocalizedString.string("settings.tab.language", language: "pl")
        let german = LocalizedString.string("settings.tab.language", language: "de")
        let slovenian = LocalizedString.string("settings.tab.language", language: "sl")
        #expect(english == "Language")
        #expect(polish == "Język")
        #expect(german == "Sprache")
        #expect(slovenian == "Jezik")
        #expect(Set([english, polish, german, slovenian]).count == 4)
    }

    @Test func anUnknownKeyComesBackAsItself() {
        #expect(LocalizedString.string("no.such.key", language: "pl") == "no.such.key")
    }

    @Test func aLanguageWithNoCatalogFallsBackToTheSource() {
        // "nl" ships nothing, so the English source catalog answers.
        #expect(LocalizedString.string("settings.tab.language", language: "nl")
                == LocalizedString.string("settings.tab.language", language: "en"))
    }

    @Test func theAppMenuIsTranslatedInEveryCatalog() {
        // The menu bar used to carry hardcoded Polish titles, so it is checked here rather
        // than left to the catalog parity test.
        let keys = ["app.menu.account", "app.menu.signOut", "app.menu.go",
                    "app.menu.quickSwitcher", "app.menu.searchMessages",
                    "app.menu.memberList", "app.settings.signInRequired"]
        for key in keys {
            let english = LocalizedString.string(key, language: "en")
            #expect(english != key, "\(key) is missing from the English catalog")
            for language in ["pl", "de", "sl"] {
                let value = LocalizedString.string(key, language: language)
                #expect(value != key, "\(key) is missing from the \(language) catalog")
                #expect(value != english, "\(key) is untranslated in \(language)")
            }
        }
    }
}
