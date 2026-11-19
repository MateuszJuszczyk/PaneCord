import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose autocomplete calls fail on demand.
private actor AutocompleteFailingService: DiscordClientService {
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
    func autocompleteApplicationCommand(_ command: ApplicationCommand, guild: Snowflake?, channel: Snowflake,
                                        options: [CommandOptionValue], focused: String,
                                        value: String) async throws -> [CommandChoice] {
        throw DiscordServiceError.sendFailed("autocomplete unavailable")
    }
}

@MainActor @Suite struct CommandAutocompleteTests {
    private func command(autocompletable: Bool, choices: [CommandChoice] = []) -> ApplicationCommand {
        let seeded = MockDiscordClient.mockCommands[0]
        return ApplicationCommand(
            id: seeded.id, applicationID: seeded.applicationID, guildID: nil, name: seeded.name,
            description: seeded.description, kind: .chatInput,
            options: [
                CommandOption(name: "query", description: "What to search for", kind: .string,
                              required: true, choices: choices, isAutocompletable: autocompletable),
            ])
    }

    @Test func anAutocompletableOptionBecomesAnAutocompleteField() {
        let form = SlashCommandForm(command: command(autocompletable: true))
        let field = try! #require(form.fields.first)
        #expect(field.control == .autocomplete)
    }

    @Test func aFixedChoiceListWinsOverAutocomplete() {
        let form = SlashCommandForm(command: command(autocompletable: true,
                                                     choices: [CommandChoice(name: "One", value: "1")]))
        let field = try! #require(form.fields.first)
        #expect(field.control == .picker, "a fixed list needs no network call")
    }

    @Test func anAutocompleteFieldContributesItsTrimmedText() {
        let form = SlashCommandForm(command: command(autocompletable: true))
        let field = try! #require(form.fields.first)
        #expect(field.value == nil, "an empty required field blocks sending")

        form.setText("  alpha  ", for: field.id)
        #expect(form.fields.first?.value == "alpha")
        #expect(form.canSend)
    }

    @Test func autocompleteValueJSONQuotesTextAndSendsNumbersBare() {
        #expect(CoreDiscordClient.autocompleteValueJSON("al", kind: .string) == "\"al\"")
        #expect(CoreDiscordClient.autocompleteValueJSON("42", kind: .integer) == "42")
        #expect(CoreDiscordClient.autocompleteValueJSON("1.5", kind: .number) == "1.5")
        #expect(CoreDiscordClient.autocompleteValueJSON("abc", kind: .integer) == "0",
                "a non-numeric integer falls back to zero rather than sending a string")
        #expect(CoreDiscordClient.autocompleteValueJSON("", kind: .integer) == "0")
        #expect(CoreDiscordClient.autocompleteValueJSON("a\"b", kind: .string) == "\"a\\\"b\"",
                "a quote is escaped")
    }

    @Test func optionKindSearchesTheNestedTree() {
        let nested = ApplicationCommand(
            id: 1, applicationID: 2, guildID: nil, name: "outer", description: "", kind: .chatInput,
            options: [
                CommandOption(name: "group", description: "", kind: .unknown, options: [
                    CommandOption(name: "inner", description: "", kind: .integer),
                ]),
            ])
        #expect(CoreDiscordClient.optionKind(named: "inner", in: nested) == .integer)
        #expect(CoreDiscordClient.optionKind(named: "group", in: nested) == .unknown)
        #expect(CoreDiscordClient.optionKind(named: "missing", in: nested) == nil)
    }

    @Test func mockFiltersSuggestionsByPrefixAndRecordsTheRequest() async throws {
        let mock = MockDiscordClient()
        let command = command(autocompletable: true)

        let all = try await mock.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                                options: [], focused: "query", value: "")
        #expect(all.count == MockDiscordClient.mockAutocompleteChoices.count)

        let filtered = try await mock.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                                     options: [], focused: "query", value: "ga")
        #expect(filtered.map(\.value) == ["gamma"])

        let recorded = try #require(await mock.lastAutocomplete)
        #expect(recorded.command == command.id)
        #expect(recorded.focused == "query")
        #expect(recorded.value == "ga")
        #expect(recorded.channel == 10)
    }

    @Test func mockRejectsAnEmptyFocusAndAZeroChannel() async throws {
        let mock = MockDiscordClient()
        let command = command(autocompletable: true)

        await #expect(throws: DiscordServiceError.self) {
            try await mock.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                          options: [], focused: "", value: "a")
        }
        await #expect(throws: DiscordServiceError.self) {
            try await mock.autocompleteApplicationCommand(command, guild: nil, channel: 0,
                                                          options: [], focused: "query", value: "a")
        }
        #expect(await mock.lastAutocomplete == nil)
    }

    @Test func modelReturnsSuggestionsAndSwallowsFailures() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let command = command(autocompletable: true)

        let choices = await model.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                                 options: [], focused: "query", value: "be")
        #expect(choices.map(\.value) == ["beta"])
        #expect(model.commandError == nil, "a suggestion fetch never sets the command error")

        let failing = AppModel(service: AutocompleteFailingService(), persistsAppearance: false)
        let none = await failing.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                                options: [], focused: "query", value: "be")
        #expect(none.isEmpty)
        #expect(failing.commandError == nil, "a failed fetch leaves the form usable")
    }

    @Test func modelSkipsTheCallWithoutAChannelOrFocus() async throws {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        let command = command(autocompletable: true)

        #expect(await model.autocompleteApplicationCommand(command, guild: nil, channel: 0,
                                                           options: [], focused: "query", value: "a").isEmpty)
        #expect(await model.autocompleteApplicationCommand(command, guild: nil, channel: 10,
                                                           options: [], focused: "", value: "a").isEmpty)
        #expect(await mock.lastAutocomplete == nil, "neither call reached the service")
    }

    @Test func coreMapperCarriesTheAutocompleteFlag() {
        let view = CommandOptionView(name: "query", description: "", kind: 3, required: true,
                                     options: [], choices: [], autocomplete: true)
        #expect(CoreDiscordClient.commandOption(view).isAutocompletable)

        let plain = CommandOptionView(name: "query", description: "", kind: 3, required: true,
                                      options: [], choices: [], autocomplete: false)
        #expect(CoreDiscordClient.commandOption(plain).isAutocompletable == false)
    }
}
