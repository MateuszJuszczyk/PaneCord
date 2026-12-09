import Foundation
import Testing
@testable import PaneCordKit

@Test func snowflakeDatesUseTheDiscordEpoch() {
    // 2015-01-01 is the epoch; this id is 1_000_000 ms after it.
    let date = ThreadCardInfo.date(ofSnowflake: 1_000_000 << 22)
    #expect(date == Date(timeIntervalSince1970: 1_420_070_400 + 1000))
}

@Test @MainActor func aLoadedThreadGetsACardOnItsStarterMessage() async throws {
    let service = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 5)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let parent = try #require(model.selectedChannel)
    let thread = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
    await model.openThread(thread, parent: parent.id, guild: parent.guildID)
    let author = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
    func message(id: Snowflake, channel: Snowflake) -> Message {
        Message(id: id, channelID: channel, author: author, content: "", timestamp: .now)
    }
    let card = try #require(model.threadCard(for: message(id: thread.id, channel: parent.id)))
    #expect(card.id == thread.id && card.name == thread.name)
    // A message that did not start a thread, or sits in another channel, has no card.
    #expect(model.threadCard(for: message(id: 1, channel: parent.id)) == nil)
    #expect(model.threadCard(for: message(id: thread.id, channel: parent.id + 1)) == nil)
}

@Test @MainActor func openingACardGoesToTheThread() async throws {
    let service = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 5)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let parent = try #require(model.selectedChannel)
    let thread = try #require(try await service.activeThreads(guild: parent.guildID, parent: parent.id).first)
    await model.openThread(thread, parent: parent.id, guild: parent.guildID)
    await model.select(channel: parent.id)
    #expect(model.selectedChannelID == parent.id)
    await model.openThreadCard(thread.id)
    #expect(model.selectedChannelID == thread.id)
}
