import Foundation
import Testing
@testable import PaneCordKit

private func run(_ draft: String) -> Result<LocalSlashCommand.Action, LocalSlashCommand.Failure>? {
    LocalSlashCommand.parse(draft).map(LocalSlashCommand.action(for:))
}

@Test func localSlashCommandsExpandToMessageText() {
    #expect(run("/shrug") == .success(.send(LocalSlashCommand.shrugText)))
    #expect(run("/shrug  well ") == .success(.send("well \(LocalSlashCommand.shrugText)")))
    #expect(run("/tableflip") == .success(.send("(╯°□°)╯︵ ┻━┻")))
    #expect(run("/unflip ok") == .success(.send("ok ┬─┬ ノ( ゜-゜ノ)")))
    #expect(run("/me waves") == .success(.send("*waves*")))
    #expect(run("/spoiler secret plan") == .success(.send("||secret plan||")))
}

@Test func localSlashCommandsNeedTheirArguments() {
    #expect(run("/me") == .failure(.needsText))
    #expect(run("/spoiler   ") == .failure(.needsText))
    #expect(run("/msg") == .failure(.needsRecipient))
    #expect(run("/gif " + String(repeating: "a", count: 65)) == .failure(.searchTooLong))
    #expect(run("/me " + String(repeating: "a", count: 2000)) == .failure(.tooLong))
}

@Test func localSlashCommandsOpenPickersAndRouteMessages() {
    #expect(run("/gif cats") == .success(.gifs("cats")))
    #expect(run("/gif") == .success(.gifs("")))
    #expect(run("/sticker party") == .success(.stickers("party")))
    #expect(run("/msg @wumpus hello there") == .success(.message(recipient: "@wumpus", text: "hello there")))
    #expect(run("/msg <@42>") == .success(.message(recipient: "<@42>", text: "")))
    #expect(run("/nick New Name") == .success(.nickname("New Name")))
    #expect(run("/nick") == .success(.nickname(nil)))
}

@Test func unknownOrInlineSlashTextIsNotALocalCommand() {
    #expect(LocalSlashCommand.parse("/ban @someone") == nil)
    #expect(LocalSlashCommand.parse("hello /shrug") == nil)
    #expect(LocalSlashCommand.parse("/shrugs") == nil)
    #expect(LocalSlashCommand.parse("shrug") == nil)
}

@Test func nickIsOnlyOfferedWhereItCanRun() {
    let dm = LocalSlashCommand.available(inGuild: false, canChangeNickname: true)
    let denied = LocalSlashCommand.available(inGuild: true, canChangeNickname: false)
    let allowed = LocalSlashCommand.available(inGuild: true, canChangeNickname: true)
    #expect(!dm.contains(.nick) && !denied.contains(.nick) && allowed.contains(.nick))
    #expect(dm.contains(.shrug) && dm.contains(.msg))
}

@Test func localCommandsListAheadOfAndAreToldApartFromServerCommands() {
    let catalog = LocalSlashCommand.catalog(LocalSlashCommand.allCases)
    #expect(catalog.allSatisfy { LocalSlashCommand.isLocal($0.id) })
    #expect(Set(catalog.map(\.id)).count == LocalSlashCommand.allCases.count)
    #expect(!LocalSlashCommand.isLocal(123_456_789))
    let server = ApplicationCommand(id: 5, applicationID: 9, name: "poll", description: "Make a poll")
    let found = SlashCommandAutocomplete.suggestions(for: "s", commands: catalog + [server])
    #expect(found.first?.name == "shrug" || found.first?.name == "spoiler" || found.first?.name == "sticker")
    #expect(SlashCommandAutocomplete.suggestions(for: "po", commands: catalog + [server]).map(\.name) == ["poll", "spoiler"])
}
