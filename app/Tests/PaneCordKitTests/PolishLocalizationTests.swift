import Foundation
import Testing
@testable import PaneCordKit

/// Values the Polish catalog repeats verbatim: badges, format-only strings, Discord syntax,
/// feature names and Polish words that are spelled exactly as in English.
private let untranslatedKeys: Set<String> = [
    // Badges and values that are only format specifiers.
    "chat.row.botBadge",
    "members.list.botBadge",
    "profile.botBadge",
    "sessions.botBadge",
    "chat.embed.gif",
    "members.audit.missingValue",
    "members.audit.changeArrow",
    "members.audit.actorTarget",
    "members.events.summary",
    "members.list.sectionHeader",
    "members.welcome.counter",
    "members.soundboard.volumeValue",
    "chat.reaction.label",

    // Discord syntax and feature names.
    "search.suggestion.date",
    "members.automod.title",
    "sidebar.title.automod",
    "members.soundboard.title",
    "sidebar.title.soundboard",
    "members.audit.change.nsfw",

    // Polish words spelled the same as the English ones.
    "settings.account.statusField",
    "settings.account.statusSection",
    "members.emoji.title",
    "sidebar.title.emoji",
    "settings.account.customStatusEmojiField",
    "members.welcome.emojiField",
    "members.soundboard.emojiField",
    "chat.composer.emojiSuggestion",
    "members.automod.trigger.spam",
]

/// The Polish catalog has to cover the English one key for key, keep every format specifier
/// and reach the resource bundle, or the app silently falls back to English.
struct PolishLocalizationTests {
    private static func catalog(at relativePath: String) throws -> [String: String] {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let data = try Data(contentsOf: root.appendingPathComponent(relativePath))
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try #require(parsed as? [String: String])
    }

    private static func englishCatalog() throws -> [String: String] {
        try catalog(at: "Localizable.strings")
    }

    private static func polishCatalog() throws -> [String: String] {
        try catalog(at: "pl.lproj/Localizable.strings")
    }

    /// `%@`, `%lld`, `%1$@` and `%%`, in the order they appear.
    private static func specifiers(in value: String) throws -> [String] {
        let pattern = #"%(?:\d+\$)?[-+ #0]*[\d*]*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaAF%]"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        return regex.matches(in: value, range: range).compactMap { match in
            Range(match.range, in: value).map { String(value[$0]) }
        }
    }

    /// A key in one catalog and not the other falls back to English without a warning.
    @Test func catalogsCoverTheSameKeys() throws {
        let english = try Self.englishCatalog()
        let polish = try Self.polishCatalog()
        #expect(!english.isEmpty)
        #expect(!polish.isEmpty)

        let missing = Set(english.keys).subtracting(polish.keys).sorted()
        let orphans = Set(polish.keys).subtracting(english.keys).sorted()
        #expect(missing.isEmpty, "no Polish entry for \(missing)")
        #expect(orphans.isEmpty, "Polish entry without an English key: \(orphans)")
    }

    /// Every Polish value is real text, and only the listed identifiers repeat the English one.
    @Test func everyPolishValueIsTranslated() throws {
        let english = try Self.englishCatalog()
        let polish = try Self.polishCatalog()
        for (key, value) in polish {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "empty Polish value for \(key)")
            guard let source = english[key] else { continue }
            if untranslatedKeys.contains(key) {
                #expect(value == source, "\(key) is listed as untranslated but differs from English")
            } else {
                #expect(value != source, "\(key) is still English")
            }
        }
    }

    /// A dropped or duplicated specifier prints the wrong value or crashes `String(format:)`.
    @Test func polishValuesKeepEveryFormatSpecifier() throws {
        let english = try Self.englishCatalog()
        let polish = try Self.polishCatalog()
        for (key, value) in polish {
            guard let source = english[key] else { continue }
            let translated = try Self.specifiers(in: value).sorted()
            let original = try Self.specifiers(in: source).sorted()
            #expect(translated == original,
                    "specifiers differ for \(key): \(translated) against \(original)")
        }
    }

    /// The catalog has to ship in the bundle, and the system locale has to select it.
    @Test func polishCatalogIsBundledAndSelected() throws {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let url = root.appendingPathComponent("pl.lproj/Localizable.strings")
        #expect(FileManager.default.fileExists(atPath: url.path))

        let polish = try Self.polishCatalog()
        #expect(polish["settings.common.save"] == "Zapisz")

        let polishBundle = LocalizedString.catalog(for: ["pl-PL"])
        #expect(polishBundle.localizedString(forKey: "settings.common.save", value: nil, table: nil) == "Zapisz")

        let englishBundle = LocalizedString.catalog(for: ["en-US"])
        #expect(englishBundle.localizedString(forKey: "settings.common.save", value: nil, table: nil) == "Save")
    }
}
