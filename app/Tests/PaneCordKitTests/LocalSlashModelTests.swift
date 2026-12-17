import Foundation
import Testing
@testable import PaneCordKit

private actor LocalSlashFixture: DiscordClientService {
    var nicknames: [(Snowflake, Snowflake, String?, Bool)] = []
    var reject = false
    func rejectSend() { reject = true }
    var shouldPause = false
    var pending: CheckedContinuation<Void, Never>?
    func pauseOpen() { shouldPause = true }
    func resumeOpen() { pending?.resume(); pending = nil }
    func userSettings() async -> UserSettings? { UserSettings(enableTtsCommand: false) }
    var spoken: [Bool] = []
    var opened: [Snowflake] = []
    var sent: [(Snowflake, String)] = []
    static let me = User(id: 1, username: "me", displayName: "Me", avatarHue: 0)
    static let wumpus = User(id: 7, username: "wumpus", displayName: "Wumpus", avatarHue: 0)
    func currentUser() async throws -> User { Self.me }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "G", iconHue: 0))] }
    func channels(guild: Snowflake) async throws -> [Channel] { [Channel(id: 101, guildID: guild, name: "general", kind: .text, position: 0)] }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 300, recipients: [Self.wumpus])] }
    func members(guild: Snowflake) async throws -> [Member] { [Member(user: Self.me, roles: []), Member(user: Self.wumpus, roles: [])] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func openDM(user: Snowflake) async throws -> PrivateChannel {
        opened.append(user)
        if shouldPause { await withCheckedContinuation { pending = $0 } }
        return PrivateChannel(id: 300, recipients: [Self.wumpus])
    }
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member {
        nicknames.append((guild, user, nick, clearNick))
        return Member(user: Self.me, nickname: nick, roles: [])
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        spoken.append(draft.tts)
        sent.append((channel, draft.content))
        if reject { throw DiscordServiceError.unknownChannel }
        return Message(id: 500, channelID: channel, author: Self.me, content: draft.content, timestamp: .now)
    }
}

@Test @MainActor func msgResolvesNamesMentionsAndIDs() async {
    let model = AppModel(service: LocalSlashFixture(), persistsAppearance: false)
    await model.bootstrap()
    #expect(model.resolveRecipient("@wumpus") == 7)
    #expect(model.resolveRecipient("Wumpus") == 7)
    #expect(model.resolveRecipient("<@7>") == nil)           // short ids are not snowflakes
    #expect(model.resolveRecipient("<@!123456789012345678>") == 123456789012345678)
    #expect(model.resolveRecipient("@me") == nil)             // never the account itself
    #expect(model.resolveRecipient("@ghost") == nil)
}

@Test @MainActor func msgFailureSurvivesOpeningTheConversation() async {
    let service = LocalSlashFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.rejectSend()
    let outcome = await model.performLocalSlash(.message(recipient: "@wumpus", text: "hi"))
    #expect(outcome == .failed(LocalizedString.string("slash.local.cantMessage", "@wumpus")))
    #expect(await service.sent.count == 1)
    #expect(model.selectedTimeline?.messages.last?.delivery == .failed)
    #expect(await model.sendDirectMessage(to: 7, text: "@silent") == false)
    #expect(await service.sent.count == 1)
}

@Test @MainActor func msgOpensTheDMAndSendsTheText() async {
    let service = LocalSlashFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let outcome = await model.performLocalSlash(.message(recipient: "@wumpus", text: "hi"))
    #expect(outcome == .done)
    #expect(await service.opened == [7])
    #expect(model.selectedChannelID == 300)
    #expect(await service.sent.map(\.1) == ["hi"])
    let missing = await model.performLocalSlash(.message(recipient: "@ghost", text: "hi"))
    #expect(missing == .failed(LocalizedString.string("slash.local.unknownUser", "@ghost")))
}

@Test @MainActor func pickerCommandsReturnTheirSearch() async {
    let model = AppModel(service: LocalSlashFixture(), persistsAppearance: false)
    await model.bootstrap()
    #expect(await model.performLocalSlash(.gifs("cats")) == .openGIFs("cats"))
    #expect(await model.performLocalSlash(.stickers("")) == .openStickers(""))
}

@Test @MainActor func nickIsRefusedWithoutTheServerPermission() async {
    let service = LocalSlashFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(100))
    let outcome = await model.performLocalSlash(.nickname("Neo"))
    #expect(outcome == .failed(LocalizedString.string("slash.local.cantNick")))
    #expect(await service.nicknames.isEmpty)
    #expect(await model.performLocalSlash(.nickname(String(repeating: "n", count: 33))) == .failed(LocalizedString.string("slash.local.cantNick")))
}

@MainActor @Test func msgPrefersLoginAndRejectsAmbiguousDisplayNames() {
    let adam = User(id: 1, username: "adam", displayName: "Ola", avatarHue: 0)
    let ola = User(id: 2, username: "ola", displayName: "Ola", avatarHue: 0)
    let other = User(id: 3, username: "other", displayName: "Ola", avatarHue: 0)
    for users in [[adam, ola], [ola, adam]] {
        #expect(AppModel.uniqueRecipient(named: "ola", among: users, excluding: nil) == 2)
    }
    #expect(AppModel.uniqueRecipient(named: "ola", among: [adam, other], excluding: nil) == nil)
    #expect(AppModel.uniqueRecipient(named: "ola", among: [adam, adam], excluding: nil) == 1)
}

@Test @MainActor func directMessageHonoursDisabledTTS() async {
    let service = LocalSlashFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(await model.sendDirectMessage(to: 7, text: "/tts hello"))
    #expect(await service.sent.map(\.1) == ["/tts hello"])
    #expect(await service.spoken == [false])
}

@Test @MainActor func lateDMDoesNotOverrideFriendsOrSendToAnotherChannel() async {
    let service = LocalSlashFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.pauseOpen()
    let request = Task { await model.sendDirectMessage(to: 7, text: "hello") }
    while await service.opened.isEmpty { await Task.yield() }
    await model.selectFriends()
    await service.resumeOpen()
    #expect(!(await request.value))
    #expect(model.showingFriends)
    #expect(await service.sent.isEmpty)
}
