import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

private actor ChannelNavigationService: DiscordClientService {
    nonisolated let loadsChannelsOnDemand = true
    var listing: ChannelNavigationListing?
    var calls = 0
    var memberRequests = 0
    var memberPresentations = 0
    var memberEdits = 0
    var kicks = 0
    var bans = 0
    var channelEdits = 0
    var channelCreates = 0
    var channelDeletes = 0
    var held = false
    var waiter: CheckedContinuation<ChannelNavigationListing?, Never>?
    func pause() { held = true }
    var waiting: Bool { waiter != nil }
    func release(_ value: ChannelNavigationListing?) { held = false; waiter?.resume(returning: value); waiter = nil }
    static let channel = Channel(id: 101, guildID: 100, name: "general", kind: .text, position: 0)
    func set(_ value: ChannelNavigationListing?) { listing = value }
    func projectedChannels(guild: Snowflake) async -> ChannelNavigationListing? {
        if held { return await withCheckedContinuation { waiter = $0 } }
        return listing
    }
    func channels(guild: Snowflake) async throws -> [Channel] { calls += 1; return [Self.channel] }
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [.guild(Guild(id: 100, name: "Synthetic", iconHue: 0))] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func requestMembers(guild: Snowflake) async throws { memberRequests += 1 }
    func memberPresentation(guild: Snowflake, channel: Snowflake) async throws -> MemberPresentation {
        memberPresentations += 1
        return MemberPresentation(members: [], isLoading: false, isPartial: true)
    }
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool, roles: [Snowflake]?) async throws -> Member {
        memberEdits += 1
        let value = User(id: user, username: "fixture", displayName: "Fixture", avatarHue: 0)
        return Member(user: value, nickname: clearNick ? nil : nick, roles: [])
    }
    func kickGuildMember(guild: Snowflake, user: Snowflake) async throws { kicks += 1 }
    func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws { bans += 1 }
    func editChannel(_ channel: Channel, name: String?, topic: String?, clearTopic: Bool, slowmode: Int?, nsfw: Bool?) async throws -> Channel {
        channelEdits += 1
        var value = channel
        if let name { value.name = name }
        if clearTopic { value.topic = nil }
        if let topic { value.topic = topic }
        return value
    }
    func createGuildChannel(guild: Snowflake, name: String, kind: ChannelKind, parent: Snowflake?, topic: String?, region: String?) async throws -> Channel {
        channelCreates += 1
        return Channel(id: 999, guildID: guild, name: name, kind: kind, parentID: parent, position: 0, topic: topic, rtcRegion: region)
    }
    func deleteChannel(_ channel: Snowflake) async throws { channelDeletes += 1 }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test func channelProjectionKeepsThreadsAndUnknownDistinct() {
    func value(_ id: UInt64, _ kind: UInt64?, _ name: String?, member: ProjectedThreadMember? = nil) -> ProjectedGuildChannel {
        ProjectedGuildChannel(id: id, guildId: 100, kind: kind, name: name, position: nil, parentId: nil, topic: "topic", nsfw: true, rateLimitPerUser: nil, lastMessageId: nil, flags: nil, ownerId: nil, threadMetadata: nil, threadMember: member, voiceStartTime: nil, voiceStatus: nil)
    }
    let joined = ProjectedThreadMember(userId: 7, joinTimestamp: "2026-01-01T00:00:00Z", flags: nil)
    let listing = CoreDiscordClient.navigationListing(GuildChannelListing(guildId: 100, listReceived: true, channels: [value(101, 0, "general"), value(102, 11, "thread", member: joined), value(103, 999, "future")]))
    #expect(listing.channels.map(\.id) == [101])
    #expect(listing.threads.map(\.id) == [102])
    #expect(listing.threads.first?.isThreadMember == true)
    #expect(listing.knownIDs == [101, 102, 103])
    #expect(listing.channels.first?.isNSFW == true)
    #expect(!CoreDiscordClient.navigationListing(GuildChannelListing(guildId: 100, listReceived: true, channels: [value(104, 0, nil)])).usable)
}

@Test func channelFallbackAndSearchPartialListing() async throws {
    let service = ChannelNavigationService()
    _ = try await service.navigationChannels(guild: 100)
    await service.set(ChannelNavigationListing(received: false, channels: [], knownIDs: []))
    _ = try await service.navigationChannels(guild: 100)
    await service.set(ChannelNavigationListing(received: true, channels: [], knownIDs: []))
    #expect(try await service.navigationChannels(guild: 100).isEmpty)
    #expect(await service.calls == 2)
    _ = try await service.resolveSearchChannels(guild: 100, names: ["general"])
    #expect(await service.calls == 3)
    await service.set(ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101]))
    _ = try await service.resolveSearchChannels(guild: 100, names: ["general"])
    _ = try await service.resolveSearchChannels(guild: 100, names: ["101"])
    #expect(await service.calls == 3)
}

@Test @MainActor func channelGatewayDeletionAndResetAreLocal() async {
    let service = ChannelNavigationService()
    await service.set(ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101]))
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.selectedChannelID == 101)
    await service.set(ChannelNavigationListing(received: true, channels: [], knownIDs: []))
    await model.refreshProjectedChannels(guild: 100)
    #expect(model.selectedChannelID == nil)
    #expect(model.channelsByGuild[100] == [])
    model.handleSessionReset()
    await model.refreshProjectedChannels(guild: 100, reset: true)
    #expect(await service.calls == 0)
    await model.bootstrap() // Reset discards the account projection; restore it before retrying.
    await model.retryNavigation()
    #expect(await service.calls == 1)
}

@Test @MainActor func lateProjectedReadCannotOverrideNewScope() async {
    let service = ChannelNavigationService()
    let local = ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101])
    await service.set(local)
    let model = AppModel(service: service, persistsAppearance: false)
    await service.pause()
    let slow = Task { await model.select(scope: .guild(100)) }
    for _ in 0..<1000 { if await service.waiting { break }; await Task.yield() }
    #expect(await service.waiting)
    await model.select(scope: .home)
    await service.release(local)
    await slow.value
    #expect(model.scope == .home)
    #expect(model.selectedChannelID == nil)
    #expect(model.channelsByGuild[100] == nil)
    #expect(await service.calls == 0)
}

@Test @MainActor func resetPreservesSelectionAbsentFromPartialProjection() async {
    let service = ChannelNavigationService()
    await service.set(ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101]))
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.selectedChannelID == 101)
    await service.set(ChannelNavigationListing(received: true, channels: [], knownIDs: []))
    model.handleSessionReset()
    await model.refreshProjectedChannels(guild: 100, reset: true)
    #expect(model.selectedChannelID == 101)
    #expect(await service.calls == 0)
}

@Test @MainActor func memberSyncRequestsOnceAndRefreshesOnCompletion() async {
    let service = ChannelNavigationService()
    await service.set(ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101]))
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(await service.memberRequests == 1)
    let initial = await service.memberPresentations
    #expect(initial >= 1)
    await model.handleMembersChanged(guild: 100, complete: false)
    #expect(await service.memberPresentations == initial)
    await model.handleMembersChanged(guild: 100, complete: true)
    #expect(await service.memberPresentations == initial + 1)
    // A second channel selection in the same guild does not re-request the directory.
    await model.select(channel: 101)
    #expect(await service.memberRequests == 1)
}

@Test @MainActor func moderationAndChannelActionsCallTheService() async {
    let service = ChannelNavigationService()
    await service.set(ChannelNavigationListing(received: true, channels: [ChannelNavigationService.channel], knownIDs: [101]))
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let member = Member(user: User(id: 2, username: "two", displayName: "Two", avatarHue: 0), nickname: nil, roles: [])
    #expect(await model.modifyMember(member, nick: "nick", clearNick: false))
    #expect(await service.memberEdits == 1)
    #expect(await model.kickMember(member))
    #expect(await service.kicks == 1)
    #expect(await model.banMember(member))
    #expect(await service.bans == 1)
    #expect(await model.editChannel(ChannelNavigationService.channel, name: "renamed", topic: nil,
                                     clearTopic: false, slowmode: nil, nsfw: nil))
    #expect(await service.channelEdits == 1)
    #expect(await model.createChannel(guild: 100, name: "new", kind: .text, parent: nil, topic: nil) != nil)
    #expect(await service.channelCreates == 1)
    #expect(await model.deleteChannel(ChannelNavigationService.channel))
    #expect(await service.channelDeletes == 1)
}
