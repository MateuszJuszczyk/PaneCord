import Foundation
import Testing
@testable import PaneCordKit

/// A mock account whose screening submission always fails, so the prompt's error path is
/// reachable without a second service implementation.
private actor ScreeningFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func guildRoles(guild: Snowflake) async throws -> [Role] { try await base.guildRoles(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func submitMembershipScreening(guild: Snowflake, submission: ScreeningSubmission) async throws {
        throw DiscordServiceError.sendFailed("screening unavailable")
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

/// A model already scoped to the first guild, with its member list loaded.
@MainActor
private func scopedModel(_ service: DiscordClientService) async throws -> (AppModel, Snowflake) {
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(guild))
    await model.refreshMembers()
    return (model, guild)
}

private func seededForm() -> MembershipScreening {
    MembershipScreening(
        guildID: 1, version: 3, description: "Read the rules",
        fields: [ScreeningField(kind: .terms, label: "I have read the rules", required: true),
                 ScreeningField(kind: .textInput, label: "How did you find us?", required: false,
                                placeholder: "Optional")])
}

// MARK: - Building a submission

@Test func buildAnswersATickedTermsRowWithTrue() {
    let submission = ScreeningSubmission.build(
        screening: seededForm(), terms: ["I have read the rules": true], texts: [:])
    #expect(submission.version == 3)
    #expect(submission.answers == [ScreeningAnswer(label: "I have read the rules", value: "true")])
}

@Test func buildLeavesAnUntickedTermsRowOut() {
    let submission = ScreeningSubmission.build(
        screening: seededForm(), terms: ["I have read the rules": false], texts: [:])
    #expect(submission.answers.isEmpty)
    #expect(submission.validationFailure == .noAnswers)
}

@Test func buildTrimsATextAnswerAndDropsAnEmptyOne() {
    let form = seededForm()
    let trimmed = ScreeningSubmission.build(
        screening: form, terms: [:], texts: ["How did you find us?": "  a friend  "])
    #expect(trimmed.answers == [ScreeningAnswer(label: "How did you find us?", value: "a friend")])

    let blank = ScreeningSubmission.build(
        screening: form, terms: [:], texts: ["How did you find us?": "   "])
    #expect(blank.answers.isEmpty)
}

@Test func buildKeepsTheFormOrder() {
    let submission = ScreeningSubmission.build(
        screening: seededForm(),
        terms: ["I have read the rules": true],
        texts: ["How did you find us?": "search"])
    #expect(submission.answers.map(\.label) == ["I have read the rules", "How did you find us?"])
}

// MARK: - Validation

@Test func aSubmissionWithoutAVersionIsAFailure() {
    let submission = ScreeningSubmission(version: 0, answers: [ScreeningAnswer(label: "a", value: "b")])
    #expect(submission.validationFailure == .noVersion)
}

@Test func aSubmissionWithoutAnswersIsAFailure() {
    #expect(ScreeningSubmission(version: 1).validationFailure == .noAnswers)
}

@Test func tooManyAnswersIsAFailure() {
    let answers = (0..<6).map { ScreeningAnswer(label: "f\($0)", value: "v") }
    #expect(ScreeningSubmission(version: 1, answers: answers).validationFailure == .tooManyAnswers)
    #expect(ScreeningSubmission(version: 1, answers: Array(answers.prefix(5))).validationFailure == nil)
}

@Test func aBlankLabelIsAFailure() {
    let submission = ScreeningSubmission(version: 1, answers: [ScreeningAnswer(label: "  ", value: "v")])
    #expect(submission.validationFailure == .labelRequired)
}

@Test func aLongLabelIsAFailure() {
    let label = String(repeating: "a", count: ScreeningSubmission.Limits.labelLength + 1)
    let submission = ScreeningSubmission(version: 1, answers: [ScreeningAnswer(label: label, value: "v")])
    #expect(submission.validationFailure == .labelTooLong)
}

@Test func twoAnswersWithTheSameLabelAreAFailure() {
    let submission = ScreeningSubmission(version: 1, answers: [
        ScreeningAnswer(label: "Rules", value: "true"),
        ScreeningAnswer(label: " Rules ", value: "true"),
    ])
    #expect(submission.validationFailure == .duplicateLabel("Rules"))
}

@Test func aLongAnswerIsAFailure() {
    let value = String(repeating: "a", count: ScreeningSubmission.Limits.answerLength + 1)
    let submission = ScreeningSubmission(version: 1, answers: [ScreeningAnswer(label: "Rules", value: value)])
    #expect(submission.validationFailure == .answerTooLong("Rules"))
}

@Test func aControlCharacterInALabelIsAFailure() {
    let submission = ScreeningSubmission(version: 1, answers: [
        ScreeningAnswer(label: "Rules\u{0}", value: "yes"),
    ])
    #expect(submission.validationFailure == .controlCharacter)
}

/// The core checks control characters on the label only, so the prompt must not be
/// stricter than the service it guards.
@Test func aControlCharacterInAnAnswerIsAccepted() {
    let submission = ScreeningSubmission(version: 1, answers: [
        ScreeningAnswer(label: "Rules", value: "yes\u{0}"),
    ])
    #expect(submission.validationFailure == nil)
}

@Test func aNewlineIsAllowedInAnAnswer() {
    let submission = ScreeningSubmission(version: 1, answers: [
        ScreeningAnswer(label: "Rules", value: "line one\nline two"),
    ])
    #expect(submission.validationFailure == nil)
}

@Test func everyFailureHasAMessage() {
    let failures: [ScreeningSubmission.ValidationFailure] = [
        .noVersion, .noAnswers, .tooManyAnswers, .labelRequired, .labelTooLong,
        .duplicateLabel("Rules"), .answerTooLong("Rules"), .controlCharacter,
    ]
    for failure in failures {
        #expect(!failure.message.isEmpty)
    }
    #expect(ScreeningSubmission.ValidationFailure.duplicateLabel("Rules").message.contains("Rules"))
    #expect(ScreeningSubmission.ValidationFailure.answerTooLong("Rules").message.contains("Rules"))
}

// MARK: - Missing required fields

@Test func missingRequiredNamesEveryUnansweredRequiredField() {
    let form = seededForm()
    let empty = ScreeningSubmission(version: 3)
    #expect(empty.missingRequired(in: form) == ["I have read the rules"])

    let answered = ScreeningSubmission(
        version: 3, answers: [ScreeningAnswer(label: "I have read the rules", value: "true")])
    #expect(answered.missingRequired(in: form).isEmpty)
}

@Test func missingRequiredIgnoresAnOptionalField() {
    let form = MembershipScreening(
        guildID: 1, version: 1,
        fields: [ScreeningField(kind: .textInput, label: "Anything else?", required: false)])
    #expect(ScreeningSubmission(version: 1).missingRequired(in: form).isEmpty)
}

// MARK: - Member flags

@Test func aMemberIsScreenedByEitherFlag() {
    let user = User(id: 1, username: "me", displayName: "Me", avatarHue: 0.5)
    #expect(Member(user: user, roles: [], flags: 0).hasCompletedScreening == false)
    #expect(Member(user: user, roles: [], flags: MemberFlags.didRejoin).hasCompletedScreening == false)
    #expect(Member(user: user, roles: [], flags: MemberFlags.completedOnboarding).hasCompletedScreening)
    #expect(Member(user: user, roles: [], flags: MemberFlags.bypassesVerification).hasCompletedScreening)
    #expect(Member(user: user, roles: [],
                   flags: MemberFlags.completedOnboarding | MemberFlags.bypassesVerification)
        .hasCompletedScreening)
}

// MARK: - The mock

@Test func theMockAcceptsAValidSubmission() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let form = try await service.membershipScreening(guild: guild)
    let submission = ScreeningSubmission.build(
        screening: form, terms: [form.fields[0].label: true], texts: [:])
    try await service.submitMembershipScreening(guild: guild, submission: submission)
}

@Test func theMockRefusesAStaleVersion() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let form = try await service.membershipScreening(guild: guild)
    let submission = ScreeningSubmission(
        version: form.version + 1,
        answers: [ScreeningAnswer(label: form.fields[0].label, value: "true")])
    await #expect(throws: DiscordServiceError.self) {
        try await service.submitMembershipScreening(guild: guild, submission: submission)
    }
}

@Test func theMockRefusesAnUnansweredRequiredField() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    let form = try await service.membershipScreening(guild: guild)
    let submission = ScreeningSubmission(
        version: form.version,
        answers: [ScreeningAnswer(label: form.fields[1].label, value: "search")])
    await #expect(throws: DiscordServiceError.self) {
        try await service.submitMembershipScreening(guild: guild, submission: submission)
    }
}

@Test func theMockRefusesAnInvalidSubmission() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    await #expect(throws: DiscordServiceError.self) {
        try await service.submitMembershipScreening(guild: guild, submission: ScreeningSubmission(version: 1))
    }
}

// MARK: - The prompt

@MainActor
@Test func thePromptOpensForAGuildWithAForm() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    // Selecting the guild already asks, so the prompt is open before the explicit check.
    #expect(model.screeningPromptGuild == guild)
    model.dismissScreeningPrompt()
    #expect(model.screeningPromptGuild == nil)

    await model.checkScreeningPrompt(guild: guild)
    #expect(model.screeningPromptGuild == guild)
    #expect(model.screeningByGuild[guild]?.fields.isEmpty == false)
}

@MainActor
@Test func thePromptStaysClosedForAGuildWithoutAForm() async throws {
    let service = MockDiscordClient()
    let guilds = try await service.guilds().flatMap(\.allGuilds)
    let other = try #require(guilds.dropFirst().first?.id)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(other))
    await model.checkScreeningPrompt(guild: other)
    #expect(model.screeningPromptGuild == nil)
    #expect(model.screeningByGuild[other]?.fields.isEmpty == true)
    #expect(guilds.first?.id != other)
}

@MainActor
@Test func thePromptStaysClosedForAZeroGuild() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    await model.checkScreeningPrompt(guild: 0)
    #expect(model.screeningPromptGuild == nil)
}

@MainActor
@Test func dismissingThePromptClearsIt() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    await model.checkScreeningPrompt(guild: guild)
    #expect(model.screeningPromptGuild == guild)
    model.dismissScreeningPrompt()
    #expect(model.screeningPromptGuild == nil)
    #expect(model.screeningSubmitError == nil)
}

@MainActor
@Test func submittingClearsThePromptAndMarksTheMemberScreened() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    await model.checkScreeningPrompt(guild: guild)
    let form = try #require(model.screeningByGuild[guild])
    let submission = ScreeningSubmission.build(
        screening: form, terms: [form.fields[0].label: true], texts: [:])

    #expect(await model.submitScreening(submission, guild: guild))
    #expect(model.screeningPromptGuild == nil)
    #expect(model.screeningSubmitError == nil)
    #expect(model.isSubmittingScreening == false)

    let me = try #require(model.membersByGuild[guild]?.first { $0.id == model.currentUser?.id })
    #expect(me.hasCompletedScreening)
    #expect(me.flags & MemberFlags.completedOnboarding != 0)
}

@MainActor
@Test func aScreenedMemberIsNotPromptedAgain() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    await model.checkScreeningPrompt(guild: guild)
    let form = try #require(model.screeningByGuild[guild])
    #expect(await model.submitScreening(
        ScreeningSubmission.build(screening: form, terms: [form.fields[0].label: true], texts: [:]),
        guild: guild))

    await model.checkScreeningPrompt(guild: guild)
    #expect(model.screeningPromptGuild == nil)
}

@MainActor
@Test func anInvalidSubmissionNeverReachesTheService() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    await model.checkScreeningPrompt(guild: guild)
    #expect(await model.submitScreening(ScreeningSubmission(version: 1), guild: guild) == false)
    #expect(model.screeningSubmitError != nil)
    #expect(model.screeningPromptGuild == guild)
}

@MainActor
@Test func aZeroGuildIsRejectedForASubmission() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    let submission = ScreeningSubmission(version: 1, answers: [ScreeningAnswer(label: "a", value: "b")])
    #expect(await model.submitScreening(submission, guild: 0) == false)
    #expect(model.screeningSubmitError != nil)
}

@MainActor
@Test func aFailingServiceReportsAnErrorAndKeepsThePrompt() async throws {
    let service = ScreeningFailingService()
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    model.dismissScreeningPrompt()

    let submission = ScreeningSubmission(version: 1, answers: [ScreeningAnswer(label: "Rules", value: "true")])
    #expect(await model.submitScreening(submission, guild: guild) == false)
    #expect(model.screeningSubmitError != nil)
    #expect(model.isSubmittingScreening == false)
}

/// Returns a screening form with a required field for every guild.
private actor ScreeningFormService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func membershipScreening(guild: Snowflake) async throws -> MembershipScreening { seededForm() }
}

@MainActor @Test func aScreeningReadFinishingAfterLeavingTheGuildDoesNotPrompt() async throws {
    let service = ScreeningFormService()
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    model.scope = .guild(guild)
    await model.checkScreeningPrompt(guild: guild)
    #expect(model.screeningPromptGuild == guild)

    // The same read, but the user has moved on to Home before it answers.
    let left = AppModel(service: service, persistsAppearance: false)
    left.scope = .home
    await left.checkScreeningPrompt(guild: guild)
    #expect(left.screeningPromptGuild == nil)
}
