import Testing
@testable import PaneCordKit

private actor ScrollingService: DiscordClientService {
    var requests: [Bool] = []
    var chunk = 0
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Synthetic", iconHue: 0))] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] {
        [Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)]
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.unknownChannel
    }
    func requestMoreMembers(retry: Bool) async {
        requests.append(retry)
        if !retry { chunk += 1 }
    }
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        let members = (0..<(chunk + 1) * 100).map { index in
            Member(user: User(id: Snowflake(1000 + index), username: "u\(index)", displayName: "U\(index)", avatarHue: 0), nickname: nil, roles: [])
        }
        return MemberPresentation(members: members, isPartial: true, hasMore: chunk < 2)
    }
}

@Suite struct LargeGuildDirectoryTests {
    private func user(_ id: Snowflake, _ username: String, _ displayName: String) -> User {
        User(id: id, username: username, displayName: displayName, avatarHue: 0)
    }

    private var members: [Member] {
        [Member(user: user(1, "ania", "Ania"), nickname: "Szefowa", roles: []),
         Member(user: user(2, "ola", "Kot"), nickname: nil, roles: []),
         Member(user: user(3, "kot", "Ktoś"), nickname: nil, roles: [])]
    }

    @Test func namesResolveFromLoadedMembersAndKnownUsers() throws {
        let friends = [user(9, "zbyszek", "Zbyszek")]
        func id(_ name: String) throws -> Snowflake {
            try MessageSearchModel.resolveUser(name, users: friends, members: members)
        }
        #expect(try id("ANIA") == 1)
        #expect(try id("szefowa") == 1)
        #expect(try id("zbyszek") == 9)
        #expect(try id("123456") == 123456)
        // A username wins over another person's display name.
        #expect(try id("kot") == 3)
    }

    @Test func ambiguousAndUnknownNamesAreExplained() {
        let twins = [user(4, "jan1", "Jan"), user(5, "jan2", "Jan")]
        #expect(throws: MessageSearchError.invalidFilter(
            LocalizedString.string("search.error.ambiguousUser", "Jan", "jan1, jan2"))) {
            try MessageSearchModel.resolveUser("Jan", users: twins, members: [])
        }
        #expect(throws: MessageSearchError.invalidFilter(
            LocalizedString.string("search.error.unknownUser", "nikt"))) {
            try MessageSearchModel.resolveUser("nikt", users: twins, members: members)
        }
    }

    @Test func mentionsIsAnAliasOfMention() {
        #expect(SearchQuery.parse("mentions:@ania").mention == "ania")
    }

    @MainActor @Test func scrollingAsksForMoreAndShowsTheNewRows() async {
        let service = ScrollingService()
        let model = AppModel(service: service)
        await model.bootstrap()
        await model.select(scope: .guild(100))
        await model.requestMoreMembers()
        #expect(model.memberPresentation?.members.count == 200)
        #expect(model.memberPresentation?.hasMore == true)
        await model.requestMoreMembers(retry: true)
        #expect(await service.requests == [false, true])
    }
}
