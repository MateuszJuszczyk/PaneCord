import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct OnboardingChannelBrowserTests {
    private func channel(_ id: Snowflake, _ name: String, kind: ChannelKind = .text,
                         parent: Snowflake? = nil, position: Int = 0) -> Channel {
        Channel(id: id, guildID: 1, name: name, kind: kind, parentID: parent, position: position)
    }

    private func option(_ id: Snowflake, channels: [Snowflake]) -> OnboardingPromptOption {
        OnboardingPromptOption(id: id, title: "Option \(id)", description: "d", channelIDs: channels)
    }

    private func prompt(_ id: Snowflake, options: [OnboardingPromptOption],
                        inOnboarding: Bool = true) -> OnboardingPrompt {
        OnboardingPrompt(id: id, title: "Prompt \(id)", singleSelect: false, required: false,
                         inOnboarding: inOnboarding, options: options)
    }

    private func form(defaults: [Snowflake] = [], prompts: [OnboardingPrompt]) -> GuildOnboarding {
        GuildOnboarding(guildID: 1, enabled: true, defaultChannelIDs: defaults, prompts: prompts)
    }

    // MARK: - The unlocked set

    @Test func theDefaultsAreUnlockedWithNoSelections() {
        let form = form(defaults: [10, 11], prompts: [])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [:])
        #expect(unlocked == [10, 11])
    }

    @Test func aPickedOptionUnlocksItsChannels() {
        let form = form(defaults: [10], prompts: [prompt(100, options: [option(1000, channels: [20, 21])])])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [100: [1000]])
        #expect(unlocked == [10, 20, 21])
    }

    @Test func anUnpickedOptionUnlocksNothing() {
        let form = form(defaults: [10], prompts: [
            prompt(100, options: [option(1000, channels: [20]), option(1001, channels: [30])])
        ])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [100: [1001]])
        #expect(unlocked == [10, 30])
    }

    @Test func aPromptHiddenFromOnboardingContributesNothing() {
        let form = form(defaults: [], prompts: [
            prompt(100, options: [option(1000, channels: [20])], inOnboarding: false)
        ])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [100: [1000]])
        #expect(unlocked.isEmpty)
    }

    @Test func aPromptWithoutAnIDContributesNothing() {
        let form = form(defaults: [], prompts: [
            OnboardingPrompt(id: nil, title: "Draft", singleSelect: false, required: false,
                             inOnboarding: true, options: [option(1000, channels: [20])])
        ])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [0: [1000]])
        #expect(unlocked.isEmpty)
    }

    @Test func anOptionWithoutAnIDIsNeverPicked() {
        let form = form(defaults: [], prompts: [
            prompt(100, options: [OnboardingPromptOption(id: nil, title: "New", description: "d",
                                                         channelIDs: [20])])
        ])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [100: [0]])
        #expect(unlocked.isEmpty)
    }

    @Test func twoOptionsUnlockTheUnionOfTheirChannels() {
        let form = form(defaults: [], prompts: [
            prompt(100, options: [option(1000, channels: [20]), option(1001, channels: [21])])
        ])
        let unlocked = OnboardingChannelBrowser.unlockedChannelIDs(form: form, selections: [100: [1000, 1001]])
        #expect(unlocked == [20, 21])
    }

    // MARK: - Grouping

    @Test func channelsAreGroupedUnderTheirCategory() {
        let form = form(defaults: [10, 11], prompts: [])
        let channels = [
            channel(1, "General", kind: .category, position: 0),
            channel(10, "welcome", parent: 1, position: 0),
            channel(11, "rules", parent: 1, position: 1)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.count == 1)
        #expect(browser.sections[0].id == 1)
        #expect(browser.sections[0].title == "General")
        #expect(browser.sections[0].channels.map(\.name) == ["welcome", "rules"])
    }

    @Test func uncategorisedChannelsComeFirst() {
        let form = form(defaults: [10, 11], prompts: [])
        let channels = [
            channel(1, "General", kind: .category, position: 0),
            channel(11, "rules", parent: 1, position: 0),
            channel(10, "lobby", position: 5)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.map(\.id) == [nil, 1])
        #expect(browser.sections[0].channels.map(\.name) == ["lobby"])
    }

    @Test func categoriesAreOrderedByPosition() {
        let form = form(defaults: [10, 11], prompts: [])
        let channels = [
            channel(2, "Second", kind: .category, position: 1),
            channel(1, "First", kind: .category, position: 0),
            channel(11, "b", parent: 2, position: 0),
            channel(10, "a", parent: 1, position: 0)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.map(\.title) == ["First", "Second"])
    }

    @Test func channelsInsideASectionAreOrderedByPosition() {
        let form = form(defaults: [10, 11, 12], prompts: [])
        let channels = [
            channel(1, "General", kind: .category, position: 0),
            channel(12, "third", parent: 1, position: 2),
            channel(10, "first", parent: 1, position: 0),
            channel(11, "second", parent: 1, position: 1)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections[0].channels.map(\.name) == ["first", "second", "third"])
    }

    @Test func aCategoryIsNeverARowOfItsOwn() {
        let form = form(defaults: [1, 10], prompts: [])
        let channels = [
            channel(1, "General", kind: .category, position: 0),
            channel(10, "welcome", parent: 1, position: 0)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.flatMap(\.channels).map(\.id) == [10])
    }

    @Test func aThreadIsNeverARow() {
        var thread = channel(10, "a thread", parent: 1, position: 0)
        thread.threadKind = .public
        let form = form(defaults: [10], prompts: [])
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: [thread])
        #expect(browser.isEmpty)
    }

    @Test func aCategoryWithNoUnlockedChannelIsDropped() {
        let form = form(defaults: [10], prompts: [])
        let channels = [
            channel(1, "General", kind: .category, position: 0),
            channel(2, "Empty", kind: .category, position: 1),
            channel(10, "welcome", parent: 1, position: 0),
            channel(11, "locked", parent: 2, position: 0)
        ]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.map(\.title) == ["General"])
    }

    @Test func aLockedChannelIsNotShown() {
        let form = form(defaults: [10], prompts: [])
        let channels = [channel(10, "welcome"), channel(11, "secret")]
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        #expect(browser.sections.flatMap(\.channels).map(\.name) == ["welcome"])
    }

    @Test func aRestrictedDefaultAndSelectedChannelAreHiddenUntilAllowed() {
        let form = form(defaults: [10, 11], prompts: [
            prompt(100, options: [option(1000, channels: [12])])
        ])
        var restrictedDefault = channel(11, "restricted-default")
        restrictedDefault.isNSFW = true
        var restrictedOption = channel(12, "restricted-option")
        restrictedOption.isNSFW = true
        let channels = [channel(10, "welcome"), restrictedDefault, restrictedOption]
        let selections: [Snowflake: Set<Snowflake>] = [100: [1000]]
        let browser = OnboardingChannelBrowser.build(form: form, selections: selections, channels: channels)
        #expect(browser.sections.flatMap(\.channels).map(\.id) == [10])
        #expect(browser.channelCount == 1)

        let acknowledged = OnboardingChannelBrowser.build(form: form, selections: selections, channels: channels,
                                                           ageRestriction: AgeRestriction(acknowledged: [12]))
        #expect(acknowledged.sections.flatMap(\.channels).map(\.id) == [10, 12])

        let allowed = OnboardingChannelBrowser.build(form: form, selections: selections, channels: channels,
                                                      ageRestriction: AgeRestriction(allowsNSFW: true))
        #expect(allowed.sections.flatMap(\.channels).map(\.id) == [10, 11, 12])
    }

    @Test func aVisibleChannelWithAnUnavailableCategoryAppearsUncategorised() {
        let form = form(defaults: [10], prompts: [])
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:],
                                                     channels: [channel(10, "welcome", parent: 99)])
        #expect(browser.sections.map(\.id) == [nil])
        #expect(browser.sections.flatMap(\.channels).map(\.id) == [10])
    }

    @Test func anUnresolvedIDStaysUnlockedButIsNotShown() {
        let form = form(defaults: [10, 99], prompts: [])
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:],
                                                     channels: [channel(10, "welcome")])
        #expect(browser.unlockedChannelIDs == [10, 99])
        #expect(browser.channelCount == 1)
    }

    @Test func anEmptyFormWithNoDefaultsIsEmpty() {
        let browser = OnboardingChannelBrowser.build(form: form(prompts: []), selections: [:],
                                                     channels: [channel(10, "welcome")])
        #expect(browser.isEmpty)
        #expect(browser.channelCount == 0)
        #expect(browser.sections.isEmpty)
    }

    @Test func pickingAnOptionAddsItsChannelsToTheBrowser() {
        let form = form(defaults: [10], prompts: [
            prompt(100, options: [option(1000, channels: [20])])
        ])
        let channels = [channel(10, "welcome"), channel(20, "gaming")]
        let before = OnboardingChannelBrowser.build(form: form, selections: [:], channels: channels)
        let after = OnboardingChannelBrowser.build(form: form, selections: [100: [1000]], channels: channels)
        #expect(before.channelCount == 1)
        #expect(after.channelCount == 2)
        #expect(after.sections.flatMap(\.channels).map(\.name) == ["welcome", "gaming"])
    }

    @Test func aVoiceChannelIsShownLikeAnyOther() {
        let form = form(defaults: [10], prompts: [])
        let browser = OnboardingChannelBrowser.build(form: form, selections: [:],
                                                     channels: [channel(10, "Lounge", kind: .voice)])
        #expect(browser.sections[0].channels.map(\.kind) == [.voice])
    }
}
