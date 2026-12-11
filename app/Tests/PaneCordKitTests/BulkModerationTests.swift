import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

/// A mock account whose moderation writes fail for a chosen set of members, so the bulk
/// path's partial-failure reporting is reachable without a second service implementation.
private actor ModerationFailingService: DiscordClientService {
    private let base = MockDiscordClient()
    private var refused: Set<Snowflake> = []

    func refuse(_ users: Set<Snowflake>) { refused = users }

    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func guildRoles(guild: Snowflake) async throws -> [Role] { try await base.guildRoles(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func modifyGuildMember(guild: Snowflake, user: Snowflake, nick: String?, clearNick: Bool,
                           roles: [Snowflake]?) async throws -> Member {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("nickname refused") }
        return try await base.modifyGuildMember(guild: guild, user: user, nick: nick,
                                                clearNick: clearNick, roles: roles)
    }
    func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("timeout refused") }
        return try await base.timeoutGuildMember(guild: guild, user: user, until: until)
    }
    func kickGuildMember(guild: Snowflake, user: Snowflake) async throws {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("kick refused") }
        try await base.kickGuildMember(guild: guild, user: user)
    }
    func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws {
        if refused.contains(user) { throw DiscordServiceError.sendFailed("ban refused") }
        try await base.banGuildMember(guild: guild, user: user, deleteMessageSeconds: deleteMessageSeconds)
    }
}

private func firstGuild(_ service: DiscordClientService) async throws -> Snowflake {
    try #require(try await service.guilds().first?.allGuilds.first?.id)
}

/// A model already scoped to the first guild, with its member list and roles loaded.
@MainActor
private func scopedModel(_ service: DiscordClientService) async throws -> (AppModel, Snowflake) {
    let guild = try await firstGuild(service)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(guild))
    await model.refreshMembers()
    await model.loadRoles(guild: guild)
    return (model, guild)
}

/// Two members of the guild that are not the signed-in user.
@MainActor
private func others(_ model: AppModel, _ guild: Snowflake, count: Int = 2) throws -> [Member] {
    let me = model.currentUser?.id
    let members = (model.membersByGuild[guild] ?? []).filter { $0.id != me }
    return Array(members.prefix(count))
}

// MARK: - The result value

@Test func aResultIsCompleteOnlyWhenNothingFailed() {
    #expect(BulkModerationResult(succeeded: [1, 2]).isComplete)
    #expect(BulkModerationResult(succeeded: [1, 2]).attempted == 2)
    #expect(BulkModerationResult(succeeded: [1], failed: [2]).isComplete == false)
    #expect(BulkModerationResult(succeeded: [1], failed: [2]).attempted == 2)
    #expect(BulkModerationResult().isComplete)
    #expect(BulkModerationResult().attempted == 0)
}

@Test func permissionsAreAvailableOnlyWhenOneIsHeld() {
    #expect(ModerationPermissions().canModerate == false)
    #expect(ModerationPermissions(canKick: true).canModerate)
    #expect(ModerationPermissions(canBan: true).canModerate)
    #expect(ModerationPermissions(canTimeout: true).canModerate)
    #expect(ModerationPermissions(canRename: true).canModerate)
}

// MARK: - Reading the permissions

@MainActor
@Test func thePermissionsComeFromTheSignedInMembersRoles() async throws {
    let service = MockDiscordClient()
    let (model, guild) = try await scopedModel(service)
    // The mock seeds every role with an empty bitfield, so nothing is granted at first.
    #expect(model.moderationPermissions(guild: guild).canModerate == false)

    await service.mockGrantModeration(guild: guild)
    await model.refreshMembers()

    let granted = model.moderationPermissions(guild: guild)
    #expect(granted.canKick)
    #expect(granted.canBan)
    #expect(granted.canTimeout)
    #expect(granted.canRename)
}

@MainActor
@Test func anAdministratorHoldsEveryModerationPermission() async throws {
    let service = MockDiscordClient()
    let (model, guild) = try await scopedModel(service)
    // ADMINISTRATOR grants every permission at once, so reading only the named bits
    // would hide every moderation control from an administrator.
    #expect(model.moderationPermissions(guild: guild).canModerate == false)

    await service.mockGrantAdministrator(guild: guild)
    await model.refreshMembers()

    let granted = model.moderationPermissions(guild: guild)
    #expect(granted.canKick)
    #expect(granted.canBan)
    #expect(granted.canTimeout)
    #expect(granted.canRename)
}

@MainActor
@Test func aPermissionGrantedToEveryoneIsInherited() async throws {
    let service = MockDiscordClient()
    let guild = try await firstGuild(service)
    // @everyone carries the guild id and is not in a member's role list, so it has to be
    // read from the guild's own roles. The grant lands before the role cache is filled,
    // because `loadRoles` loads once and never refetches.
    await service.mockGrantEveryone(guild: guild, flag: .kickMembers)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.select(scope: .guild(guild))
    await model.refreshMembers()
    await model.loadRoles(guild: guild)

    let granted = model.moderationPermissions(guild: guild)
    #expect(granted.canKick)
    #expect(!granted.canBan)
}

@MainActor
@Test func anUnknownGuildGrantsNothing() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    #expect(model.moderationPermissions(guild: 999).canModerate == false)
}

// MARK: - Nicknames

@MainActor
@Test func aNicknameIsAppliedToEverySelectedMember() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let members = try others(model, guild)
    #expect(members.count == 2)

    let result = await model.applyNickname("  Renamed  ", to: members)
    #expect(result.succeeded == members.map(\.id))
    #expect(result.isComplete)
    for member in members {
        let updated = try #require(model.membersByGuild[guild]?.first { $0.id == member.id })
        #expect(updated.nickname == "Renamed")
    }
}

@MainActor
@Test func anEmptyNicknameClearsIt() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let members = try others(model, guild, count: 1)
    #expect(await model.applyNickname("Temporary", to: members).isComplete)

    let result = await model.applyNickname("   ", to: members)
    #expect(result.isComplete)
    let updated = try #require(model.membersByGuild[guild]?.first { $0.id == members[0].id })
    #expect(updated.nickname == nil)
}

@MainActor
@Test func bulkRefusedNicknameIsReportedAndTheRestStillApply() async throws {
    let service = ModerationFailingService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.refuse([members[0].id])

    let result = await model.applyNickname("Renamed", to: members)
    #expect(result.succeeded == [members[1].id])
    #expect(result.failed == [members[0].id])
    #expect(result.isComplete == false)
    #expect(model.memberLoadError != nil)
}

@MainActor
@Test func theSignedInMemberIsNeverRenamed() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let me = try #require(model.membersByGuild[guild]?.first { $0.id == model.currentUser?.id })
    let result = await model.applyNickname("Renamed", to: [me])
    #expect(result.succeeded.isEmpty)
    #expect(result.failed == [me.id])
}

// MARK: - Timeouts

@MainActor
@Test func aTimeoutIsAppliedAndCleared() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let members = try others(model, guild)
    let until = Date().addingTimeInterval(600)

    let applied = await model.applyTimeout(until, to: members)
    #expect(applied.succeeded == members.map(\.id))
    for member in members {
        let updated = try #require(model.membersByGuild[guild]?.first { $0.id == member.id })
        #expect(updated.timeoutUntil == until)
    }

    let cleared = await model.applyTimeout(nil, to: members)
    #expect(cleared.isComplete)
    for member in members {
        let updated = try #require(model.membersByGuild[guild]?.first { $0.id == member.id })
        #expect(updated.timeoutUntil == nil)
    }
}

@MainActor
@Test func bulkRefusedTimeoutIsReported() async throws {
    let service = ModerationFailingService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.refuse([members[1].id])

    let result = await model.applyTimeout(Date().addingTimeInterval(60), to: members)
    #expect(result.succeeded == [members[0].id])
    #expect(result.failed == [members[1].id])
}

// MARK: - Kicks and bans

@MainActor
@Test func everySelectedMemberIsKicked() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let members = try others(model, guild)
    let result = await model.kick(members)
    #expect(result.succeeded == members.map(\.id))
    #expect(result.isComplete)
}

@MainActor
@Test func everySelectedMemberIsBanned() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let members = try others(model, guild)
    let result = await model.ban(members)
    #expect(result.succeeded == members.map(\.id))
    #expect(result.isComplete)
}

@MainActor
@Test func bulkRefusedKickIsReportedAndTheRestStillGo() async throws {
    let service = ModerationFailingService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.refuse([members[0].id])

    let result = await model.kick(members)
    #expect(result.succeeded == [members[1].id])
    #expect(result.failed == [members[0].id])
}

@MainActor
@Test func bulkRefusedBanIsReportedAndTheRestStillGo() async throws {
    let service = ModerationFailingService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.refuse([members[1].id])

    let result = await model.ban(members)
    #expect(result.succeeded == [members[0].id])
    #expect(result.failed == [members[1].id])
}

@MainActor
@Test func theSignedInMemberIsNeverKickedOrBanned() async throws {
    let (model, guild) = try await scopedModel(MockDiscordClient())
    let me = try #require(model.membersByGuild[guild]?.first { $0.id == model.currentUser?.id })
    #expect(await model.kick([me]).failed == [me.id])
    #expect(await model.ban([me]).failed == [me.id])
}

// MARK: - Outside a guild

@MainActor
@Test func everyBulkActionFailsOutsideAGuildScope() async {
    let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
    let member = Member(user: User(id: 5, username: "a", displayName: "A", avatarHue: 0), roles: [])
    // Outside a guild nothing is attempted, and "not attempted" is not a refusal.
    let nickname = await model.applyNickname("x", to: [member])
    #expect(nickname.failed.isEmpty && nickname.notAttempted == [5])
    #expect(nickname.isComplete == false)
    #expect(await model.applyTimeout(nil, to: [member]).notAttempted == [5])
    #expect(await model.kick([member]).notAttempted == [5])
    #expect(await model.ban([member]).notAttempted == [5])
}

/// Holds every ban/kick response until released, recording the members it was asked about.
private actor GatedModerationService: DiscordClientService {
    private let base = MockDiscordClient()
    private var expired = false
    private var known = true
    private var permitted = true
    func expire() { expired = true }
    func configure(known: Bool, permitted: Bool) {
        self.known = known
        self.permitted = permitted
    }
    func guildStanding() async -> [Snowflake: GuildStanding] {
        guard known else { return [:] }
        return await base.guildStanding()
    }
    func guildPermissions() async -> [Snowflake: UInt64] {
        guard permitted else { return [:] }
        return await base.guildPermissions()
    }
    private var held = true
    private var waiter: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?
    private(set) var banCalls: [Snowflake] = []
    private var refused: Set<Snowflake> = []
    func refuse(_ users: Set<Snowflake>) { refused = users }
    func waitForBan() async {
        if waiter != nil { return }
        await withCheckedContinuation { entered = $0 }
    }
    func release() { held = false; waiter?.resume(); waiter = nil }
    private func gate() async {
        if held { await withCheckedContinuation { waiter = $0; entered?.resume(); entered = nil } }
    }
    func currentUser() async throws -> User { try await base.currentUser() }
    func guilds() async throws -> [GuildNode] { try await base.guilds() }
    func channels(guild: Snowflake) async throws -> [Channel] { try await base.channels(guild: guild) }
    func privateChannels() async throws -> [PrivateChannel] { try await base.privateChannels() }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        try await base.messages(channel: channel, before: before, limit: limit)
    }
    func members(guild: Snowflake) async throws -> [Member] { try await base.members(guild: guild) }
    func guildRoles(guild: Snowflake) async throws -> [Role] { try await base.guildRoles(guild: guild) }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        try await base.sendMessage(channel: channel, draft: draft)
    }
    func kickGuildMember(guild: Snowflake, user: Snowflake) async throws {
        permitted = false
        try await base.kickGuildMember(guild: guild, user: user)
    }
    func timeoutGuildMember(guild: Snowflake, user: Snowflake, until: Date?) async throws -> Member {
        permitted = false
        return try await base.timeoutGuildMember(guild: guild, user: user, until: until)
    }
    func addGuildMemberRole(guild: Snowflake, user: Snowflake, role: Snowflake) async throws {
        permitted = false
        try await base.addGuildMemberRole(guild: guild, user: user, role: role)
    }
    func banGuildMember(guild: Snowflake, user: Snowflake, deleteMessageSeconds: Int?) async throws {
        banCalls.append(user)
        await gate()
        if expired { throw CoreError.AuthInvalid }
        if refused.contains(user) { throw DiscordServiceError.sendFailed("ban refused") }
        try await base.banGuildMember(guild: guild, user: user, deleteMessageSeconds: deleteMessageSeconds)
    }
}

@MainActor
@Test func bulkStoppingASeriesLeavesTheRestNotAttempted() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild, count: 3)
    #expect(members.count == 3)

    let series = Task { await model.ban(members) }
    await service.waitForBan()
    model.cancelBulkSeries()
    await service.release()
    let result = await series.value
    #expect(result.succeeded == [members[0].id], "the member already in flight stays done")
    #expect(result.failed.isEmpty)
    #expect(result.notAttempted == [members[1].id, members[2].id])
    #expect(await service.banCalls == [members[0].id], "no further requests after the stop")
}

@MainActor
@Test func bulkRefusalBeforeTheStopStaysFailedAndTheRestNotAttempted() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild, count: 3)
    await service.refuse([members[0].id])

    let series = Task { await model.ban(members) }
    await service.waitForBan()
    model.cancelBulkSeries()
    await service.release()
    let result = await series.value
    #expect(result.succeeded.isEmpty)
    #expect(result.failed == [members[0].id], "a per-member refusal is reported, not hidden")
    #expect(result.notAttempted == [members[1].id, members[2].id])
}

@MainActor
@Test func bulkCancellingTheTaskStopsTheSeriesBetweenMembers() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild, count: 3)

    let series = Task { await model.ban(members) }
    await service.waitForBan()
    series.cancel()
    await service.release()
    let result = await series.value
    #expect(result.succeeded == [members[0].id])
    #expect(result.notAttempted == [members[1].id, members[2].id])
}

@MainActor
@Test func bulkSeriesConfirmedForAnotherGuildAppliesNowhere() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild, count: 2)
    await service.release()

    let result = await model.ban(members, guild: guild + 999)
    #expect(result.succeeded.isEmpty && result.failed.isEmpty)
    #expect(result.notAttempted == members.map(\.id))
    #expect(await service.banCalls.isEmpty)

    // The matching guild applies as before.
    let applied = await model.ban(members, guild: guild)
    #expect(applied.succeeded == members.map(\.id))
}

@MainActor
@Test func bulkSwitchingGuildMidSeriesStopsTheRest() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild, count: 3)

    let series = Task { await model.ban(members, guild: guild) }
    await service.waitForBan()
    await model.select(scope: .home)
    await service.release()
    let result = await series.value
    #expect(result.succeeded == [members[0].id], "the in-flight member completes on the captured guild")
    #expect(result.failed.isEmpty)
    #expect(result.notAttempted == [members[1].id, members[2].id])
    #expect(await service.banCalls == [members[0].id])
}


// MARK: - The sheet's duration labels

@MainActor
@Test func bulkModerationTimeoutChoicesHaveLabels() {
    #expect(MemberListView.timeoutChoices == [1, 5, 10, 60, 1_440, 10_080])
    for minutes in MemberListView.timeoutChoices {
        let title = MemberListView.durationTitle(minutes)
        #expect(!title.isEmpty)
        #expect(title.contains("\(minutes < 60 ? minutes : minutes < 1_440 ? minutes / 60 : minutes / 1_440)"))
    }
}

@MainActor
@Test func bulkModerationStopsOnInvalidSession() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.release()
    await service.expire()
    let result = await model.ban(members, guild: guild)
    #expect(await service.banCalls == [members[0].id])
    #expect(result.failed == [members[0].id])
    #expect(result.notAttempted == [members[1].id])
}

@MainActor
@Test func bulkModerationRechecksStandingAndPermissionBetweenWrites() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    await service.configure(known: false, permitted: true)
    #expect(await model.ban(members, guild: guild).notAttempted == members.map(\.id))
    await service.configure(known: true, permitted: true)
    let task = Task { await model.ban(members, guild: guild) }
    await service.waitForBan()
    await service.configure(known: true, permitted: false)
    await service.release()
    let result = await task.value
    #expect(result.succeeded == [members[0].id])
    #expect(result.notAttempted == [members[1].id])
    #expect(await service.banCalls == [members[0].id])
}

@MainActor
@Test func bulkPermissionLossStopsRolesTimeoutAndKickAfterOneWrite() async throws {
    let service = GatedModerationService()
    let (model, guild) = try await scopedModel(service)
    let members = try others(model, guild)
    let role = try #require(model.assignableRoles(guild: guild).first)
    let roles = await model.applyRole(role, to: members, adding: true, guild: guild)
    #expect(roles.succeeded == [members[0].id])
    #expect(roles.notAttempted == [members[1].id])
    await service.configure(known: true, permitted: true)
    let timeout = await model.applyTimeout(nil, to: members, guild: guild)
    #expect(timeout.succeeded == [members[0].id])
    #expect(timeout.notAttempted == [members[1].id])
    await service.configure(known: true, permitted: true)
    let kick = await model.kick(members, guild: guild)
    #expect(kick.succeeded == [members[0].id])
    #expect(kick.notAttempted == [members[1].id])
}
