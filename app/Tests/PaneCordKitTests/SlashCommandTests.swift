import Foundation
import Testing
@testable import PaneCordKit

private let pollCommand = ApplicationCommand(
    id: 1, applicationID: 100, name: "poll", description: "Ask the channel a question",
    options: [CommandOption(name: "question", description: "What to ask", kind: .string, required: true,
                            choices: [CommandChoice(name: "Yes or no", value: "yesno"),
                                      CommandChoice(name: "Pick one", value: "pick")])])

private let shrugCommand = ApplicationCommand(
    id: 2, applicationID: 100, name: "shrug", description: "Post a shrug",
    options: [CommandOption(name: "loud", description: "Uppercase the shrug", kind: .boolean, required: true)])

private let plainCommand = ApplicationCommand(
    id: 3, applicationID: 100, name: "ping", description: "Check the bot is awake")

private let userCommand = ApplicationCommand(
    id: 4, applicationID: 100, name: "profile", description: "Show a profile", kind: .userContext)

private struct OptionEntry: Decodable, Equatable {
    let name: String
    let value: String
}

/// Implements only the required surface, so the command methods fall back to the protocol
/// defaults.
private struct BareCommandService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@Suite struct SlashCommandTokenTests {
    @Test func detectsAQueryOnlyAtTheStartOfTheBuffer() {
        #expect(SlashCommandAutocomplete.token(in: "/", caret: 1) == .init(query: "", start: 0, end: 1))
        #expect(SlashCommandAutocomplete.token(in: "/po", caret: 3) == .init(query: "po", start: 0, end: 3))
        #expect(SlashCommandAutocomplete.token(in: "hi /po", caret: 6) == nil, "the slash must open the buffer")
        #expect(SlashCommandAutocomplete.token(in: "/po hi", caret: 6) == nil, "the caret left the first word")
        #expect(SlashCommandAutocomplete.token(in: "", caret: 0) == nil)
    }

    @Test func theTokenCoversTheWholeFirstWord() {
        #expect(SlashCommandAutocomplete.token(in: "/poll now", caret: 3) == .init(query: "po", start: 0, end: 5))
    }
}

@Suite struct SlashCommandSuggestionTests {
    private let commands = [pollCommand, shrugCommand, plainCommand, userCommand]

    @Test func anEmptyQueryListsChatInputCommandsInOrder() {
        let result = SlashCommandAutocomplete.suggestions(for: "", commands: commands)
        #expect(result.map(\.name) == ["poll", "shrug", "ping"], "context-menu commands are not typed")
    }

    @Test func theQueryFiltersByNameWithPrefixMatchesFirst() {
        #expect(SlashCommandAutocomplete.suggestions(for: "po", commands: commands).map(\.name) == ["poll"])
        #expect(SlashCommandAutocomplete.suggestions(for: "P", commands: commands).map(\.name) == ["poll", "ping"])
        #expect(SlashCommandAutocomplete.suggestions(for: "zzz", commands: commands).isEmpty)
    }
}

@MainActor @Suite struct SlashCommandModelTests {
    @Test func updateShowsTheMatchingCommandsAndAcceptReturnsTheRange() {
        let model = SlashCommandModel()
        model.update(text: "/po", caret: 3, commands: [pollCommand, shrugCommand])
        #expect(model.isVisible)
        let accepted = model.accept()
        #expect(accepted?.command.name == "poll")
        #expect(accepted?.insert == "/poll ")
        #expect(accepted?.start == 0)
        #expect(accepted?.end == 3)
        #expect(!model.isVisible)
        #expect(model.accept() == nil)
    }

    @Test func aCommandWithoutRequiredOptionsIsSentStraightAway() {
        #expect(SlashCommandChoice.of(plainCommand) == .invoke(plainCommand))
        #expect(SlashCommandChoice.of(pollCommand) == .form(pollCommand))
    }
}

@MainActor @Suite struct SlashCommandFormTests {
    @Test func aCommandWithRequiredOptionsProducesOneFieldPerOption() {
        let form = SlashCommandForm(command: pollCommand)
        #expect(form.fields.count == 1)
        #expect(form.fields.first?.control == .picker)
        #expect(form.fields.first?.selection == "yesno", "the first choice is preselected")
        #expect(form.canSend)
    }

    @Test func aBooleanOptionIsAToggleAndATextOptionNeedsAValue() {
        let toggle = SlashCommandForm(command: shrugCommand)
        #expect(toggle.fields.first?.control == .toggle)
        #expect(toggle.values() == [CommandOptionValue(name: "loud", value: "false")])

        let text = SlashCommandForm(command: ApplicationCommand(
            id: 9, applicationID: 100, name: "say", description: "Say something",
            options: [CommandOption(name: "text", description: "What to say", kind: .string, required: true)]))
        #expect(text.fields.first?.control == .text)
        #expect(!text.canSend, "an empty required text field blocks Send")
        text.setText("  hello  ", for: "text")
        #expect(text.canSend)
        #expect(text.values() == [CommandOptionValue(name: "text", value: "hello")])
    }

    @Test func theOptionsJSONCarriesTheFormValues() throws {
        let form = SlashCommandForm(command: pollCommand)
        form.setSelection("pick", for: "question")
        let json = CoreDiscordClient.optionsJSON(form.values())
        #expect(json == "[{\"name\":\"question\",\"value\":\"pick\"}]")
        let entries = try JSONDecoder().decode([OptionEntry].self, from: Data(json.utf8))
        #expect(entries == [OptionEntry(name: "question", value: "pick")])
    }
}

@MainActor @Suite struct SlashCommandMockTests {
    @Test func theMockSeedsTwoChatInputCommandsWithOptions() async throws {
        let mock = MockDiscordClient()
        let commands = try await mock.applicationCommands(guild: nil)
        #expect(commands.count == 2)
        #expect(commands.allSatisfy { $0.kind == .chatInput })
        #expect(commands.first { $0.name == "poll" }?.requiredOptions.first?.choices.count == 2)
        #expect(commands.first { $0.name == "shrug" }?.requiredOptions.first?.kind == .boolean)
    }

    @Test func invokingRecordsTheCommandAndItsOptions() async throws {
        let mock = MockDiscordClient()
        let command = try #require(try await mock.applicationCommands(guild: nil).first { $0.name == "poll" })
        let options = [CommandOptionValue(name: "question", value: "pick")]
        let body = try await mock.invokeApplicationCommand(command, guild: 7, channel: 10, options: options)
        #expect(body.contains("\"poll\""))
        let recorded = try #require(await mock.lastCommandInvocation)
        #expect(recorded.command.id == command.id)
        #expect(recorded.guild == 7)
        #expect(recorded.channel == 10)
        #expect(recorded.options == options)
    }

    @Test func aMissingRequiredOptionFails() async throws {
        let mock = MockDiscordClient()
        let command = try #require(try await mock.applicationCommands(guild: nil).first { $0.name == "poll" })
        await #expect(throws: DiscordServiceError.self) {
            _ = try await mock.invokeApplicationCommand(command, guild: nil, channel: 10, options: [])
        }
        let recorded = await mock.lastCommandInvocation
        #expect(recorded == nil)
    }
}

@MainActor @Suite struct SlashCommandAppModelTests {
    @Test func loadingCachesTheCommandsPerGuild() async {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        #expect(model.applicationCommands(guild: 7).isEmpty)
        await model.loadApplicationCommands(guild: 7)
        #expect(model.applicationCommands(guild: 7).count == 2)
        #expect(model.commandError == nil)
        #expect(model.applicationCommands(guild: 8).isEmpty, "another guild has its own cache entry")
    }

    @Test func aFailedInvocationSetsTheErrorAndTheNextSuccessClearsIt() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.loadApplicationCommands(guild: 7)
        let command = try #require(model.applicationCommands(guild: 7).first { $0.name == "poll" })
        let options = [CommandOptionValue(name: "question", value: "pick")]

        await mock.setFailCommands(true)
        let failed = await model.invokeApplicationCommand(command, guild: 7, channel: 10, options: options)
        #expect(failed == nil)
        #expect(model.commandError != nil)

        await mock.setFailCommands(false)
        let sent = await model.invokeApplicationCommand(command, guild: 7, channel: 10, options: options)
        #expect(sent != nil)
        #expect(model.commandError == nil)
    }
}

@MainActor @Suite struct SlashCommandDefaultTests {
    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareCommandService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.applicationCommands(guild: nil)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.invokeApplicationCommand(plainCommand, guild: nil, channel: 1, options: [])
        }
    }
}
