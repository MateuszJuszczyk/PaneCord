import Foundation
import Testing
@testable import PaneCordKit

/// A translated catalog that sits beside the English source: the `.lproj` directory it lives in,
/// the values it repeats verbatim, and a sample pair that proves the bundle resolves it.
struct LocalizationCatalog {
    let language: String
    let localeIdentifier: String
    let untranslatedKeys: Set<String>
    let sampleKey: String
    let sampleValue: String

    var relativePath: String { "\(language).lproj/Localizable.strings" }

    static let polish = LocalizationCatalog(
        language: "pl",
        localeIdentifier: "pl-PL",
        untranslatedKeys: [
            // Badges and values that are only format specifiers.
            "chat.row.botBadge",
            "members.list.botBadge",
            "profile.botBadge",
            "sessions.botBadge",
            "chat.embed.gif",
            // Same word in Polish.
            "composer.format.spoiler",
            "composer.format.menu",
            "app.menu.format",
            "emoji.details.static",
            "activity.custom.section",
            "members.audit.missingValue",
            "members.audit.changeArrow",
            "members.audit.actorTarget",
            "members.events.summary",
            "members.list.sectionHeader",
            "members.welcome.counter",
            "members.soundboard.volumeValue",
            "chat.reaction.label",
            "members.list.bulkDurationMinutes",
            "settings.voice.sensitivity.decibels",
            "settings.voice.ptt.milliseconds",
            "voice.connection.pingValue",
            "voice.connection.region",

            // Discord syntax and feature names.
            "search.suggestion.date",
            "members.automod.title",
            "sidebar.title.automod",
            "members.soundboard.title",
            "sidebar.title.soundboard",
            "members.audit.change.nsfw",

            // Polish words spelled the same as the English ones.
            "proxy.port",
            "settings.account.statusField",
            "settings.account.statusSection",
            "members.emoji.title",
            "sidebar.title.emoji",
            "settings.account.customStatusEmojiField",
            "members.welcome.emojiField",
            "members.soundboard.emojiField",
            "chat.composer.emojiSuggestion",
            "members.automod.trigger.spam",

            // Words Polish spells the same as English.
            "sidebar.channelKind.forum",
            "chat.emoji.tabEmoji",
            "voice.soundboard.title",
            "chat.emoji.emojiLabel",

            // An acronym both languages keep.
            "chat.row.tts",
        ],
        sampleKey: "settings.common.save",
        sampleValue: "Zapisz"
    )

    static let german = LocalizationCatalog(
        language: "de",
        localeIdentifier: "de-DE",
        untranslatedKeys: [
            // Badges and values that are only format specifiers.
            "shop.tab.shop",
            "shop.tab.quests",
            "chat.row.botBadge",
            "members.list.botBadge",
            "profile.botBadge",
            "sessions.botBadge",
            "chat.embed.gif",
            // Same word in German.
            "composer.format.spoiler",
            "composer.format.menu",
            "app.menu.format",
            "thread.card.label",
            "emoji.details.static",
            "sticker.details.format.unknown",
            "activity.custom.section", "activity.custom.name", "activity.custom.details",
            "activity.custom.timer", "activity.custom.start",
            "profile.tag.server", "serverProfile.avatar", "serverProfile.banner",
            "members.audit.missingValue",
            "members.audit.changeArrow",
            "members.audit.actorTarget",
            "members.events.summary",
            "members.list.sectionHeader",
            "members.welcome.counter",
            "members.soundboard.volumeValue",
            "chat.reaction.label",
            "settings.voice.sensitivity.decibels",
            "settings.voice.ptt.milliseconds",
            "voice.connection.pingValue",
            "settings.voice.noiseSuppression.standard",
            "voice.connection.region",
            "voice.connection.server",
            "voice.live.badge",

            // German words spelled the same as the English ones.
            "proxy.mode",
            "proxy.host",
            "proxy.port",

            // Discord syntax and feature names.
            "search.suggestion.date",
            "members.automod.title",
            "sidebar.title.automod",
            "members.soundboard.title",
            "sidebar.title.soundboard",
            "members.audit.change.nsfw",
            "members.events.title",
            "sidebar.title.events",
            "members.onboarding.title",
            "sidebar.title.onboarding",
            "sidebar.webhooks.open",
            "sidebar.webhooks.title",
            "members.audit.change.bitrate",
            "members.events.placeStage",

            // German words spelled the same as the English ones.
            "settings.account.statusField",
            "settings.account.statusSection",
            "members.emoji.title",
            "sidebar.title.emoji",
            "settings.account.customStatusEmojiField",
            "members.welcome.emojiField",
            "members.soundboard.emojiField",
            "chat.composer.emojiSuggestion",
            "members.automod.trigger.spam",
            "settings.appearance.layoutSection",
            "settings.about.version",
            "chat.announcement.kind.video",
            "chat.announcement.kind.audio",
            "chat.attachment.sticker",
            "sidebar.title.onlineCount",
            "members.roles.color.orange",
            "members.audit.change.name",
            "members.stickers.tagsField",
            "members.list.timeoutMenu",
            "members.automod.action.timeout",
            "members.audit.change.slowmode",
            "chat.composer.slowmodeLabel",
            "presence.online",
            "presence.offline",
            "sidebar.panel.online",
            "members.list.sectionOnline",
            "members.list.sectionOffline",
            "profile.serverFallback",
            "members.settings.banner",
            "members.settings.moderationSection",
            "members.requests.statusField",

            // Words German spells the same as English.
            "sidebar.channelKind.forum",
            "chat.emoji.tabEmoji",
            "voice.soundboard.title",
            "chat.threads.title",
            "chat.emoji.emojiLabel",
            "chat.emoji.stickerLabel",
            "forum.tags.open",
            "chat.composer.thread",
            "guild.count.online",
            "profile.connection.domain",
            "settings.appearance.modeSystem",

            // An acronym both languages keep.
            "chat.row.tts",
        ],
        sampleKey: "settings.common.save",
        sampleValue: "Speichern"
    )

    private static func parse(_ relativePath: String) throws -> [String: String] {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let data = try Data(contentsOf: root.appendingPathComponent(relativePath))
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try #require(parsed as? [String: String])
    }

    static func english() throws -> [String: String] {
        try parse("en.lproj/Localizable.strings")
    }

    func catalog() throws -> [String: String] {
        try Self.parse(relativePath)
    }

    /// `%@`, `%lld`, `%1$@` and `%%`, in the order they appear.
    static func specifiers(in value: String) throws -> [String] {
        let pattern = #"%(?:\d+\$)?[-+ #0]*[\d*]*(?:\.\d+)?(?:hh|h|ll|l|q|L|z|t|j)?[@dDiuUxXoOfeEgGcCsSpaAF%]"#
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(value.startIndex..., in: value)
        return regex.matches(in: value, range: range).compactMap { match in
            Range(match.range, in: value).map { String(value[$0]) }
        }
    }

    enum FormatSpecifierError: Error, Equatable {
        case mixedPositionalAndNonPositional(String)
        case invalidPosition(String)
        case conflictingTypes(index: Int, first: String, second: String, value: String)
    }

    /// Maps each 1-based argument index to its format specifier (ignoring `%%`),
    /// stripping any positional `N$` prefix. Rejects mixed positional/non-positional
    /// specifiers, index < 1, and conflicting types for the same argument index.
    static func formatArguments(in value: String) throws -> [Int: String] {
        let found = try specifiers(in: value).filter { $0 != "%%" }
        var hasPositional = false
        var hasNonPositional = false
        var arguments: [Int: String] = [:]
        for (offset, specifier) in found.enumerated() {
            let index: Int
            let normalized: String
            if let dollar = specifier.firstIndex(of: "$") {
                hasPositional = true
                let rawIndex = specifier[specifier.index(after: specifier.startIndex)..<dollar]
                guard let parsed = Int(rawIndex), parsed >= 1 else {
                    throw FormatSpecifierError.invalidPosition(value)
                }
                index = parsed
                normalized = "%" + specifier[specifier.index(after: dollar)...]
            } else {
                hasNonPositional = true
                index = offset + 1
                normalized = specifier
            }
            if hasPositional && hasNonPositional {
                throw FormatSpecifierError.mixedPositionalAndNonPositional(value)
            }
            if let existing = arguments[index], existing != normalized {
                throw FormatSpecifierError.conflictingTypes(index: index, first: existing, second: normalized, value: value)
            }
            arguments[index] = normalized
        }
        return arguments
    }
    /// A key in one catalog and not the other falls back to English without a warning.
    func expectSameKeysAsEnglish() throws {
        let english = try Self.english()
        let translated = try catalog()
        #expect(!english.isEmpty)
        #expect(!translated.isEmpty)

        let missing = Set(english.keys).subtracting(translated.keys).sorted()
        let orphans = Set(translated.keys).subtracting(english.keys).sorted()
        #expect(missing.isEmpty, "no \(language) entry for \(missing)")
        #expect(orphans.isEmpty, "\(language) entry without an English key: \(orphans)")
    }

    /// Every value is real text, and only the listed identifiers repeat the English one.
    func expectEveryValueTranslated() throws {
        let english = try Self.english()
        let translated = try catalog()
        for (key, value) in translated {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "empty \(language) value for \(key)")
            guard let source = english[key] else { continue }
            if untranslatedKeys.contains(key) {
                #expect(value == source, "\(key) is listed as untranslated but differs from English")
            } else {
                #expect(value != source, "\(key) is still English")
            }
        }
    }

    /// A dropped or duplicated specifier prints the wrong value or crashes `String(format:)`.
    func expectFormatSpecifiersPreserved() throws {
        let english = try Self.english()
        let translated = try catalog()
        for (key, value) in translated {
            guard let source = english[key] else { continue }
            let actual = try Self.formatArguments(in: value)
            let expected = try Self.formatArguments(in: source)
            #expect(actual == expected,
                    "format arguments differ for \(key): \(actual) against \(expected)")
        }
    }

    /// The catalog has to ship in the bundle, and the system locale has to select it.
    func expectBundledAndSelected() throws {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let url = root.appendingPathComponent(relativePath)
        #expect(FileManager.default.fileExists(atPath: url.path))

        let translated = try catalog()
        #expect(translated[sampleKey] == sampleValue)

        let selected = LocalizedString.catalog(for: [localeIdentifier])
        #expect(selected.localizedString(forKey: sampleKey, value: nil, table: nil) == sampleValue)

        let englishBundle = LocalizedString.catalog(for: ["en-US"])
        #expect(englishBundle.localizedString(forKey: sampleKey, value: nil, table: nil) == "Save")
    }
}

/// The Polish catalog has to cover the English one key for key, keep every format specifier
/// and reach the resource bundle, or the app silently falls back to English.
struct PolishLocalizationTests {
    private static let catalog = LocalizationCatalog.polish

    @Test func catalogsCoverTheSameKeys() throws {
        try Self.catalog.expectSameKeysAsEnglish()
    }

    @Test func everyPolishValueIsTranslated() throws {
        try Self.catalog.expectEveryValueTranslated()
    }

    @Test func polishValuesKeepEveryFormatSpecifier() throws {
        try Self.catalog.expectFormatSpecifiersPreserved()
    }

    @Test func polishCatalogIsBundledAndSelected() throws {
        try Self.catalog.expectBundledAndSelected()
    }
}

/// Every shipped translated `.lproj` catalog must match English key for key, have no empty
/// values, and preserve every `String(format:)` specifier so no language can crash at runtime.
@Suite struct AllLocalizationsTests {
    static let bundledLanguages: [String] = {
        guard let root = LocalizedString.bundle.resourceURL,
              let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return []
        }
        return entries
            .filter { $0.hasSuffix(".lproj") }
            .map { String($0.dropLast(".lproj".count)) }
            .filter { $0 != "en" && $0 != "Base" }
            .sorted()
    }()

    @Test func everyShippedCatalogIsDiscovered() {
        #expect(Self.bundledLanguages.count >= 14)
    }

    @Test(arguments: AllLocalizationsTests.bundledLanguages)
    func translatedCatalogMatchesEnglishKeysAndFormatSpecifiers(language: String) throws {
        let catalog = LocalizationCatalog(
            language: language,
            localeIdentifier: language,
            untranslatedKeys: [],
            sampleKey: "settings.common.save",
            sampleValue: ""
        )
        try catalog.expectSameKeysAsEnglish()
        try catalog.expectFormatSpecifiersPreserved()
        let entries = try catalog.catalog()
        for (key, value) in entries {
            #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "empty \(language) value for \(key)")
        }
    }

    @Test func formatArgumentsValidatesOrderConflictsAndMixing() throws {
        // Legal positional reorder passes.
        #expect(try LocalizationCatalog.formatArguments(in: "%1$@ %2$lld")
            == LocalizationCatalog.formatArguments(in: "%2$lld %1$@"))
        // Non-positional matching positional passes.
        #expect(try LocalizationCatalog.formatArguments(in: "%@ %lld")
            == LocalizationCatalog.formatArguments(in: "%2$lld %1$@"))
        // Swapped non-positional different types must differ.
        #expect(try LocalizationCatalog.formatArguments(in: "%@ %lld")
            != LocalizationCatalog.formatArguments(in: "%lld %@"))
        // Index gaps must not collapse to dense indices.
        #expect(try LocalizationCatalog.formatArguments(in: "%1$@ %3$@")
            != LocalizationCatalog.formatArguments(in: "%1$@ %2$@"))
        // Escaped percent signs are ignored.
        #expect(try LocalizationCatalog.formatArguments(in: "100%% %@") == [1: "%@"])
        // Conflicting types for the same positional index throw.
        #expect(throws: LocalizationCatalog.FormatSpecifierError.self) {
            _ = try LocalizationCatalog.formatArguments(in: "%1$@ %1$lld")
        }
        // Mixing positional and non-positional specifiers throws.
        #expect(throws: LocalizationCatalog.FormatSpecifierError.self) {
            _ = try LocalizationCatalog.formatArguments(in: "%1$@ %lld")
        }
    }
}
