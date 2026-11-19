import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose member-side onboarding submission fails on demand, so the error path
/// is reachable.
private actor OnboardingSubmitFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func guildOnboarding(guild: Snowflake) async throws -> GuildOnboarding? {
        try await base.guildOnboarding(guild: guild)
    }
    func submitGuildOnboarding(guild: Snowflake, answers: OnboardingAnswers) async throws {
        throw DiscordServiceError.sendFailed("onboarding unavailable")
    }
}

@MainActor @Suite struct MemberOnboardingTests {
    private let firstPrompt: Snowflake = 0x0B0A_0000_0000_0001
    private let secondPrompt: Snowflake = 0x0B0A_0000_0000_0002
    private let chatting: Snowflake = 0x0B0A_0000_0000_0011
    private let building: Snowflake = 0x0B0A_0000_0000_0012
    private let friend: Snowflake = 0x0B0A_0000_0000_0021
    private let search: Snowflake = 0x0B0A_0000_0000_0022

    /// The two prompts the mock seeds on the first guild: one required single-select, one
    /// optional multi-select.
    private func seededForm() -> GuildOnboarding {
        GuildOnboarding(
            guildID: 1,
            enabled: true,
            prompts: [
                OnboardingPrompt(
                    id: firstPrompt, title: "What brings you here?",
                    singleSelect: true, required: true, inOnboarding: true,
                    options: [
                        OnboardingPromptOption(id: chatting, title: "Chatting",
                                               description: "Join the conversation"),
                        OnboardingPromptOption(id: building, title: "Building",
                                               description: "Follow the project"),
                    ]),
                OnboardingPrompt(
                    id: secondPrompt, title: "How did you find us?",
                    singleSelect: false, required: false, inOnboarding: true,
                    options: [
                        OnboardingPromptOption(id: friend, title: "A friend",
                                               description: "Someone sent me an invite"),
                        OnboardingPromptOption(id: search, title: "Search",
                                               description: "I found the server while browsing"),
                    ]),
            ])
    }

    // MARK: - Building the answers

    @Test func buildKeepsOnlyTheChosenOptions() {
        let form = seededForm()
        let answers = OnboardingAnswers.build(form: form, selections: [
            firstPrompt: [chatting],
            secondPrompt: [friend, search],
        ])
        #expect(answers.answers.count == 2)
        #expect(answers.answers[0].promptID == firstPrompt)
        #expect(answers.answers[0].optionIDs == [chatting])
        #expect(answers.answers[1].promptID == secondPrompt)
        #expect(answers.answers[1].optionIDs == [friend, search])
        #expect(answers.validationFailure(for: form) == nil)
    }

    @Test func buildDropsAPromptWithNothingSelected() {
        let form = seededForm()
        let answers = OnboardingAnswers.build(form: form, selections: [firstPrompt: [building]])
        #expect(answers.answers.count == 1, "the skipped optional prompt is left out")
        #expect(answers.answers[0].promptID == firstPrompt)
        #expect(answers.validationFailure(for: form) == nil)
    }

    @Test func buildIgnoresAPromptOutsideOnboarding() {
        var form = seededForm()
        form.prompts[1].inOnboarding = false
        let answers = OnboardingAnswers.build(form: form, selections: [
            firstPrompt: [chatting],
            secondPrompt: [friend],
        ])
        #expect(answers.answers.count == 1)
        #expect(answers.answers[0].promptID == firstPrompt)
    }

    // MARK: - Validation

    @Test func validationRejectsAMissingRequiredPrompt() {
        let form = seededForm()
        let answers = OnboardingAnswers.build(form: form, selections: [secondPrompt: [friend]])
        #expect(answers.validationFailure(for: form)
                == .requiredPromptUnanswered("What brings you here?"))
    }

    @Test func validationRejectsTwoOptionsOnASingleSelectPrompt() {
        let form = seededForm()
        let answers = OnboardingAnswers(answers: [
            .init(promptID: firstPrompt, optionIDs: [chatting, building]),
        ])
        #expect(answers.validationFailure(for: form) == .tooManyOptions("What brings you here?"))
    }

    @Test func validationRejectsAnUnknownPromptAndAnUnknownOption() {
        let form = seededForm()
        #expect(OnboardingAnswers(answers: [.init(promptID: 999, optionIDs: [chatting])])
            .validationFailure(for: form) == .unknownPrompt)
        #expect(OnboardingAnswers(answers: [.init(promptID: firstPrompt, optionIDs: [999])])
            .validationFailure(for: form) == .unknownOption("What brings you here?"))
    }

    @Test func validationRejectsAFormWithNothingToAnswer() {
        let form = GuildOnboarding(guildID: 1, enabled: true)
        #expect(OnboardingAnswers().validationFailure(for: form) == .noPrompts)
    }

    @Test func unansweredRequiredNamesWhatIsStillMissing() {
        let form = seededForm()
        let empty = OnboardingAnswers.build(form: form, selections: [:])
        #expect(empty.unansweredRequired(in: form).map(\.title) == ["What brings you here?"])
        let complete = OnboardingAnswers.build(form: form, selections: [firstPrompt: [chatting]])
        #expect(complete.unansweredRequired(in: form).isEmpty)
    }

    @Test func validationMessagesResolveThroughTheCatalog() {
        let form = seededForm()
        let failure = OnboardingAnswers.build(form: form, selections: [:])
            .validationFailure(for: form)
        let message = try? #require(failure?.message)
        #expect(message?.contains("What brings you here?") == true,
                "the message names the prompt instead of a key")
        #expect(message?.hasPrefix("members.") == false, "the key resolved")
    }

    // MARK: - Submitting

    @Test func submitSendsTheAnswersAndMarksTheMemberOnboarded() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().first?.allGuilds.first?.id)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        await model.select(scope: .guild(guild))
        await model.refreshMembers()
        await model.loadOnboarding(guild: guild)
        let form = try #require(model.onboardingByGuild[guild])
        let answers = OnboardingAnswers.build(form: form, selections: [firstPrompt: [chatting]])

        #expect(await model.submitOnboarding(answers, guild: guild))
        #expect(model.onboardingSubmitError == nil)
        #expect(await mock.onboardingSubmissions[guild] == answers)

        let me = try #require(model.currentUser?.id)
        let member = try #require(model.membersByGuild[guild]?.first { $0.id == me })
        #expect(member.flags & MemberFlags.completedOnboarding != 0,
                "the local member is marked onboarded so the prompt does not reappear")
        #expect(member.flags & MemberFlags.startedOnboarding != 0)
    }

    @Test func submitRefusesAnInvalidAnswerBeforeTheService() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().first?.allGuilds.first?.id)
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        await model.loadOnboarding(guild: guild)

        // The required prompt is left unanswered, so nothing reaches the service.
        #expect(await model.submitOnboarding(OnboardingAnswers(), guild: guild) == false)
        #expect(model.onboardingSubmitError != nil)
        #expect(await mock.onboardingSubmissions[guild] == nil)
    }

    @Test func submitReportsAServiceFailureAndClearsItOnTheNextSuccess() async throws {
        let failing = OnboardingSubmitFailingService()
        let guild = try #require(try await failing.guilds().first?.allGuilds.first?.id)
        let model = AppModel(service: failing, persistsAppearance: false)
        await model.bootstrap()
        await model.loadOnboarding(guild: guild)
        let form = try #require(model.onboardingByGuild[guild])
        let answers = OnboardingAnswers.build(form: form, selections: [firstPrompt: [chatting]])

        #expect(await model.submitOnboarding(answers, guild: guild) == false)
        #expect(model.onboardingSubmitError != nil)
        #expect(model.isSubmittingOnboarding == false, "the flag is cleared on the failure path")
    }

    @Test func submitRejectsAZeroGuild() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        #expect(await model.submitOnboarding(OnboardingAnswers(), guild: 0) == false)
        #expect(model.onboardingSubmitError != nil)
    }

    // MARK: - Reopening the form

    @Test func aSubmittedAnswerComesBackAsTheFormsResponses() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().first?.allGuilds.first?.id)
        let form = try #require(try await mock.guildOnboarding(guild: guild))
        #expect(form.responses.isEmpty, "nothing is picked before the member answers")

        try await mock.submitGuildOnboarding(
            guild: guild,
            answers: OnboardingAnswers.build(form: form, selections: [
                firstPrompt: [building],
                secondPrompt: [friend, search],
            ]))

        let reopened = try #require(try await mock.guildOnboarding(guild: guild))
        #expect(Set(reopened.responses) == [building, friend, search],
                "a reopened sheet can restore the earlier picks")
    }

    @Test func theMockRefusesAnAnswerTheFormDoesNotOffer() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().first?.allGuilds.first?.id)
        await #expect(throws: DiscordServiceError.self) {
            try await mock.submitGuildOnboarding(
                guild: guild,
                answers: OnboardingAnswers(answers: [.init(promptID: 999, optionIDs: [chatting])]))
        }
        #expect(await mock.onboardingSubmissions[guild] == nil)
    }

    @Test func theMockRefusesAGuildWithoutOnboarding() async throws {
        let mock = MockDiscordClient()
        let all = try await mock.guilds().flatMap(\.allGuilds)
        let other = try #require(all.dropFirst().first)
        await #expect(throws: DiscordServiceError.self) {
            try await mock.submitGuildOnboarding(guild: other.id, answers: OnboardingAnswers())
        }
    }

    @Test func protocolDefaultThrows() async throws {
        await #expect(throws: MessageSearchError.notImplemented) {
            try await BareOnboardingSubmitService().submitGuildOnboarding(
                guild: 1, answers: OnboardingAnswers())
        }
    }
}

/// A service that implements only the required methods, so the protocol's own default for the
/// member-side submission is the one under test.
private struct BareOnboardingSubmitService: DiscordClientService {
    func currentUser() async throws -> User {
        User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0)
    }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}
