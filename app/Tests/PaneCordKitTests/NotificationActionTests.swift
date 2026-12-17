import Foundation
import Testing
import UserNotifications
@testable import PaneCordKit

private let fixtureGuild: Snowflake = 100
private let fixtureGeneral: Snowflake = 101
private let fixtureRandom: Snowflake = 102
private let fixtureMessage: Snowflake = 900

private func payload(
    guild: Snowflake? = fixtureGuild,
    channel: Snowflake = fixtureGeneral,
    message: Snowflake = fixtureMessage
) -> [AnyHashable: Any] {
    NotificationAction.userInfo(guild: guild, channel: channel, message: message)
}

/// The mapping from a response to an intent, with no notification centre involved.
struct NotificationActionTests {
    @MainActor @Test func nativeBannerLeavesSoundToDeliveryPreferences() {
        let event = IncomingNotification(channel: fixtureGeneral, message: fixtureMessage,
                                         guild: fixtureGuild, authorID: 2, authorName: "Ada",
                                         content: "Hi", mentionsMe: true, isDM: false)
        #expect(NotificationService.request(for: event).content.sound == nil)
    }

    @Test func everyActionMapsToItsIntent() {
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.open)
                == .open(channel: fixtureGeneral, message: fixtureMessage, guild: fixtureGuild))
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.reply, replyText: "on my way")
                == .reply(channel: fixtureGeneral, text: "on my way", guild: fixtureGuild))
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.markRead)
                == .markRead(channel: fixtureGeneral, message: fixtureMessage, guild: fixtureGuild))
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.dismiss) == .ignore)
    }

    @Test func emptyReplyDoesNothing() {
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.reply, replyText: "") == .ignore)
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.reply, replyText: " \n\t ") == .ignore)
        #expect(NotificationAction.intent(userInfo: payload(), action: NotificationAction.reply) == .ignore)
    }

    @Test func replyKeepsTheChannelAndTrimsTheText() {
        #expect(NotificationAction.intent(userInfo: payload(channel: fixtureRandom),
                                          action: NotificationAction.reply, replyText: "  hi  ")
                == .reply(channel: fixtureRandom, text: "hi", guild: fixtureGuild))
    }

    @Test func payloadCarriesTheOwningAccount() {
        let info = NotificationAction.userInfo(guild: fixtureGuild, channel: fixtureGeneral,
                                               message: fixtureMessage, account: 7)
        #expect(info["account"] == "7")
        #expect(NotificationAction.account(userInfo: info) == 7)
        #expect(NotificationAction.account(userInfo: payload()) == nil)
        #expect(NotificationAction.requestIdentifier(account: 7, channel: fixtureGeneral, message: fixtureMessage)
                == "7-\(fixtureGeneral)-\(fixtureMessage)")
        #expect(NotificationAction.requestIdentifier(account: nil, channel: fixtureGeneral, message: fixtureMessage)
                == "0-\(fixtureGeneral)-\(fixtureMessage)")
    }

    @MainActor @Test func postedRequestIsStampedWithItsAccount() {
        var event = IncomingNotification(channel: fixtureGeneral, message: fixtureMessage,
                                         guild: fixtureGuild, authorID: 2, authorName: "Ada",
                                         content: "Hi", mentionsMe: true, isDM: false)
        event.account = 7
        let request = NotificationService.request(for: event)
        #expect(request.identifier.hasPrefix("7-"))
        #expect(request.content.userInfo["account"] as? String == "7")
    }

    @MainActor @Test func aLateBannerCannotReplaceOrRemoveTheNewOwnersBanner() {
        var event = IncomingNotification(channel: fixtureGeneral, message: fixtureMessage,
                                         guild: fixtureGuild, authorID: 2, authorName: "Ada",
                                         content: "visible ||hidden", mentionsMe: true, isDM: false)
        event.account = 7
        let first = NotificationService.request(for: event)
        event.account = 8
        let second = NotificationService.request(for: event)
        #expect(!first.content.body.contains("hidden"))
        #expect(first.content.threadIdentifier != second.content.threadIdentifier)
        var delivered = Set([first.identifier, second.identifier])
        delivered.subtract(NotificationService.lateIdentifiers(second.identifier, owner: 8, current: 8))
        delivered.subtract(NotificationService.lateIdentifiers(first.identifier, owner: 7, current: 8))
        #expect(delivered == [second.identifier])
        #expect(NotificationService.lateIdentifiers(second.identifier, owner: 8, current: nil) == [second.identifier])
    }

    @Test func payloadWithoutAnIDIsRejected() {
        #expect(NotificationAction.intent(userInfo: ["message": String(fixtureMessage)],
                                          action: NotificationAction.open) == .ignore)
        #expect(NotificationAction.intent(userInfo: ["channel": String(fixtureGeneral)],
                                          action: NotificationAction.open) == .ignore)
        #expect(NotificationAction.intent(userInfo: ["channel": "abc", "message": String(fixtureMessage)],
                                          action: NotificationAction.open) == .ignore)
        #expect(NotificationAction.intent(userInfo: ["channel": "0", "message": String(fixtureMessage)],
                                          action: NotificationAction.open) == .ignore)
        #expect(NotificationAction.intent(userInfo: [:], action: NotificationAction.reply, replyText: "hi") == .ignore)
    }

    @Test func unknownActionIsIgnored() {
        #expect(NotificationAction.intent(userInfo: payload(), action: "com.example.unknown") == .ignore)
        #expect(NotificationAction.intent(userInfo: payload(), action: "") == .ignore)
    }

    @MainActor @Test func closingOneWindowKeepsTheOtherWindowsHandler() {
        let service = NotificationService.shared
        let first = NSObject()
        let second = NSObject()
        var firstHits = 0
        var secondHits = 0
        service.registerActionHandler(id: ObjectIdentifier(first)) { _, _ in firstHits += 1 }
        service.registerActionHandler(id: ObjectIdentifier(second)) { _, _ in secondHits += 1 }
        defer {
            service.unregisterActionHandler(id: ObjectIdentifier(first))
            service.unregisterActionHandler(id: ObjectIdentifier(second))
        }
        service.routeAction(.ignore, account: nil)
        #expect(secondHits == 1 && firstHits == 0, "the newest window wins while both are open")

        // Closing the newest window must not clear the older window's routing.
        service.unregisterActionHandler(id: ObjectIdentifier(second))
        service.routeAction(.ignore, account: nil)
        #expect(firstHits == 1 && secondHits == 1)

        // Re-registering (window reappears) makes it the active handler again.
        service.registerActionHandler(id: ObjectIdentifier(first)) { _, _ in firstHits += 10 }
        service.routeAction(.ignore, account: nil)
        #expect(firstHits == 11)
    }

    @Test func aLatePostForAnotherAccountIsDropped() {
        #expect(NotificationService.accountAllowsPost(eventAccount: 8, currentAccount: 7) == false)
        #expect(NotificationService.accountAllowsPost(eventAccount: 7, currentAccount: 7))
        // Strict: an unstamped event, and any event after sign-out (nil current
        // account), may not post at all.
        #expect(NotificationService.accountAllowsPost(eventAccount: nil, currentAccount: 7) == false)
        #expect(NotificationService.accountAllowsPost(eventAccount: 8, currentAccount: nil) == false)
        #expect(NotificationService.accountAllowsPost(eventAccount: nil, currentAccount: nil) == false)
    }

    /// The payload carries ids only, so a banner never repeats the message body.
    @Test func payloadCarriesOnlyIDs() {
        #expect(NotificationAction.userInfo(guild: fixtureGuild, channel: fixtureGeneral, message: fixtureMessage)
                == ["guild": String(fixtureGuild), "channel": String(fixtureGeneral), "message": String(fixtureMessage)])
        #expect(NotificationAction.userInfo(guild: nil, channel: fixtureGeneral, message: fixtureMessage)
                == ["channel": String(fixtureGeneral), "message": String(fixtureMessage)])
    }
}

private actor NotificationFixture: DiscordClientService {
    static let guild: Snowflake = 100
    static let general: Snowflake = 101
    static let random: Snowflake = 102
    static let message: Snowflake = 900

    private var sent: [(channel: Snowflake, content: String)] = []
    private var acknowledged: [(channel: Snowflake, message: Snowflake)] = []
    private var jumps: [Snowflake] = []
    private var hidden: Set<Snowflake> = []
    private var failsSends = false

    nonisolated var supportsReadStates: Bool { true }

    func hide(_ channel: Snowflake) { hidden.insert(channel) }
    func failSends(_ value: Bool) { failsSends = value }
    func sentMessages() -> [(channel: Snowflake, content: String)] { sent }
    func acknowledgements() -> [(channel: Snowflake, message: Snowflake)] { acknowledged }
    func jumped() -> [Snowflake] { jumps }

    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] {
        [.guild(Guild(id: Self.guild, name: "Guild", iconHue: 0)), .guild(Guild(id: 200, name: "Other", iconHue: 1))]
    }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channelVisibilities(guild: Snowflake) async -> [Snowflake: ChannelVisibilityState] {
        Dictionary(uniqueKeysWithValues: hidden.map { ($0, ChannelVisibilityState.denied) })
    }
    func channels(guild: Snowflake) async throws -> [Channel] {
        if guild == 200 { return [Channel(id: 201, guildID: guild, name: "other", kind: .text, position: 0)] }
        return [Channel(id: Self.general, guildID: guild, name: "general", kind: .text, position: 0),
         Channel(id: Self.random, guildID: guild, name: "random", kind: .text, position: 1, slowmode: 60)]
    }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        [Message(id: Self.message, channelID: channel, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0),
                 content: "fixture", timestamp: Date(timeIntervalSince1970: 1_700_000_000))]
    }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        jumps.append(message)
        return try await messages(channel: channel, before: nil, limit: limit)
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        if failsSends { throw DiscordServiceError.unknownChannel }
        sent.append((channel, draft.content))
        return Message(id: 901, channelID: channel, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0),
                       content: draft.content, timestamp: Date(timeIntervalSince1970: 1_700_000_100), nonce: draft.nonce)
    }
    func acknowledge(channel: Snowflake, message: Snowflake) async throws {
        acknowledged.append((channel, message))
    }
}

@Suite @MainActor struct NotificationActionModelTests {
    @Test func unvisitedGuildCanBeAcknowledgedAndAnswered() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let prior = model.selectedChannelID
        await model.performNotificationAction(.markRead(channel: 201, message: 900, guild: 200))
        #expect(await service.acknowledgements().contains { $0.channel == 201 })
        #expect(model.selectedChannelID == prior)
        await model.performNotificationAction(.reply(channel: 201, text: "ok", guild: 200))
        #expect(await service.sentMessages().first?.channel == 201)
        #expect(model.selectedChannelID == 201)
    }

    @Test func openSelectsTheChannelAndJumpsToTheMessage() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.performNotificationAction(.open(channel: NotificationFixture.random,
                                                    message: NotificationFixture.message))
        #expect(model.selectedChannelID == NotificationFixture.random)
        #expect(await service.jumped() == [NotificationFixture.message])
        #expect(model.deepLinkError == nil)
    }

    @Test func replySendsToTheNotifiedChannel() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.performNotificationAction(.reply(channel: NotificationFixture.random, text: "on my way"))
        let sent = await service.sentMessages()
        #expect(sent.count == 1)
        #expect(sent.first?.channel == NotificationFixture.random)
        #expect(sent.first?.content == "on my way")
        #expect(model.deepLinkError == nil)
        #expect(model.slowmodeRemaining(for: NotificationFixture.random) > 0)
        await model.performNotificationAction(.reply(channel: NotificationFixture.random, text: "too soon"))
        #expect(await service.sentMessages().count == 1)
    }

    @Test func failedReplyIsReported() async {
        let service = NotificationFixture()
        await service.failSends(true)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.performNotificationAction(.reply(channel: NotificationFixture.random, text: "on my way"))
        #expect(model.timeline(for: NotificationFixture.random).lastError != nil)
        #expect(await service.sentMessages().isEmpty)
    }

    @Test func markReadAcknowledgesWithoutMovingTheWindow() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        for id in [NotificationFixture.message, NotificationFixture.message + 1] {
            model.inbox.record(IncomingNotification(channel: NotificationFixture.random, message: id, guild: fixtureGuild,
                authorID: 2, authorName: "Ada", content: "hey", mentionsMe: true, isDM: false))
        }
        await model.performNotificationAction(.markRead(channel: NotificationFixture.random,
                                                        message: NotificationFixture.message))
        #expect(model.inbox.entries.map(\.isUnread) == [true, false])
        let acknowledged = await service.acknowledgements()
        #expect(acknowledged.count == 1)
        #expect(acknowledged.first?.channel == NotificationFixture.random)
        #expect(acknowledged.first?.message == NotificationFixture.message)
        #expect(model.selectedChannelID == NotificationFixture.general)
    }

    @Test func channelThatIsGoneSetsTheError() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.performNotificationAction(.open(channel: 999, message: NotificationFixture.message))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == NotificationFixture.general)

        await model.performNotificationAction(.reply(channel: 999, text: "hi"))
        #expect(model.deepLinkError != nil)
        #expect(await service.sentMessages().isEmpty)

        await model.performNotificationAction(.markRead(channel: 999, message: NotificationFixture.message))
        #expect(model.deepLinkError != nil)
        #expect(await service.acknowledgements().isEmpty)
    }

    @Test func hiddenChannelSetsTheError() async {
        let service = NotificationFixture()
        await service.hide(NotificationFixture.random)
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()

        await model.performNotificationAction(.open(channel: NotificationFixture.random,
                                                    message: NotificationFixture.message))
        #expect(model.deepLinkError != nil)
        #expect(model.selectedChannelID == NotificationFixture.general)
        #expect(await service.jumped().isEmpty)
    }

    @Test func actionForAnotherAccountRoutesInsteadOfActing() async {
        let service = NotificationFixture()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        let me = model.currentUser?.id
        var routed: [(Snowflake, NotificationIntent)] = []
        model.notificationAccountRouter = { account, intent in routed.append((account, intent)) }

        await model.performNotificationAction(.open(channel: NotificationFixture.random,
                                                    message: NotificationFixture.message),
                                              account: 999)
        #expect(routed.count == 1)
        #expect(routed.first?.0 == 999)
        #expect(model.selectedChannelID == NotificationFixture.general,
                "another account's intent is never opened as the active account")

        routed = []
        await model.performNotificationAction(.open(channel: NotificationFixture.random,
                                                    message: NotificationFixture.message),
                                              account: me)
        #expect(routed.isEmpty)
        #expect(model.selectedChannelID == NotificationFixture.random)
    }
}
