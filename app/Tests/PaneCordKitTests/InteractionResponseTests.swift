import Foundation
import Testing
@testable import PaneCordKit

private let plainCommand = ApplicationCommand(
    id: 3, applicationID: 100, name: "ping", description: "Check the bot is awake")

/// Answers every invocation with one fixed callback body, so the model's rendering can be
/// driven from a test.
private struct FixedCommandService: DiscordClientService {
    var body: String
    func currentUser() async throws -> User { User(id: 1, username: "fixed", displayName: "Fixed", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
    func invokeApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                  options: [CommandOptionValue]) async throws -> String { body }
}

@Suite struct InteractionResponseParseTests {
    @Test func aMessageCallbackCarriesItsContent() {
        #expect(InteractionResponse.parse(#"{"type":4,"data":{"content":"done"}}"#)
                == .message(content: "done", embeds: 0, ephemeral: false))
    }

    @Test func theEphemeralFlagIsBitSixOfFlags() {
        #expect(InteractionResponse.parse(#"{"type":4,"data":{"content":"done","flags":64}}"#)
                == .message(content: "done", embeds: 0, ephemeral: true))
        #expect(InteractionResponse.parse(#"{"type":4,"data":{"content":"done","flags":65}}"#)
                == .message(content: "done", embeds: 0, ephemeral: true), "other bits do not clear it")
        #expect(InteractionResponse.parse(#"{"type":4,"data":{"content":"done","flags":32}}"#)
                == .message(content: "done", embeds: 0, ephemeral: false))
    }

    @Test func anUpdateMessageIsAMessageToo() {
        #expect(InteractionResponse.parse(#"{"type":7,"data":{"content":"edited"}}"#)
                == .message(content: "edited", embeds: 0, ephemeral: false))
    }

    @Test func theEmbedsAreCounted() {
        #expect(InteractionResponse.parse(#"{"type":4,"data":{"content":"","embeds":[{"title":"a"},{"title":"b"}]}}"#)
                == .message(content: "", embeds: 2, ephemeral: false))
    }

    @Test func theDeferredCallbacksAreDeferred() {
        #expect(InteractionResponse.parse(#"{"type":5}"#) == .deferred)
        #expect(InteractionResponse.parse(#"{"type":6}"#) == .deferred)
    }

    @Test func aModalCallbackCarriesItsTitle() {
        #expect(InteractionResponse.parse(#"{"type":9,"data":{"custom_id":"x","title":"Modal","components":[]}}"#)
                == .modal(title: "Modal"))
        #expect(InteractionResponse.parse(#"{"type":9}"#) == .modal(title: ""))
    }

    @Test func anAutocompleteCallbackIsAutocomplete() {
        #expect(InteractionResponse.parse(#"{"type":8,"data":{"choices":[]}}"#) == .autocomplete)
    }

    @Test func aMessageCallbackWithoutDataIsUnknown() {
        #expect(InteractionResponse.parse(#"{"type":4}"#) == .unknown)
        #expect(InteractionResponse.parse(#"{"type":4,"data":null}"#) == .unknown)
    }

    @Test func aBodyThatIsNotJSONIsUnknown() {
        #expect(InteractionResponse.parse("not json") == .unknown)
        #expect(InteractionResponse.parse("[]") == .unknown)
        #expect(InteractionResponse.parse(#"{"type":"4"}"#) == .unknown, "a string type is not a callback type")
    }

    @Test func anUnrecognisedCallbackTypeIsUnknown() {
        #expect(InteractionResponse.parse(#"{"type":3,"data":{"content":"done"}}"#) == .unknown)
    }

    @Test func anEmptyBodyHasNothingToClassify() {
        #expect(InteractionResponse.parse("") == nil)
        #expect(InteractionResponse.parse("  \n") == nil)
    }
}

@MainActor @Suite struct InteractionNoticeModelTests {
    private func model(_ body: String) -> AppModel {
        AppModel(service: FixedCommandService(body: body), persistsAppearance: false)
    }

    @Test func aNonEphemeralAnswerLeavesNoNotice() async {
        let model = model(#"{"type":4,"data":{"content":"done"}}"#)
        let body = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(body != nil)
        #expect(model.interactionNotice == nil, "the gateway delivers a public answer itself")
    }

    @Test func anEphemeralAnswerBecomesANotice() async {
        let model = model(#"{"type":4,"data":{"content":"done","flags":64}}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice == InteractionNotice(channel: 10, text: "done", ephemeral: true))
    }

    @Test func anEphemeralAnswerWithOnlyEmbedsStillSaysSomething() async {
        let model = model(#"{"type":4,"data":{"content":"","embeds":[{"title":"a"}],"flags":64}}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice?.text == "This command returned an embed.")
    }

    @Test func aDeferredAnswerLeavesNoNotice() async {
        let model = model(#"{"type":5}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice == nil)
    }

    @Test func aModalAnswerSaysTheFormCannotBeShown() async {
        let model = model(#"{"type":9,"data":{"custom_id":"x","title":"Modal","components":[]}}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice == InteractionNotice(
            channel: 10, text: "This command opened a form that this client cannot display yet.", ephemeral: false))
    }

    @Test func dismissingClearsTheNotice() async {
        let model = model(#"{"type":4,"data":{"content":"done","flags":64}}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice != nil)
        model.dismissInteractionNotice()
        #expect(model.interactionNotice == nil)
    }

    @Test func changingChannelClearsTheNotice() async {
        let model = model(#"{"type":4,"data":{"content":"done","flags":64}}"#)
        _ = await model.invokeApplicationCommand(plainCommand, guild: nil, channel: 10, options: [])
        #expect(model.interactionNotice != nil)
        await model.select(channel: 11)
        #expect(model.interactionNotice == nil)
    }

    @Test func aFailedInvocationSetsNoNotice() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.loadApplicationCommands(guild: nil)
        let command = ApplicationCommand(id: 1, applicationID: 100, name: "poll", description: "Ask")
        await model.invokeApplicationCommand(command, guild: nil, channel: 10, options: [])
        #expect(model.commandError != nil)
        #expect(model.interactionNotice == nil)
    }
}
