import Testing
@testable import PaneCordKit

@MainActor
struct MembershipScreeningTests {
    private func firstGuild(_ service: MockDiscordClient) async throws -> Snowflake {
        try #require(try await service.guilds().first?.allGuilds.first).id
    }

    @Test func theMockSeedsAFormOnTheFirstGuildOnly() async throws {
        let service = MockDiscordClient()
        let guild = try await firstGuild(service)
        let form = try await service.membershipScreening(guild: guild)
        #expect(form.version == 1)
        #expect(form.fields.count == 2)
        #expect(form.fields[0].kind == .terms)
        #expect(form.fields[1].kind == .textInput)
        // The mock seeds one guild, so the empty form is only reachable through an unknown id.
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.membershipScreening(guild: 999)
        }
    }

    @Test func savingReplacesTheWholeFormAndBumpsTheVersion() async throws {
        let service = MockDiscordClient()
        let guild = try await firstGuild(service)
        let saved = try await service.modifyMembershipScreening(
            guild: guild, description: "New rules",
            fields: [ScreeningField(kind: .terms, label: "I agree", required: true)])
        #expect(saved.version == 2)
        #expect(saved.description == "New rules")
        #expect(saved.fields.count == 1)
        #expect(try await service.membershipScreening(guild: guild).fields.count == 1)
    }

    @Test func theMockRefusesAFormTheCoreWouldReject() async throws {
        let service = MockDiscordClient()
        let guild = try await firstGuild(service)
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.modifyMembershipScreening(guild: guild, description: nil, fields: [])
        }
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.modifyMembershipScreening(
                guild: guild, description: nil,
                fields: [ScreeningField(kind: .terms, label: " ", required: true)])
        }
    }

    @Test func anEmptyFormIsAFailure() {
        #expect(MembershipScreening(guildID: 1).validationFailure == .noFields)
    }

    @Test func tooManyFieldsIsAFailure() {
        let fields = (0..<6).map { ScreeningField(label: "f\($0)") }
        #expect(MembershipScreening(guildID: 1, fields: fields).validationFailure == .tooManyFields)
        #expect(MembershipScreening(guildID: 1, fields: Array(fields.prefix(5))).validationFailure == nil)
    }

    @Test func aBlankLabelIsAFailure() {
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(label: "  ")]).validationFailure == .labelRequired)
    }

    @Test func aLongLabelIsAFailure() {
        let long = String(repeating: "a", count: MembershipScreening.Limits.labelLength + 1)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(label: long)]).validationFailure == .labelTooLong)
        let exact = String(repeating: "a", count: MembershipScreening.Limits.labelLength)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(label: exact)]).validationFailure == nil)
    }

    @Test func aLongDescriptionIsAFailure() {
        let long = String(repeating: "d", count: MembershipScreening.Limits.descriptionLength + 1)
        #expect(MembershipScreening(guildID: 1, description: long,
                                    fields: [ScreeningField(label: "ok")]).validationFailure == .descriptionTooLong)
    }

    @Test func aNewlineIsAllowedButOtherControlCharactersAreNot() {
        #expect(MembershipScreening(guildID: 1, description: "one\ntwo",
                                    fields: [ScreeningField(label: "ok")]).validationFailure == nil)
        #expect(MembershipScreening(guildID: 1, description: "one\u{7}two",
                                    fields: [ScreeningField(label: "ok")]).validationFailure == .controlCharacter)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(label: "a\u{0}b")]).validationFailure == .controlCharacter)
    }

    @Test func aTermsFieldCannotCarryAPlaceholderOrChoices() {
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .terms, label: "ok",
                                                                        placeholder: "p")]).validationFailure == .termsWithPlaceholder)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .terms, label: "ok",
                                                                        choices: ["a"])]).validationFailure == .termsWithChoices)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .textInput, label: "ok",
                                                                        placeholder: "p", choices: ["a"])]).validationFailure == nil)
    }

    @Test func choicesAreChecked() {
        let many = (0..<11).map { "c\($0)" }
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .textInput, label: "ok",
                                                                        choices: many)]).validationFailure == .tooManyChoices)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .textInput, label: "ok",
                                                                        choices: ["a", " "])]).validationFailure == .choiceEmpty)
        let long = String(repeating: "c", count: MembershipScreening.Limits.placeholderLength + 1)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .textInput, label: "ok",
                                                                        choices: [long])]).validationFailure == .choiceTooLong)
    }

    @Test func aLongPlaceholderIsAFailure() {
        let long = String(repeating: "p", count: MembershipScreening.Limits.placeholderLength + 1)
        #expect(MembershipScreening(guildID: 1, fields: [ScreeningField(kind: .textInput, label: "ok",
                                                                        placeholder: long)]).validationFailure == .placeholderTooLong)
    }

    @Test func everyFailureHasAMessage() {
        let failures: [MembershipScreening.ValidationFailure] = [
            .noFields, .tooManyFields, .labelRequired, .labelTooLong, .descriptionTooLong,
            .placeholderTooLong, .tooManyChoices, .choiceEmpty, .choiceTooLong,
            .controlCharacter, .termsWithPlaceholder, .termsWithChoices,
        ]
        for failure in failures {
            #expect(!failure.message.isEmpty)
            #expect(!failure.message.hasPrefix("members."))
        }
    }

    @Test func theModelCachesTheFormAndClearsTheError() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first).id
        await model.loadScreening(guild: guild)
        #expect(model.screeningByGuild[guild]?.fields.count == 2)
        #expect(model.screeningError == nil)
        let ok = await model.saveScreening(guild, description: "Rules",
                                           fields: [ScreeningField(kind: .terms, label: "I agree")])
        #expect(ok)
        #expect(model.screeningByGuild[guild]?.fields.count == 1)
        #expect(model.screeningByGuild[guild]?.description == "Rules")
    }

    @Test func theModelRefusesAnInvalidFormWithoutCallingTheService() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let guild = try #require(model.guildNodes.first?.allGuilds.first).id
        await model.loadScreening(guild: guild)
        let before = model.screeningByGuild[guild]
        let ok = await model.saveScreening(guild, description: nil, fields: [])
        #expect(!ok)
        #expect(model.screeningByGuild[guild] == before)
        #expect(model.screeningError == MembershipScreening.ValidationFailure.noFields.message)
    }

    @Test func aZeroGuildIsRefused() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.loadScreening(guild: 0)
        #expect(model.screeningByGuild[0] == nil)
        #expect(model.screeningError != nil)
        #expect(!(await model.saveScreening(0, description: nil,
                                            fields: [ScreeningField(label: "ok")])))
    }
}
