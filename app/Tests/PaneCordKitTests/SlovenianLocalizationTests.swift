import Foundation
import Testing
@testable import PaneCordKit

/// The Slovenian catalog has to cover the English one key for key, keep every format specifier
/// and reach the resource bundle, or the app silently falls back to English.
struct SlovenianLocalizationTests {
    private static let catalog = LocalizationCatalog(
        language: "sl",
        localeIdentifier: "sl-SI",
        untranslatedKeys: [
            // Badges and values that are only format specifiers or symbols.
            "chat.row.botBadge",
            "members.list.botBadge",
            "profile.botBadge",
            "sessions.botBadge",
            "chat.embed.gif",
            "chat.reaction.label",
            "members.audit.actorTarget",
            "members.audit.changeArrow",
            "members.audit.missingValue",
            "members.events.summary",
            "members.list.bulkDurationDays",
            "members.list.bulkDurationHours",
            "members.list.bulkDurationMinutes",
            "members.list.sectionHeader",
            "members.soundboard.volumeValue",
            "members.welcome.counter",
            "settings.voice.ptt.milliseconds",
            "settings.voice.sensitivity.decibels",
            "voice.connection.pingValue",
            "voice.screen.quality.fps",
            "voice.screen.quality.lines",

            // Discord syntax, acronyms, and brand/feature names.
            "activity.custom.section",
            "chat.row.tts",
            "members.audit.change.nsfw",
            "members.automod.title",
            "orbs.balance",
            "pulse.title",
            "quests.orbs",
            "search.suggestion.date",
            "sidebar.title.automod",

            // Words Slovenian spells the same as English.
            "chat.announcement.kind.video",
            "chat.composer.emojiSuggestion",
            "chat.emoji.emojiLabel",
            "chat.emoji.tabEmoji",
            "emoji.details.static",
            "forum.tags.emojiField",
            "members.emoji.title",
            "members.requests.statusField",
            "members.soundboard.emojiField",
            "members.welcome.emojiField",
            "menubar.status",
            "serverProfile.avatar",
            "settings.account.customStatusEmojiField",
            "settings.account.statusField",
            "settings.account.statusSection",
            "sidebar.channelKind.forum",
            "sidebar.title.emoji",
            "voice.connection.ping",
        ],
        sampleKey: "settings.common.save",
        sampleValue: "Shrani"
    )

    @Test func catalogsCoverTheSameKeys() throws {
        try Self.catalog.expectSameKeysAsEnglish()
    }

    @Test func everySlovenianValueIsTranslated() throws {
        try Self.catalog.expectEveryValueTranslated()
    }

    @Test func slovenianValuesKeepEveryFormatSpecifier() throws {
        try Self.catalog.expectFormatSpecifiersPreserved()
    }

    @Test func slovenianCatalogIsBundledAndSelected() throws {
        try Self.catalog.expectBundledAndSelected()
    }
}
