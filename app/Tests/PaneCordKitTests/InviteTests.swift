import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose invite writes always fail, so the model's error path is reachable.
private struct FailingInviteService: DiscordClientService {
    private let base = MockDiscordClient()

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func createChannelInvite(channel: Snowflake, maxAge: Int, maxUses: Int, temporary: Bool, unique: Bool) async throws -> ChannelInvite {
        throw DiscordServiceError.sendFailed("invite writes unavailable")
    }
    func channelInvites(channel: Snowflake) async throws -> [ChannelInvite] {
        throw DiscordServiceError.sendFailed("invite reads unavailable")
    }
    func deleteInvite(code: String) async throws {
        throw DiscordServiceError.sendFailed("invite writes unavailable")
    }
}

/// The first guild and its first text channel, which every invite test needs.
private func firstGuildAndChannel(_ service: MockDiscordClient) async throws -> (Snowflake, Snowflake) {
    let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
    let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text }?.id)
    return (guild, channel)
}

@Test func theMockCreatesListsAndRevokesAnInvite() async throws {
    let service = MockDiscordClient()
    let (guild, channel) = try await firstGuildAndChannel(service)
    #expect(try await service.channelInvites(channel: channel).isEmpty)
    let created = try await service.createChannelInvite(channel: channel, maxAge: 3_600, maxUses: 10,
                                                        temporary: true, unique: true)
    #expect(created.channelID == channel)
    #expect(created.guildID == guild)
    #expect(created.maxAge == 3_600)
    #expect(created.maxUses == 10)
    #expect(created.temporary)
    #expect(created.uses == 0)
    #expect(created.inviter != nil)
    #expect(created.expiresAt != nil)
    #expect(try await service.channelInvites(channel: channel).map(\.code) == [created.code])
    #expect(try await service.guildInvites(guild: guild).map(\.code) == [created.code])
    try await service.deleteInvite(code: created.code)
    #expect(try await service.channelInvites(channel: channel).isEmpty)
    #expect(try await service.guildInvites(guild: guild).isEmpty)
}

@Test func aNeverExpiringInviteCarriesNoExpiry() async throws {
    let service = MockDiscordClient()
    let (_, channel) = try await firstGuildAndChannel(service)
    let created = try await service.createChannelInvite(channel: channel, maxAge: 0, maxUses: 0,
                                                        temporary: false, unique: true)
    #expect(created.expiresAt == nil)
    #expect(created.expiryText == "Never expires")
    #expect(created.usesText == "0 uses, unlimited")
}

@Test func theMockRejectsInvalidInviteInput() async throws {
    let service = MockDiscordClient()
    let (_, channel) = try await firstGuildAndChannel(service)
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.createChannelInvite(channel: 0, maxAge: 0, maxUses: 0, temporary: false, unique: true)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.createChannelInvite(channel: channel, maxAge: 604_801, maxUses: 0, temporary: false, unique: true)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.createChannelInvite(channel: channel, maxAge: 0, maxUses: 101, temporary: false, unique: true)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.channelInvites(channel: 0)
    }
    await #expect(throws: DiscordServiceError.self) {
        _ = try await service.guildInvites(guild: 0)
    }
    await #expect(throws: DiscordServiceError.self) {
        try await service.deleteInvite(code: "missing")
    }
}

@MainActor
@Test func loadingCreatingAndRevokingAnInviteUpdatesBothCaches() async throws {
    let service = MockDiscordClient()
    let (guild, channel) = try await firstGuildAndChannel(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.loadChannelInvites(channel: channel)
    #expect(model.invitesByChannel[channel]?.isEmpty == true)
    #expect(model.inviteError == nil)

    let created = await model.createInvite(channel: channel, maxAge: 86_400, maxUses: 5)
    let code = try #require(created?.code)
    #expect(model.invitesByChannel[channel]?.map(\.code) == [code])

    await model.loadGuildInvites(guild: guild)
    #expect(model.guildInvitesByGuild[guild]?.map(\.code) == [code])

    #expect(await model.revokeInvite(code))
    #expect(model.invitesByChannel[channel]?.isEmpty == true)
    #expect(model.guildInvitesByGuild[guild]?.isEmpty == true)
    #expect(model.inviteError == nil)
}

@MainActor
@Test func aFailedInviteCallReportsTheErrorAndKeepsTheCache() async {
    let model = AppModel(service: FailingInviteService(), persistsAppearance: false)
    await model.loadChannelInvites(channel: 5)
    #expect(model.inviteError != nil)
    #expect(model.invitesByChannel[5] == nil)
    #expect(await model.createInvite(channel: 5, maxAge: 0, maxUses: 0) == nil)
    #expect(model.inviteError != nil)
    #expect(await model.revokeInvite("abc123") == false)
    #expect(model.inviteError != nil)
}

@MainActor
@Test func aZeroChannelOrEmptyCodeIsRejectedWithoutCallingTheService() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    #expect(await model.createInvite(channel: 0, maxAge: 0, maxUses: 0) == nil)
    #expect(model.inviteError != nil)
    await model.loadChannelInvites(channel: 0)
    #expect(model.inviteError != nil)
    await model.loadGuildInvites(guild: 0)
    #expect(model.inviteError != nil)
    #expect(await model.revokeInvite("") == false)
    #expect(model.inviteError != nil)
}

@Test func theProjectionMapsCountsDatesAndTheInviter() {
    let invite = CoreDiscordClient.invite(ChannelInviteView(
        code: "abc123",
        guildId: 9,
        channelId: 5,
        inviter: AccountUser(id: 1, username: "jordan", displayName: "Jordan", bot: false,
                             avatarUrl: nil, status: nil, activities: [], activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil),
        uses: 2,
        maxUses: 10,
        maxAge: 3_600,
        temporary: true,
        createdAt: "2026-11-19T10:00:00Z",
        expiresAt: "2026-11-19T11:00:00Z"))
    #expect(invite.code == "abc123")
    #expect(invite.guildID == 9)
    #expect(invite.channelID == 5)
    #expect(invite.inviter?.id == 1)
    #expect(invite.uses == 2)
    #expect(invite.maxUses == 10)
    #expect(invite.maxAge == 3_600)
    #expect(invite.temporary)
    #expect(invite.createdAt != nil)
    #expect(invite.expiresAt != nil)
    #expect(invite.url?.absoluteString == "https://discord.gg/abc123")
}

@Test func theProjectionKeepsAnUnparseableDateNil() {
    let invite = CoreDiscordClient.invite(ChannelInviteView(
        code: "abc123", guildId: nil, channelId: 5, inviter: nil, uses: 0, maxUses: 0,
        maxAge: 0, temporary: false, createdAt: "not a date", expiresAt: nil))
    #expect(invite.createdAt == nil)
    #expect(invite.expiresAt == nil)
    #expect(invite.guildID == nil)
    #expect(invite.inviter == nil)
    #expect(invite.isActive)
}

@Test func usesAndExpiryReadAsSentences() {
    #expect(ChannelInvite(code: "a", uses: 2, maxUses: 10).usesText == "2 of 10 uses")
    #expect(ChannelInvite(code: "a", uses: 2, maxUses: 0).usesText == "2 uses, unlimited")
    #expect(ChannelInvite(code: "a", maxAge: 0).expiryText == "Never expires")
    #expect(ChannelInvite(code: "a", maxAge: 86_400).expiryText == "Expires in 1 day")
    #expect(ChannelInvite(code: "a", maxAge: 604_800).expiryText == "Expires in 7 days")
    #expect(ChannelInvite(code: "a", maxAge: 3_600).expiryText == "Expires in 1 hour")
    #expect(ChannelInvite(code: "a", maxAge: 1_800).expiryText == "Expires in 1 hour")
    #expect(ChannelInvite(code: "a", maxAge: 21_600).expiryText == "Expires in 6 hours")
}

@Test func anExpiredInviteIsInactiveAndSaysSo() {
    let expired = ChannelInvite(code: "a", maxAge: 3_600, expiresAt: Date().addingTimeInterval(-60))
    #expect(!expired.isActive)
    #expect(expired.expiryText == "Expired")
    let live = ChannelInvite(code: "a", maxAge: 3_600, expiresAt: Date().addingTimeInterval(60))
    #expect(live.isActive)
    #expect(live.expiryText == "Expires in 1 hour")
}

@Test func theLifetimeAndUseChoicesCoverTheServerCeilings() {
    #expect(InviteLifetime.allCases.map(\.rawValue).max() == 604_800)
    #expect(InviteLifetime.allCases.contains { $0.rawValue == 0 })
    #expect(InviteUseLimit.allCases.map(\.rawValue).max() == 100)
    #expect(InviteUseLimit.allCases.contains { $0.rawValue == 0 })
    #expect(InviteLifetime.oneDay.title == "1 day")
    #expect(InviteUseLimit.one.title == "1 use")
    #expect(InviteUseLimit.ten.title == "10 uses")
    #expect(InviteUseLimit.unlimited.title == "No limit")
}
