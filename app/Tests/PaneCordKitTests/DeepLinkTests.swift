import Foundation
import Testing
@testable import PaneCordKit

actor DeepLinkFixture: DiscordClientService {
    static let guild: Snowflake = 100
    static let general: Snowflake = 101
    static let random: Snowflake = 102
    static let dm: Snowflake = 300
    static let user: Snowflake = 400
    static let message: Snowflake = 900

    var jumped: [Snowflake] = []
    var hidden: Set<Snowflake> = []

    func hide(_ channel: Snowflake) { hidden.insert(channel) }
    func jumps() -> [Snowflake] { jumped }

    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: Self.guild, name: "Guild", iconHue: 0))] }
    func privateChannels() async throws -> [PrivateChannel] {
        [PrivateChannel(id: Self.dm, recipients: [User(id: Self.user, username: "them", displayName: "Them", avatarHue: 0)])]
    }
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] {
        Dictionary(uniqueKeysWithValues: hidden.map { ($0, ChannelVisibilityState.denied) })
    }
    func channels(guild: Snowflake) async throws -> [Channel] {
        [Channel(id: Self.general, guildID: guild, name: "general", kind: .text, position: 0),
         Channel(id: Self.random, guildID: guild, name: "random", kind: .text, position: 1)]
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        [Message(id: Self.message, channelID: channel, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0),
                 content: "fixture", timestamp: Date(timeIntervalSince1970: 1_700_000_000))]
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        jumped.append(message)
        return try await messages(channel: channel, before: nil, limit: limit)
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

private func link(_ text: String) -> DeepLink? {
    guard let url = URL(string: text) else { return nil }
    return DeepLink.parse(url)
}

@Test func deepLinkAcceptsEveryChannelShape() {
    #expect(link("discord://-/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    #expect(link("discord://-/channels/100/101/900") == .channel(guild: 100, channel: 101, message: 900))
    #expect(link("https://discord.com/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    #expect(link("https://discord.com/channels/100/101/900") == .channel(guild: 100, channel: 101, message: 900))
    // A trailing slash is the same path.
    #expect(link("https://discord.com/channels/100/101/") == .channel(guild: 100, channel: 101, message: nil))
    // The app scheme with a web host, the beta and canary hosts and the legacy host all work.
    #expect(link("discord://discord.com/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    #expect(link("https://ptb.discord.com/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    #expect(link("https://canary.discord.com/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    #expect(link("https://discordapp.com/channels/100/101") == .channel(guild: 100, channel: 101, message: nil))
    // A query or a fragment never changes the destination.
    #expect(link("https://discord.com/channels/100/101?foo=bar") == .channel(guild: 100, channel: 101, message: nil))
}

@Test func deepLinkAcceptsTheOtherKinds() {
    #expect(link("discord://-/users/400") == .user(400))
    #expect(link("https://discord.com/users/400") == .user(400))
    #expect(link("discord://-/channels/@me/300") == .directMessageChannel(channel: 300, message: nil))
    #expect(link("https://discord.com/channels/@me/300/900") == .directMessageChannel(channel: 300, message: 900))
    #expect(link("discord://-/channels/100") == .guild(100))
    #expect(link("https://discord.com/channels/100") == .guild(100))
    #expect(link("https://discord.gg/abc-1_2") == .invite(code: "abc-1_2"))
    #expect(link("https://discord.com/invite/abc") == .invite(code: "abc"))
    #expect(link("discord://-/invite/abc") == .invite(code: "abc"))
}

@Test func deepLinkRejectsEverythingElse() {
    // Wrong scheme or host.
    #expect(link("https://example.com/channels/100/101") == nil)
    #expect(link("https://notdiscord.com/channels/100/101") == nil)
    #expect(link("https://discord.com.evil.example/channels/100/101") == nil)
    #expect(link("http://discord.com/channels/100/101") == nil)
    #expect(link("http://discord.gg/abc") == nil)
    #expect(link("slack://-/channels/100/101") == nil)
    // Non-numeric and zero ids.
    #expect(link("discord://-/channels/100/@me") == nil)
    #expect(link("https://discord.com/channels/@me") == nil)
    #expect(link("discord://-/channels/100/101/abc") == nil)
    #expect(link("discord://-/channels/0/101") == nil)
    #expect(link("discord://-/channels/100/0") == nil)
    #expect(link("discord://-/channels/100/101/0") == nil)
    #expect(link("discord://-/users/0") == nil)
    // `UInt64` accepts a leading sign, so a signed id is not a snowflake.
    #expect(link("discord://-/channels/+100/101") == nil)
    #expect(link("discord://-/users/-400") == nil)
    // Missing or extra path segments.
    #expect(link("discord://-/channels/100/101/900/extra") == nil)
    #expect(link("discord://-/users") == nil)
    #expect(link("discord://-/users/400/extra") == nil)
    #expect(link("discord://-/") == nil)
    #expect(link("https://discord.com/") == nil)
    // A bare path on a host that is not the short invite host is not an invite.
    #expect(link("https://discord.com/abc") == nil)
    #expect(link("https://discord.gg/abc/def") == nil)
}

@Suite @MainActor struct DeepLinkNavigationTests {
    @Test func registeredSchemesReachTheSameMessage() async throws {
        for prefix in ["panecord://", "panecord://-/", "discord://-/"] {
            let service = DeepLinkFixture()
            let model = AppModel(service: service, persistsAppearance: false)
            await model.bootstrap()
            let destination = try #require(link(prefix + "channels/100/102/900"))
            await model.open(link: destination)
            #expect(model.selectedChannelID == DeepLinkFixture.random)
            #expect(await service.jumps() == [DeepLinkFixture.message])
            #expect(model.selectedTimeline?.focus?.id == DeepLinkFixture.message)
            #expect(model.deepLinkError == nil)
        }
        #expect(link("panecord://unknown/channels/100/102") == nil)
        #expect(link("panecord://channels/100/0") == nil)
        #expect(link("panecord://-/users/400") == .user(400))
        #expect(link("panecord://channels/@me/300") == .directMessageChannel(channel: 300, message: nil))
    }

    @Test func linkSelectsTheChannelItNames() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        #expect(model.selectedChannelID == DeepLinkFixture.general)

        await model.open(link: .channel(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random, message: nil))
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.random)
        #expect(model.deepLinkError == nil)
    }

    @Test func linkWithAMessageJumpsThroughTheTimeline() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .channel(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random,
                                        message: DeepLinkFixture.message))
        #expect(model.selectedChannelID == DeepLinkFixture.random)
        #expect(await service.jumps() == [DeepLinkFixture.message])
        #expect(model.timeline(for: DeepLinkFixture.random).focus?.id == DeepLinkFixture.message)
    }

    @Test func linkToAnUnknownChannelSetsTheError() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .channel(guild: DeepLinkFixture.guild, channel: 999, message: nil))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == DeepLinkFixture.general)

        // A link to a guild the account is not in fails the same way.
        await model.open(link: .channel(guild: 555, channel: DeepLinkFixture.general, message: nil))
        #expect(model.deepLinkError != nil)

        // The next selection clears it.
        await model.select(channel: DeepLinkFixture.random)
        #expect(model.deepLinkError == nil)
    }

    @Test func linkToAHiddenChannelSetsTheError() async {
        let service = DeepLinkFixture()
        await service.hide(DeepLinkFixture.random)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .channel(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random, message: nil))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == DeepLinkFixture.general)
    }

    @Test func linkToAUserOpensTheDirectMessage() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .user(DeepLinkFixture.user))
        #expect(model.scope == .home)
        #expect(model.selectedChannelID == DeepLinkFixture.dm)
        #expect(model.deepLinkError == nil)

        await model.open(link: .user(777))
        #expect(model.deepLinkError != nil)
    }

    @Test func linkToADirectMessageChannelOpensIt() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .directMessageChannel(channel: DeepLinkFixture.dm, message: nil))
        #expect(model.scope == .home)
        #expect(model.selectedChannelID == DeepLinkFixture.dm)
        #expect(model.deepLinkError == nil)

        await model.open(link: .directMessageChannel(channel: 999, message: nil))
        #expect(model.deepLinkError != nil)
    }

    /// A mention names only the channel, in whichever server or conversation it is.
    @Test func aMentionedChannelOpensWhereverItIs() async {
        let model = AppModel(service: DeepLinkFixture(), persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .mentionedChannel(DeepLinkFixture.random))
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.random)
        await model.open(link: .mentionedChannel(DeepLinkFixture.dm))
        #expect(model.scope == .home)
        #expect(model.selectedChannelID == DeepLinkFixture.dm)
        await model.open(link: .mentionedChannel(DeepLinkFixture.general))
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.general)
        #expect(model.deepLinkError == nil)

        await model.open(link: .mentionedChannel(999))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == DeepLinkFixture.general)
    }

    @Test func linkToAGuildSelectsIt() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.open(link: .guild(DeepLinkFixture.guild))
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.deepLinkError == nil)

        await model.open(link: .guild(555))
        #expect(model.deepLinkError != nil)
    }

    @Test func linkToAnInviteOpensTheJoinSheetWithTheCode() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        #expect(!model.isJoinServerPresented)

        await model.open(link: .invite(code: "abc-1_2"))
        #expect(model.isJoinServerPresented)
        #expect(model.pendingInviteCode == "abc-1_2")
        // Joining stays an explicit step, so nothing was joined and no error was raised.
        #expect(model.deepLinkError == nil)
    }

    @Test func restoreReopensTheSavedChannel() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        model.restoredSelection = ChannelSelection(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random)
        await model.bootstrap()
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.random)
    }

    @Test func restoreFallsBackWhenTheSavedChannelIsGone() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        model.restoredSelection = ChannelSelection(guild: DeepLinkFixture.guild, channel: 999)
        await model.bootstrap()
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.general)
    }

    @Test func restoreFallsBackWhenTheSavedChannelIsHidden() async {
        let service = DeepLinkFixture()
        await service.hide(DeepLinkFixture.random)
        let model = AppModel(service: service, persistsAppearance: false)
        model.restoredSelection = ChannelSelection(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random)
        await model.bootstrap()
        #expect(model.selectedChannelID == DeepLinkFixture.general)
    }

    @Test func restoreFallsBackWhenTheSavedGuildIsGone() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        model.restoredSelection = ChannelSelection(guild: 555, channel: DeepLinkFixture.random)
        await model.bootstrap()
        #expect(model.scope == .guild(DeepLinkFixture.guild))
        #expect(model.selectedChannelID == DeepLinkFixture.general)
    }

    @Test func selectionIsReportedForPersistence() async {
        let service = DeepLinkFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        var reported: [ChannelSelection] = []
        model.selectionDidChange = { reported.append($0) }
        await model.bootstrap()
        await model.select(channel: DeepLinkFixture.random)
        #expect(reported.last == ChannelSelection(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random))
        // A direct message is not a guild channel, so it is not offered for persistence.
        await model.open(link: .user(DeepLinkFixture.user))
        #expect(reported.last == ChannelSelection(guild: DeepLinkFixture.guild, channel: DeepLinkFixture.random))
    }
}

@Suite struct MessagePermalinkTests {
    @Test func copiedLinksOpenTheExactMessage() throws {
        let user = User(id: 1, username: "u", displayName: "U", avatarHue: 0)
        var message = Message(id: 30, channelID: 20, author: user, content: "", timestamp: Date())
        #expect(DeepLink.parse(try #require(message.permalink(in: .home))) == .directMessageChannel(channel: 20, message: 30))
        #expect(DeepLink.parse(try #require(message.permalink(in: .guild(10)))) == .channel(guild: 10, channel: 20, message: 30))
        message.guildID = 10
        #expect(DeepLink.parse(try #require(message.permalink(in: .home))) == .channel(guild: 10, channel: 20, message: 30))
        message.delivery = .failed
        #expect(message.permalink(in: .home) == nil)
    }
}

@Test func pendingWindowLinkWaitsForProjectionAndNeverCrossesAttempts() {
    var links = PendingWindowLink()
    let a = UUID(), b = UUID()
    links.receive(.guild(10), attempt: a, account: nil)
    #expect(links.take(attempt: a, readyAccount: nil) == nil)
    #expect(links.take(attempt: a, readyAccount: 1) == .guild(10))
    #expect(links.take(attempt: a, readyAccount: 1) == nil)
    links.receive(.guild(20), attempt: b, account: 2)
    #expect(links.take(attempt: a, readyAccount: 1) == nil)
    #expect(links.take(attempt: b, readyAccount: 2) == nil)
    links.receive(.guild(20), attempt: b, account: 2)
    #expect(links.take(attempt: b, readyAccount: 1) == nil)
    links.receive(.guild(30), attempt: b, account: 2)
    links.receive(.guild(40), attempt: b, account: 2)
    #expect(links.take(attempt: b, readyAccount: 2) == .guild(40))
}
