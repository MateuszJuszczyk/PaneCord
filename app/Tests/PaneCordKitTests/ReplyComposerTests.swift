import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ReplyComposerTests {
    @Test func selectionCancellationAndChannelIsolation() {
        let state = ReplyComposerState()
        let user = User(id: 1, username: "a", displayName: "Alice", avatarHue: 0)
        let message = Message(id: 2, channelID: 3, author: user, content: "Hello", timestamp: .distantPast)
        state.switchChannel(3)
        state.select(message, channelID: 3)
        #expect(state.reply?.messageID == 2)
        #expect(state.reply?.excerpt == "Hello")
        let token = state.generation
        state.cancel()
        state.select(message, channelID: 3)
        state.complete(generation: token, channelID: 3)
        #expect(state.reply?.messageID == 2)
        state.switchChannel(4)
        #expect(state.reply == nil)
        state.select(message, channelID: 3)
        #expect(state.reply == nil)
    }

    @Test func successOnlyClearsMatchingReply() {
        let state = ReplyComposerState()
        let user = User(id: 1, username: "a", displayName: "Alice", avatarHue: 0)
        let message = Message(id: 2, channelID: 3, author: user, content: "Hello", timestamp: .distantPast)
        state.switchChannel(3)
        state.select(message, channelID: 3)
        let token = state.generation
        // A failed send does not call complete.
        #expect(state.reply != nil)
        state.complete(generation: token, channelID: 4)
        #expect(state.reply != nil)
        state.complete(generation: token, channelID: 3)
        #expect(state.reply == nil)
    }
    @Test func mockSendFailureAndRetryKeepReference() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_793_000_000))
        let guild = try #require(try await client.guilds().first?.allGuilds.first)
        let channel = try #require(try await client.channels(guild: guild.id).first { $0.kind == .text }?.id)
        let author = try await client.currentUser()
        let timeline = ChannelTimeline(channelID: channel, service: client)
        await timeline.loadInitial()
        let original = try #require(timeline.messages.last)
        await client.setFailSends(true)
        #expect(!(await timeline.send("reply", author: author, replyTo: original.id)))
        let failed = try #require(timeline.messages.last)
        #expect(failed.reply?.messageID == original.id)
        await client.setFailSends(false)
        #expect(await timeline.retry(nonce: try #require(failed.nonce)))
        #expect(timeline.messages.last?.reply?.messageID == original.id)
    }
}
