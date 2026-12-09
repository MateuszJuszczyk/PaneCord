import Foundation
import Testing
@testable import PaneCordKit

private actor SuperReactionFixture: DiscordClientService {
    var message = Message(id: 30, channelID: 3, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0),
                          content: "fixture", timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                          reactions: [Reaction(emoji: "👍", count: 2, me: true, burstCount: 0, meBurst: false)])
    var normalCalls: [Bool] = []
    var burstCalls: [Bool] = []
    func setReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws { normalCalls.append(add) }
    func setBurstReaction(channel: Snowflake, message: Snowflake, reaction: Reaction, add: Bool) async throws {
        burstCalls.append(add)
        self.message.reactions = [Reaction(emoji: "👍", count: add ? 3 : 2, me: true, burstCount: add ? 1 : 0, meBurst: add)]
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] { [self.message] }
    func currentUser() async throws -> User { message.author }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct SuperReactionTests {
    let reaction = Reaction(emoji: "👍", count: 0, me: false)

    @Test func aSuperReactionIsAddedAndRemovedIndependentlyOfTheNormalOne() async {
        let service = SuperReactionFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(await service.message)
        // The account already reacted normally, which must not stop it from super reacting.
        #expect(await timeline.toggleReaction(message: 30, reaction: reaction, burst: true))
        #expect(await service.burstCalls == [true])
        #expect(await service.normalCalls.isEmpty)
        #expect(timeline.messages[0].reactions[0].meBurst && timeline.messages[0].reactions[0].burstCount == 1)
        #expect(await timeline.toggleReaction(message: 30, reaction: reaction, burst: true))
        #expect(await service.burstCalls == [true, false])
        #expect(!timeline.messages[0].reactions[0].meBurst)
    }

    @Test func aNormalToggleStillUsesTheNormalRoute() async {
        let service = SuperReactionFixture()
        let timeline = ChannelTimeline(channelID: 3, service: service)
        timeline.receive(await service.message)
        _ = await timeline.toggleReaction(message: 30, reaction: reaction)
        #expect(await service.normalCalls == [false])
        #expect(await service.burstCalls.isEmpty)
    }
}
