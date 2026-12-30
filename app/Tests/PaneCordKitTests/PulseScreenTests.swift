import Foundation
import Testing
@testable import PaneCordKit

private func pulseUser(_ id: Snowflake, _ name: String, _ activity: RichActivity? = nil) -> User {
    var user = User(id: id, username: name.lowercased(), displayName: name, avatarHue: 0, status: .online)
    user.richActivities = [activity].compactMap { $0 }
    return user
}

/// One server with a few channels and two conversations. Sending can be made to fail.
private actor PulseService: DiscordClientService {
    private(set) var sent: [(channel: Snowflake, text: String)] = []
    private var fails = false
    private var isOffline = false
    func failSending() { fails = true }
    func failLoading() { isOffline = true }

    func currentUser() async throws -> User { pulseUser(1, "Me") }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Server", iconHue: 0))] }
    func channels(guild: Snowflake) async throws -> [Channel] {
        (101...108).map { Channel(id: $0, guildID: 100, name: "channel-\($0)", kind: .text, position: Int($0)) }
    }
    func privateChannels() async throws -> [PrivateChannel] {
        [PrivateChannel(id: 3, recipients: [pulseUser(30, "Ada")]), PrivateChannel(id: 4, recipients: [pulseUser(40, "Bo")])]
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        if isOffline { throw DiscordServiceError.unknownChannel }
        return []
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        [Message(id: message, channelID: channel, author: pulseUser(30, "Ada"), content: "old", timestamp: Date())]
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        if fails { throw DiscordServiceError.unknownChannel }
        sent.append((channel, draft.content))
        return Message(id: 9_000_000_000_000_000_000, channelID: channel, author: pulseUser(1, "Me"), content: draft.content, timestamp: Date())
    }
}

@Suite @MainActor struct PulseScreenTests {
    private func model(_ service: PulseService) async -> AppModel {
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        await model.select(scope: .guild(100))
        return model
    }

    private func wait(_ model: AppModel, _ channel: Snowflake) throws {
        let index = try #require(model.privateChannels.firstIndex { $0.id == channel })
        model.privateChannels[index].latestMessageID = 500
        model.privateChannels[index].hasUnread = true
    }

    @Test func continueListsWhatWasOpenedLast() async throws {
        let model = await model(PulseService())
        // 999 is gone, and the second visit moves 102 to the top.
        for id in [101, 102, 103, 104, 105, 106, 107, 3, 4, 999, 102] as [Snowflake] {
            model.pulse.recordOpen(channel: id)
            try await Task.sleep(for: .milliseconds(2))
        }
        try wait(model, 4)
        let snapshot = model.pulseSnapshot
        #expect(snapshot.waiting.map(\.channel) == [4])
        // The conversation that waits is not listed twice.
        #expect(snapshot.recent.map(\.id) == [102, 3, 107, 106, 105, 104])
        #expect(snapshot.recent.map(\.title).prefix(2) == ["channel-102", "Ada"])
        #expect(snapshot.recent[0].subtitle == "Server")
        #expect(snapshot.recent[0].icon == .channel(.text))
    }

    @Test func anAnswerIsSentWithoutLeavingPulse() async throws {
        let service = PulseService(), model = await model(service)
        await model.selectPulse()
        try wait(model, 3)
        let item = try #require(model.pulseSnapshot.waiting.first)
        // Nothing typed is nothing sent.
        await model.answerFromPulse(item)
        #expect(await service.sent.isEmpty)
        // It is prepared as in the composer: commands that make a text, and links without tracking.
        model.setDraft("/shrug https://example.com/a?utm_source=x", for: 3)
        await model.answerFromPulse(item)
        #expect(await service.sent.map(\.channel) == [3])
        #expect(await service.sent.map(\.text) == ["https://example.com/a \(LocalSlashCommand.shrugText)"])
        #expect(model.draft(for: 3).isEmpty)
        #expect(model.showingPulse)
        #expect(model.pulseSnapshot.waiting.isEmpty)
        #expect(model.pulse.contactStats[30]?.interactions == 1)
    }

    /// The conversation shows the message with a way to send it again.
    @Test func anAnswerThatFailsOpensTheConversation() async throws {
        let service = PulseService(), model = await model(service)
        await model.selectPulse()
        try wait(model, 3)
        await service.failSending()
        model.setDraft("on my way", for: 3)
        await model.answerFromPulse(try #require(model.pulseSnapshot.waiting.first))
        #expect(!model.showingPulse)
        #expect(model.selectedChannelID == 3)
        #expect(model.timeline(for: 3).messages.contains { $0.content == "on my way" && $0.delivery == .failed })
    }

    /// Older messages are on screen there and the newest cannot be loaded, so nothing can be sent.
    @Test func anAnswerThatCannotBeSentStaysTheDraft() async throws {
        let service = PulseService(), model = await model(service)
        await model.timeline(for: 3).jump(to: 77)
        try #require(model.timeline(for: 3).contextTarget == 77)
        await model.selectPulse()
        try wait(model, 3)
        await service.failLoading()
        model.setDraft("on my way", for: 3)
        await model.answerFromPulse(try #require(model.pulseSnapshot.waiting.first))
        #expect(await service.sent.isEmpty)
        #expect(model.selectedChannelID == 3)
        #expect(model.draft(for: 3) == "on my way")
    }

    /// Only the composer can carry out a command that does something else than send a text.
    @Test func aCommandOpensTheConversation() async throws {
        let service = PulseService(), model = await model(service)
        await model.selectPulse()
        try wait(model, 3)
        model.setDraft("/nick Ada", for: 3)
        await model.answerFromPulse(try #require(model.pulseSnapshot.waiting.first))
        #expect(await service.sent.isEmpty)
        #expect(model.selectedChannelID == 3)
        #expect(model.draft(for: 3) == "/nick Ada")
    }

    @Test func activityPutsGamesFirstAndNamesTheTrack() {
        let song = pulseUser(1, "Ada", RichActivity(kind: 2, name: "Spotify", state: "One; Two", details: "Song"))
        let game = pulseUser(2, "Bo", RichActivity(kind: 0, name: "Chess", details: "Move 4"))
        var status = pulseUser(3, "Cy")
        status.activities = ["away until noon"]
        #expect([status, song, game].sorted { AppModel.pulseRank($0) < AppModel.pulseRank($1) }.map(\.id) == [2, 1, 3])
        #expect(PulseActivitySection.line(for: song) == "Song · One, Two")
        #expect(PulseActivitySection.line(for: game) == "Chess · Move 4")
        #expect(PulseActivitySection.line(for: status) == "away until noon")
    }
}
