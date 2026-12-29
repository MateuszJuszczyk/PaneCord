import Foundation
import Testing
@testable import PaneCordKit

private actor ListingFixture: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Server", iconHue: 0))] }
    func channels(guild: Snowflake) async throws -> [Channel] {
        [21, 20].map { Channel(id: $0, guildID: guild, name: "c\($0)", kind: .text, position: 0) }
    }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@MainActor @Suite struct ChannelOrderTests {
    /// Text and voice channels are numbered separately, so equal positions are normal.
    @Test func equalPositionsKeepOneOrderHoweverTheListArrives() async throws {
        func channel(_ id: Snowflake, _ kind: ChannelKind, _ position: Int) -> Channel {
            Channel(id: id, guildID: 1, name: "\(id)", kind: kind, position: position)
        }
        let listed = [channel(5, .text, 0), channel(9, .announcement, 0), channel(3, .forum, 1),
                      channel(1, .voice, 0), channel(2, .stage, 0), channel(4, .voice, 1)]
        for arrival in [listed, listed.reversed(), [listed[3], listed[1], listed[5], listed[0], listed[4], listed[2]]] {
            #expect(arrival.sorted(by: Channel.listedBefore).map(\.id) == [5, 9, 3, 1, 2, 4])
        }
        let service = ListingFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        #expect(model.sidebarSections(guild: 100).flatMap(\.channels).map(\.id) == [20, 21])
    }

    @Test func channelsOnlyMoveAmongTheirOwnKind() {
        func channel(_ id: Snowflake, _ kind: ChannelKind, _ position: Int, _ parent: Snowflake? = 10) -> Channel {
            Channel(id: id, guildID: 1, name: "\(id)", kind: kind, parentID: parent, position: position)
        }
        let layout = [channel(10, .category, 0, nil), channel(1, .text, 0), channel(2, .text, 1), channel(3, .voice, 0), channel(4, .voice, 1)]
        // The first voice channel and the last text channel have nowhere to go.
        #expect(ChannelReorder.step(3, up: true, channels: layout) == nil)
        #expect(ChannelReorder.step(2, up: false, channels: layout) == nil)
        #expect(ChannelReorder.plan(moving: 3, to: .before(1), channels: layout) == nil)
        #expect(ChannelReorder.plan(moving: 2, to: .before(4), channels: layout) == nil)
        // Among their own kind they move, and the other kind keeps its positions.
        #expect(ChannelReorder.plan(moving: 4, to: .before(3), channels: layout)
                == [ChannelPlacement(id: 4, position: 0), ChannelPlacement(id: 3, position: 1)])
        #expect(ChannelReorder.plan(moving: 4, to: .before(2), channels: layout)
                == [ChannelPlacement(id: 4, position: 0), ChannelPlacement(id: 3, position: 1)])
    }
}
