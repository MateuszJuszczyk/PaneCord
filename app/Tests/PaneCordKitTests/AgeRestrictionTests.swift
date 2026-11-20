import Testing
@testable import PaneCordKit

@Suite struct AgeRestrictionTests {
    private func channel(_ id: Snowflake, nsfw: Bool) -> Channel {
        Channel(id: id, guildID: 1, name: "gated", kind: .text, position: 0, isNSFW: nsfw)
    }

    @Test func anUnreportedFlagAsks() {
        #expect(!AgeRestriction(nil).allowsNSFW)
        #expect(!AgeRestriction(UserSettings()).allowsNSFW)
    }

    @Test func theAccountFlagIsRead() {
        #expect(AgeRestriction(UserSettings(viewNsfwGuilds: true)).allowsNSFW)
        #expect(!AgeRestriction(UserSettings(viewNsfwGuilds: false)).allowsNSFW)
    }

    @Test func anAgeRestrictedChannelAsksWhenTheAccountDoesNotAllowIt() {
        let restriction = AgeRestriction(UserSettings(viewNsfwGuilds: false))
        #expect(restriction.needsConfirmation(channel(7, nsfw: true)))
    }

    @Test func aPlainChannelNeverAsks() {
        let restriction = AgeRestriction(UserSettings(viewNsfwGuilds: false))
        #expect(!restriction.needsConfirmation(channel(7, nsfw: false)))
    }

    @Test func theAccountFlagSkipsTheInterstitial() {
        let restriction = AgeRestriction(UserSettings(viewNsfwGuilds: true))
        #expect(!restriction.needsConfirmation(channel(7, nsfw: true)))
    }

    @Test func anAcknowledgementCoversOnlyItsOwnChannel() {
        let restriction = AgeRestriction(UserSettings(viewNsfwGuilds: false)).acknowledging(7)
        #expect(!restriction.needsConfirmation(channel(7, nsfw: true)))
        #expect(restriction.needsConfirmation(channel(8, nsfw: true)))
    }

    @Test func acknowledgingTwiceIsTheSameValue() {
        let once = AgeRestriction().acknowledging(7)
        #expect(once.acknowledging(7) == once)
    }

    @Test func acknowledgingKeepsTheAccountFlag() {
        let restriction = AgeRestriction(UserSettings(viewNsfwGuilds: true)).acknowledging(7)
        #expect(restriction.allowsNSFW)
        #expect(restriction.acknowledged == [7])
    }
}

@Suite @MainActor struct AgeRestrictionModelTests {
    private func channel(_ id: Snowflake, nsfw: Bool) -> Channel {
        Channel(id: id, guildID: 1, name: "gated", kind: .text, position: 0, isNSFW: nsfw)
    }

    @Test func theModelAsksUntilTheChannelIsAcknowledged() async {
        let model = AppModel(service: MockDiscordClient())
        #expect(model.needsAgeConfirmation(channel(7, nsfw: true)))
        model.acknowledgeAgeRestriction(7)
        #expect(!model.needsAgeConfirmation(channel(7, nsfw: true)))
        #expect(model.needsAgeConfirmation(channel(8, nsfw: true)))
    }

    @Test func theModelNeverAsksForAPlainChannel() async {
        let model = AppModel(service: MockDiscordClient())
        #expect(!model.needsAgeConfirmation(channel(7, nsfw: false)))
    }
}
