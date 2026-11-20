import Testing
@testable import PaneCordKit

@Suite struct MessageDisplayPreferencesTests {
    @Test func defaultsMatchTheOfficialClient() {
        let display = MessageDisplayPreferences()
        #expect(display.showsEmbeds)
        #expect(display.showsInlineMedia)
        #expect(display.playsGIFs)
        #expect(display.animatesEmoji)
    }

    @Test func missingSettingsKeepTheDefaults() {
        let display = MessageDisplayPreferences(nil)
        #expect(display == MessageDisplayPreferences())
    }

    @Test func emptySettingsKeepTheDefaults() {
        let display = MessageDisplayPreferences(UserSettings())
        #expect(display == MessageDisplayPreferences())
    }

    @Test func eachFieldIsReadFromTheAccount() {
        let display = MessageDisplayPreferences(UserSettings(inlineAttachmentMedia: false, renderEmbeds: false,
                                                             gifAutoPlay: false, animateEmoji: false))
        #expect(!display.showsEmbeds)
        #expect(!display.showsInlineMedia)
        #expect(!display.playsGIFs)
        #expect(!display.animatesEmoji)
    }

    @Test func fieldsAreReadIndependently() {
        let display = MessageDisplayPreferences(UserSettings(renderEmbeds: false, gifAutoPlay: false))
        #expect(!display.showsEmbeds)
        #expect(display.showsInlineMedia)
        #expect(!display.playsGIFs)
        #expect(display.animatesEmoji)
    }

    @Test func explicitTrueIsNotOverriddenByTheDefault() {
        let display = MessageDisplayPreferences(UserSettings(inlineAttachmentMedia: true, renderEmbeds: true,
                                                             gifAutoPlay: true, animateEmoji: true))
        #expect(display == MessageDisplayPreferences())
    }

    @Test func compactModeIsNotPartOfTheContentPreferences() {
        // Compact rows are the local `Density` setting; the account flag is not read here.
        let display = MessageDisplayPreferences(UserSettings(messageDisplayCompact: true))
        #expect(display == MessageDisplayPreferences())
    }
}

@Suite struct RowLayoutKeyTests {
    @Test func densityChangesTheKey() {
        #expect(RowLayoutKey(density: .cozy) != RowLayoutKey(density: .compact))
    }

    @Test func hidingEmbedsChangesTheKey() {
        let shown = RowLayoutKey(density: .cozy, showsEmbeds: true)
        let hidden = RowLayoutKey(density: .cozy, showsEmbeds: false)
        #expect(shown != hidden)
    }

    @Test func hidingInlineMediaChangesTheKey() {
        let shown = RowLayoutKey(density: .cozy, showsInlineMedia: true)
        let hidden = RowLayoutKey(density: .cozy, showsInlineMedia: false)
        #expect(shown != hidden)
    }

    @Test func animationFlagsDoNotChangeTheKey() {
        // Playing a GIF or an emoji does not change a row's height, so it must not force
        // a re-measure.
        let still = RowLayoutKey(density: .cozy, display: MessageDisplayPreferences(playsGIFs: false, animatesEmoji: false))
        let playing = RowLayoutKey(density: .cozy, display: MessageDisplayPreferences())
        #expect(still == playing)
    }

    @Test func keyFollowsTheDisplayPreferences() {
        let display = MessageDisplayPreferences(showsEmbeds: false, showsInlineMedia: false)
        let key = RowLayoutKey(density: .roomy, display: display)
        #expect(key.density == .roomy)
        #expect(!key.showsEmbeds)
        #expect(!key.showsInlineMedia)
    }

    @Test func rowContextDerivesItsKeyFromDensityAndDisplay() {
        let context = RowContext(density: .compact, accent: .system, meID: nil, roleColors: [:], displayNames: [:],
                                 display: MessageDisplayPreferences(showsEmbeds: false))
        #expect(context.layoutKey == RowLayoutKey(density: .compact, showsEmbeds: false, showsInlineMedia: true))
    }

    @Test func rowContextDefaultsToShowingEverything() {
        let context = RowContext(density: .cozy, accent: .system, meID: nil, roleColors: [:], displayNames: [:])
        #expect(context.display == MessageDisplayPreferences())
        #expect(context.layoutKey == RowLayoutKey(density: .cozy))
    }
}
