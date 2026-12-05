import Testing
@testable import PaneCordKit

private struct ProfileMutualServersService: DiscordClientService {
    let account = User(id: 1, username: "test", displayName: "Test", avatarHue: 0)

    func currentUser() async throws -> User { account }
    func guilds() async throws -> [GuildNode] {
        [.guild(Guild(id: 10, name: "Local Server", iconHue: 0)),
         .guild(Guild(id: 20, name: "Cached Name", iconHue: 0))]
    }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.unknownChannel
    }
    func userProfile(user: Snowflake, guild: Snowflake?) async throws -> UserProfile {
        UserProfile(user: User(id: user, username: "friend", displayName: "Friend", avatarHue: 0),
                    mutualGuilds: [
                        MutualGuild(id: 10, name: " ", nick: "Nickname"),
                        MutualGuild(id: 20, name: "Profile Name"),
                        MutualGuild(id: 30, nick: "Other Nickname"),
                    ])
    }
}

@MainActor
@Test func mutualServerNamesUseTheAccountListWhenMissingFromTheProfile() async throws {
    let model = AppModel(service: ProfileMutualServersService(), persistsAppearance: false, persistsDrafts: false)
    await model.bootstrap()

    let profile = try #require(await model.loadProfile(user: 2))
    #expect(profile.mutualGuilds.map(\.name) == ["Local Server", "Profile Name", nil])
    #expect(profile.mutualGuilds.map(\.nick) == ["Nickname", nil, "Other Nickname"])
}
