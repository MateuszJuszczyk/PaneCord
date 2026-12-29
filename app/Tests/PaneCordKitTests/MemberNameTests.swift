import Foundation
import Testing
@testable import PaneCordKit

/// A server whose channels have member lists of their own, which arrive after the channel opens.
private actor MemberListFixture: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    private var lists: [Snowflake: [Member]] = [:]
    func set(_ members: [Member], channel: Snowflake) { lists[channel] = members }
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Server", iconHue: 0))] }
    func channels(guild: Snowflake) async throws -> [Channel] {
        [20, 21].map { Channel(id: $0, guildID: guild, name: "c\($0)", kind: .text, position: 0) }
    }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        MemberPresentation(members: lists[channel] ?? [], isLoading: lists[channel] == nil, isPartial: true)
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct MemberNameTests {
    private func member(_ id: Snowflake, nickname: String?, color: UInt32? = nil) -> Member {
        Member(user: User(id: id, username: "user\(id)", displayName: "User \(id)", avatarHue: 0), nickname: nickname,
               roles: color.map { [Role(id: 7, name: "Role", color: $0, position: 1, isHoisted: false)] } ?? [])
    }

    /// Everyone used to lose their nickname and role colour until the next channel's list arrived.
    @Test func nicknamesStayWhileAnotherChannelsListLoads() async throws {
        let service = MemberListFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await service.set([member(2, nickname: "Nick", color: 0xFF0000), member(3, nickname: "Third")], channel: 20)
        await model.bootstrap()
        await model.select(scope: .guild(100))
        await model.select(channel: 20)
        await model.refreshMembers()
        #expect(model.memberRenderMaps(guild: 100).names == [2: "Nick", 3: "Third"])

        await model.select(channel: 21)
        await model.refreshMembers()
        #expect(model.currentMembers.isEmpty)
        #expect(model.memberRenderMaps(guild: 100).names == [2: "Nick", 3: "Third"])
        #expect(model.memberRenderMaps(guild: 100).colors[2] == 0xFF0000)

        // The new list has the last word about whoever is in it.
        await service.set([member(2, nickname: nil)], channel: 21)
        await model.refreshMembers()
        #expect(model.memberRenderMaps(guild: 100).names == [3: "Third"])
        #expect(model.memberRenderMaps(guild: 100).colors.isEmpty)
        model.handleSessionReset()
        #expect(model.memberRenderMaps(guild: 100).names.isEmpty)
    }
}
