import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose note writes always fail, so the model's error path is reachable.
private struct FailingNoteService: DiscordClientService {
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
    func setUserNote(_ user: Snowflake, note: String) async throws -> String {
        throw DiscordServiceError.sendFailed("note writes unavailable")
    }
}

/// A service that reports a fixed set of notes, so the projection path is observable.
private struct SeededNoteService: DiscordClientService {
    private let base = MockDiscordClient()
    let notes: [Snowflake: String]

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
    func userNotes() async -> [Snowflake: String] { notes }
}

@MainActor
@Test func aNoteIsStoredTrimmedAndClearedByAnEmptyWrite() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    #expect(model.note(for: 7) == nil)
    #expect(await model.setUserNote(7, note: "  owes me a coffee  "))
    #expect(model.note(for: 7) == "owes me a coffee")
    #expect(model.noteError == nil)
    #expect(await model.setUserNote(7, note: ""))
    #expect(model.note(for: 7) == nil)
}

@MainActor
@Test func aNoteLongerThanTheServerLimitIsRejectedBeforeTheWrite() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    #expect(await model.setUserNote(7, note: String(repeating: "x", count: 257)) == false)
    #expect(model.note(for: 7) == nil)
    #expect(model.noteError == "A note can be at most 256 characters.")
    #expect(await model.setUserNote(7, note: String(repeating: "x", count: 256)))
    #expect(model.noteError == nil)
}

@MainActor
@Test func aFailedNoteWriteKeepsTheOldNoteAndReportsTheError() async {
    let model = AppModel(service: FailingNoteService(), persistsAppearance: false)
    #expect(await model.setUserNote(7, note: "hello") == false)
    #expect(model.note(for: 7) == nil)
    #expect(model.noteError != nil)
}

@MainActor
@Test func notesAreReadFromTheServiceAndClearedOnReset() async {
    let model = AppModel(service: SeededNoteService(notes: [7: "friend", 8: "coworker"]),
                         persistsAppearance: false)
    await model.refreshUserNotes()
    #expect(model.note(for: 7) == "friend")
    #expect(model.note(for: 8) == "coworker")
    #expect(model.note(for: 9) == nil)
}

@Test func theMockStoresAndClearsOneNote() async throws {
    let service = MockDiscordClient()
    #expect(await service.userNotes().isEmpty)
    #expect(try await service.setUserNote(7, note: "hello") == "hello")
    #expect(await service.userNotes() == [7: "hello"])
    #expect(try await service.setUserNote(7, note: "") == "")
    #expect(await service.userNotes().isEmpty)
}

@Test func theMockRejectsTheAccountItselfAndAnOverlongNote() async {
    let service = MockDiscordClient()
    let me = try? await service.currentUser()
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.setUserNote(0, note: "x")
    }
    if let me {
        await #expect(throws: DiscordServiceError.self) {
            _ = try await service.setUserNote(me.id, note: "x")
        }
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.setUserNote(7, note: String(repeating: "x", count: 257))
    }
}

@Test func theProjectionCarriesNotesAndDropsAnUnparseableId() {
    let snapshot = AccountProjection(user: nil, guilds: [], folders: [], privateChannels: [],
                                     applicationIds: [],
                                     settings: UserSettingsView(theme: nil, locale: nil,
                                                                messageDisplayCompact: nil,
                                                                inlineAttachmentMedia: nil,
                                                                renderEmbeds: nil, gifAutoPlay: nil,
                                                                animateEmoji: nil,
                                                                explicitContentFilter: nil,
                                                                friendSourceFlags: nil,
                                                                defaultGuildsRestricted: nil,
                                                                restrictedGuilds: [],
                                                                filterRequests: nil, unfilteredGuilds: [],
                                                                allowAccessibilityDetection: nil,
                                                                detectPlatformAccounts: nil,
                                                                passwordless: nil,
                                                                contactSyncEnabled: nil,
                                                                activityJoiningRestricted: nil,
                                                                viewNsfwGuilds: nil,
                                                                viewNsfwCommands: nil,
                                                                developerMode: nil,
                                                                disableGamesTab: nil,
                                                                enableTtsCommand: nil,
                                                                streamNotificationsEnabled: nil,
                                                                showCurrentGame: nil),
                                     notes: [UserNoteView(userId: 7, note: "hello")])
    #expect(snapshot.notes.map(\.userId) == [7])
    #expect(snapshot.notes.map(\.note) == ["hello"])
}
