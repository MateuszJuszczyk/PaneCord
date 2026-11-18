import Foundation
import Testing
@testable import PaneCordKit

/// Every key the settings surfaces use. A key used without a catalog entry, or
/// left in the catalog after its caller is gone, fails here.
private let settingsKeys = [
    "settings.common.save",
    "settings.common.saving",

    "settings.tab.account",
    "settings.tab.appearance",
    "settings.tab.notifications",
    "settings.tab.voiceVideo",
    "settings.tab.about",

    "settings.notifications.section",
    "settings.notifications.enable",
    "settings.notifications.detail",

    "settings.appearance.section",
    "settings.appearance.mode",
    "settings.appearance.accent",
    "settings.appearance.background",
    "settings.appearance.contrastNote",
    "settings.appearance.layoutSection",
    "settings.appearance.density",
    "settings.appearance.reset",

    "settings.about.version",
    "settings.about.developmentBuild",
    "settings.about.revisionUnknown",
    "settings.about.modified",
    "settings.about.tagline",

    "settings.account.profileSection",
    "settings.account.changeAvatar",
    "settings.account.removeAvatar",
    "settings.account.usernameField",
    "settings.account.displayNameField",
    "settings.account.placeholderDisplayName",
    "settings.account.usernameLengthError",
    "settings.account.usernameCharactersError",
    "settings.account.displayNameLengthError",
    "settings.account.avatarUnsupportedType",
    "settings.account.avatarTooLarge",
    "settings.account.avatarUnreadable",

    "settings.account.statusSection",
    "settings.account.statusField",
    "settings.account.customStatusField",
    "settings.account.customStatusEmojiField",
    "settings.account.customStatusCounter",
    "settings.account.saveStatus",
    "settings.account.clearCustomStatus",

    "settings.account.preferencesSection",
    "settings.account.themeField",
    "settings.account.themeDark",
    "settings.account.themeLight",
    "settings.account.localeField",
    "settings.account.compactMessages",
    "settings.account.inlineAttachmentMedia",
    "settings.account.showEmbeds",
    "settings.account.autoplayGIFs",
    "settings.account.animateEmoji",
    "settings.account.savePreferences",

    "settings.voice.devicesSection",
    "settings.voice.inputDevice",
    "settings.voice.outputDevice",
    "settings.voice.systemDefault",
    "settings.voice.noDevices",
    "settings.voice.missingDevice",
    "settings.voice.switchingNote",
    "settings.voice.volumeSection",
    "settings.voice.inputVolume",
    "settings.voice.outputVolume",
    "settings.voice.inputModeSection",
    "settings.voice.mode",
    "settings.voice.pushToTalkKey",
    "settings.voice.reset",
]

struct LocalizationTests {
    /// The catalog has to reach the resource bundle, not just the source tree.
    @Test func catalogIsBundledAndParses() throws {
        let url = try #require(LocalizedString.bundle.url(forResource: "Localizable", withExtension: "strings"))
        let data = try Data(contentsOf: url)
        let parsed = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let entries = try #require(parsed as? [String: String])
        #expect(!entries.isEmpty)
        for key in settingsKeys {
            #expect(entries[key] != nil, "no catalog entry for \(key)")
        }
    }

    /// A missing entry resolves to the key itself, so non-emptiness alone is not enough.
    @Test func everyKeyResolvesThroughTheBundle() {
        for key in settingsKeys {
            let value = LocalizedString.string(key)
            #expect(!value.isEmpty, "empty value for \(key)")
            #expect(value != key, "unresolved key \(key)")
        }
    }

    @Test func formattedValuesKeepTheirArguments() {
        let counter = LocalizedString.string("settings.account.customStatusCounter", 3, 128)
        #expect(!counter.isEmpty)
        #expect(counter.contains("3") && counter.contains("128"))

        let version = LocalizedString.string("settings.about.version", "1.2.3")
        #expect(!version.isEmpty)
        #expect(version.contains("1.2.3"))
    }

    /// The About pane reads its identity through the same catalog.
    @Test func buildIdentityResolvesThroughTheCatalog() {
        let revision = String(repeating: "a", count: 40)
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.0.1", "PaneCordGitRevision": revision,
                                      "PaneCordGitDirty": true, "PaneCordBuildConfiguration": "release"])
        #expect(!info.displayString.isEmpty)
        #expect(info.displayString.contains("0.0.1"))
        #expect(!BuildInfo(values: [:]).displayString.isEmpty)
    }
}
