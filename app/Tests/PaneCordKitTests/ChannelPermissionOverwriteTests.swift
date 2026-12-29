import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A mock account whose overwrite mutations always fail, so the error path is reachable.
private struct OverwriteFailingService: DiscordClientService {
    private let base = MockDiscordClient()

    init() {}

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
    func channelPermissionOverwrites(channel: Snowflake) async throws -> [PermissionOverwrite] {
        try await base.channelPermissionOverwrites(channel: channel)
    }
    func setChannelPermissionOverwrite(channel: Snowflake, target: Snowflake, isRole: Bool, allow: UInt64, deny: UInt64) async throws {
        throw DiscordServiceError.sendFailed("permission overwrites unavailable")
    }
    func deleteChannelPermissionOverwrite(channel: Snowflake, target: Snowflake) async throws {
        throw DiscordServiceError.sendFailed("permission overwrites unavailable")
    }
}

/// Implements only the required surface, so the overwrite methods fall back to the protocol defaults.
private struct BareService: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "bare", displayName: "Bare", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message {
        throw DiscordServiceError.sendFailed("no transport")
    }
}

@Suite struct ChannelPermissionOverwriteTests {
    private func firstChannel(_ mock: MockDiscordClient) async throws -> Channel {
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
        return try #require(try await mock.channels(guild: guild).first { $0.kind == .text })
    }

    @Test func mockRoundTripsSetAndDelete() async throws {
        let mock = MockDiscordClient()
        let channel = try await firstChannel(mock)
        let seeded = try await mock.channelPermissionOverwrites(channel: channel.id)
        #expect(seeded.contains { $0.isRole })
        #expect(seeded.contains { !$0.isRole })

        let role = try #require(try await mock.guildRoles(guild: channel.guildID).first { $0.name == "Contributor" })
        #expect(seeded.contains { $0.target == role.id } == false)

        try await mock.setChannelPermissionOverwrite(channel: channel.id, target: role.id, isRole: true,
                                                     allow: PermissionFlag.viewChannel.bit,
                                                     deny: PermissionFlag.sendMessages.bit)
        let afterSet = try await mock.channelPermissionOverwrites(channel: channel.id)
        let added = try #require(afterSet.first { $0.target == role.id })
        #expect(added.isRole)
        #expect(added.state(of: .viewChannel) == .allow)
        #expect(added.state(of: .sendMessages) == .deny)
        #expect(added.state(of: .attachFiles) == .inherit)

        // A second set replaces the overwrite instead of adding another one.
        try await mock.setChannelPermissionOverwrite(channel: channel.id, target: role.id, isRole: true,
                                                     allow: 0, deny: 0)
        let afterReplace = try await mock.channelPermissionOverwrites(channel: channel.id)
        #expect(afterReplace.filter { $0.target == role.id }.count == 1)
        #expect(afterReplace.first { $0.target == role.id }?.allow == 0)

        try await mock.deleteChannelPermissionOverwrite(channel: channel.id, target: role.id)
        let afterDelete = try await mock.channelPermissionOverwrites(channel: channel.id)
        #expect(afterDelete.contains { $0.target == role.id } == false)
        #expect(afterDelete.count == seeded.count)
    }

    @Test func unknownChannelAndTargetAreRejected() async {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.channelPermissionOverwrites(channel: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            _ = try await mock.channelPermissionOverwrites(channel: 42)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.setChannelPermissionOverwrite(channel: 42, target: 7, isRole: true, allow: 0, deny: 0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.deleteChannelPermissionOverwrite(channel: 42, target: 7)
        }
    }

    @Test func nilOrUnparseableBitfieldMapsToZero() {
        let empty = CoreDiscordClient.permissionOverwrite(
            PermissionOverwriteView(target: 7, kind: 0, allow: nil, deny: nil))
        #expect(empty.allow == 0)
        #expect(empty.deny == 0)
        #expect(empty.isRole)

        let junk = CoreDiscordClient.permissionOverwrite(
            PermissionOverwriteView(target: 8, kind: 1, allow: "not a number", deny: ""))
        #expect(junk.allow == 0)
        #expect(junk.deny == 0)
        #expect(junk.isRole == false)

        let known = CoreDiscordClient.permissionOverwrite(
            PermissionOverwriteView(target: 9, kind: 0, allow: "1024", deny: "2048"))
        #expect(known.allow == PermissionFlag.viewChannel.bit)
        #expect(known.deny == PermissionFlag.sendMessages.bit)
    }

    @Test func triStateMapsToAllowAndDeny() {
        var overwrite = PermissionOverwrite(target: 1, isRole: true, allow: 0, deny: 0)
        #expect(overwrite.state(of: .sendMessages) == .inherit)

        overwrite.setState(.allow, for: .sendMessages)
        #expect(overwrite.allow == PermissionFlag.sendMessages.bit)
        #expect(overwrite.deny == 0)
        #expect(overwrite.state(of: .sendMessages) == .allow)

        overwrite.setState(.deny, for: .sendMessages)
        #expect(overwrite.allow == 0)
        #expect(overwrite.deny == PermissionFlag.sendMessages.bit)
        #expect(overwrite.state(of: .sendMessages) == .deny)

        overwrite.setState(.inherit, for: .sendMessages)
        #expect(overwrite.allow == 0)
        #expect(overwrite.deny == 0)

        // One flag never disturbs another.
        overwrite.setState(.allow, for: .viewChannel)
        overwrite.setState(.deny, for: .attachFiles)
        #expect(overwrite.state(of: .viewChannel) == .allow)
        #expect(overwrite.state(of: .attachFiles) == .deny)
        #expect(overwrite.state(of: .sendMessages) == .inherit)
        #expect(overwrite.allow == PermissionFlag.viewChannel.bit)
        #expect(overwrite.deny == PermissionFlag.attachFiles.bit)
    }

    @Test func permissionFlagsUseDiscordBitPositions() {
        #expect(PermissionFlag.createInvite.bit == 1 << 0)
        #expect(PermissionFlag.manageChannels.bit == 1 << 4)
        #expect(PermissionFlag.addReactions.bit == 1 << 6)
        #expect(PermissionFlag.viewChannel.bit == 1 << 10)
        #expect(PermissionFlag.sendMessages.bit == 1 << 11)
        #expect(PermissionFlag.manageMessages.bit == 1 << 13)
        #expect(PermissionFlag.embedLinks.bit == 1 << 14)
        #expect(PermissionFlag.attachFiles.bit == 1 << 15)
        #expect(PermissionFlag.readMessageHistory.bit == 1 << 16)
        #expect(PermissionFlag.connect.bit == 1 << 20)
        #expect(PermissionFlag.speak.bit == 1 << 21)
        #expect(PermissionFlag.muteMembers.bit == 1 << 22)
        #expect(PermissionFlag.deafenMembers.bit == 1 << 23)
        #expect(PermissionFlag.moveMembers.bit == 1 << 24)
        #expect(PermissionFlag.manageRoles.bit == 1 << 28)
        #expect(Set(PermissionFlag.all.map(\.bit)).count == PermissionFlag.all.count, "every bit is distinct")
    }

    @Test func serviceFailureSurfacesAnError() async throws {
        let service = OverwriteFailingService()
        let guild = try #require(try await service.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text })
        let before = try await service.channelPermissionOverwrites(channel: channel.id)
        #expect(!before.isEmpty)

        await #expect(throws: DiscordServiceError.sendFailed("permission overwrites unavailable")) {
            try await service.setChannelPermissionOverwrite(channel: channel.id, target: before[0].target,
                                                            isRole: before[0].isRole, allow: 0, deny: 0)
        }
        await #expect(throws: DiscordServiceError.sendFailed("permission overwrites unavailable")) {
            try await service.deleteChannelPermissionOverwrite(channel: channel.id, target: before[0].target)
        }

        let after = try await service.channelPermissionOverwrites(channel: channel.id)
        #expect(after == before, "a failed call changes nothing")
    }

    @Test func unimplementedServiceThrowsInsteadOfSucceeding() async {
        let service = BareService()
        await #expect(throws: MessageSearchError.notImplemented) {
            _ = try await service.channelPermissionOverwrites(channel: 1)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.setChannelPermissionOverwrite(channel: 1, target: 2, isRole: true, allow: 0, deny: 0)
        }
        await #expect(throws: MessageSearchError.notImplemented) {
            try await service.deleteChannelPermissionOverwrite(channel: 1, target: 2)
        }
    }
}

/// The draft behind the channel permission editor: what it shows, what counts as a change and
/// what is sent.
@Suite struct ChannelPermissionDraftTests {
    private let guild: Snowflake = 1
    private let role: Snowflake = 20
    private let member: Snowflake = 30
    /// A bit the editor has no row for (USE_EXTERNAL_EMOJIS).
    private let hidden: UInt64 = 1 << 18
    private let view = PermissionFlag.viewChannel.bit
    private let connect = PermissionFlag.connect.bit

    private struct Refused: Error {}

    private func draft(_ kind: ChannelKind = .text, _ overwrites: [PermissionOverwrite] = []) -> ChannelPermissionDraft {
        ChannelPermissionDraft(guild: guild, kind: kind, overwrites: overwrites)
    }

    // MARK: Filtering and grouping

    @Test func textChannelsOfferNoVoiceOrServerPermissions() {
        for kind in [ChannelKind.text, .announcement, .forum, .media] {
            #expect(ChannelPermissionGroup.groups(for: kind).map(\.group) == [.general, .text])
        }
    }

    @Test func voiceStageAndCategoryOfferWhatAppliesToThem() {
        func flags(_ kind: ChannelKind) -> [PermissionFlag] { ChannelPermissionGroup.groups(for: kind).flatMap(\.flags) }
        #expect(ChannelPermissionGroup.groups(for: .voice).map(\.group) == [.general, .voice, .text])
        #expect(flags(.voice).contains(.speak))
        #expect(flags(.voice).contains(.sendMessages), "a voice channel has a text chat")
        #expect(flags(.stage).contains(.connect))
        #expect(!flags(.stage).contains(.speak))
        #expect(!flags(.stage).contains(.deafenMembers))
        #expect(ChannelPermissionGroup.groups(for: .category).map(\.group) == [.general, .text, .voice])
    }

    @Test func noChannelOffersServerWidePermissionsOrRepeatsOne() {
        for kind in [ChannelKind.category, .text, .announcement, .forum, .media, .voice, .stage] {
            let flags = ChannelPermissionGroup.groups(for: kind).flatMap(\.flags)
            #expect(Set(flags).count == flags.count)
            for flag in [PermissionFlag.kickMembers, .banMembers, .manageNicknames, .moderateMembers, .administrator] {
                #expect(!flags.contains(flag))
            }
        }
    }

    // MARK: Dirty tracking

    @Test func everyoneIsAlwaysFirstAndNotAChangeByItself() {
        #expect(draft().entries.map(\.target) == [guild])
        #expect(!draft().isDirty)
        let filled = draft(.text, [.init(target: role, isRole: true, allow: view, deny: 0),
                                   .init(target: guild, isRole: true, allow: 0, deny: view)])
        #expect(filled.entries.map(\.target) == [guild, role])
        #expect(!filled.isDirty)
    }

    @Test func settingAndRevertingAPermissionIsClean() {
        var draft = draft()
        draft.setState(.deny, of: .sendMessages, for: guild)
        #expect(draft.hasChange(guild))
        draft.setState(.inherit, of: .sendMessages, for: guild)
        #expect(!draft.isDirty)
    }

    @Test func editsToSeveralEntriesAreKeptUntilReset() {
        var draft = draft(.text, [.init(target: role, isRole: true, allow: 0, deny: 0)])
        draft.setState(.allow, of: .viewChannel, for: role)
        draft.setState(.deny, of: .viewChannel, for: guild)
        draft.add(member, isRole: false)
        #expect([guild, role, member].allSatisfy(draft.hasChange))
        draft.reset()
        #expect(!draft.isDirty)
        #expect(draft.entries.map(\.target) == [guild, role])
    }

    @Test func removalCanBeUndoneAndANewEntryJustDisappears() {
        var draft = draft(.text, [.init(target: role, isRole: true, allow: view, deny: 0)])
        draft.remove(role)
        #expect(draft.isRemoved(role))
        #expect(draft.pendingChanges == [.delete(role)])
        draft.restore(role)
        #expect(!draft.isDirty)

        draft.add(member, isRole: false)
        draft.remove(member)
        #expect(!draft.isDirty)
        #expect(draft.entry(member) == nil)

        draft.remove(guild)
        #expect(draft.entry(guild) != nil, "@everyone cannot leave the list")
        #expect(!draft.isDirty)
    }

    // MARK: Bits

    @Test func bitsWithoutARowSurviveEveryEdit() {
        let start = PermissionOverwrite(target: guild, isRole: true, allow: hidden | 1 << 50, deny: 1 << 12)
        var draft = draft(.text, [start])
        for flag in ChannelPermissionGroup.groups(for: .text).flatMap(\.flags) {
            draft.setState(.allow, of: flag, for: guild)
            draft.setState(.deny, of: flag, for: guild)
            draft.setState(.inherit, of: flag, for: guild)
        }
        draft.setPrivate(true)
        draft.setPrivate(false)
        #expect(draft.entry(guild) == start)
        #expect(!draft.isDirty)
    }

    @Test func clearingAnEntryDropsHiddenBitsToo() {
        var draft = draft(.text, [.init(target: guild, isRole: true, allow: hidden, deny: view)])
        draft.clear(guild)
        #expect(draft.pendingChanges == [.set(.init(target: guild, isRole: true, allow: 0, deny: 0))])
    }

    // MARK: Private switch

    @Test func privateTextChannelDeniesOnlyViewChannel() {
        var draft = draft(.text, [.init(target: guild, isRole: true, allow: view | hidden, deny: connect)])
        #expect(!draft.isPrivate)
        draft.setPrivate(true)
        #expect(draft.isPrivate)
        #expect(draft.entry(guild) == .init(target: guild, isRole: true, allow: hidden, deny: connect | view))
        // Turning it off again takes back exactly what it changed.
        draft.setPrivate(false)
        #expect(draft.entry(guild) == .init(target: guild, isRole: true, allow: view | hidden, deny: connect))
        #expect(!draft.isDirty)
    }

    /// A voice channel nobody may join must not open up because the switch was tried out.
    @Test func thePrivateSwitchPutsBackAConnectDenyOfItsOwn() {
        var draft = draft(.voice, [.init(target: guild, isRole: true, allow: 0, deny: connect)])
        draft.setPrivate(true)
        #expect(draft.entry(guild)?.deny == view | connect)
        draft.setPrivate(false)
        #expect(draft.entry(guild)?.deny == connect && !draft.isDirty)
        // One that was saved as private opens for everyone.
        var saved = self.draft(.voice, [.init(target: guild, isRole: true, allow: 0, deny: view | connect)])
        saved.setPrivate(false)
        #expect(saved.entry(guild)?.deny == 0)
    }

    @Test(arguments: [ChannelKind.voice, .stage])
    func privateVoiceChannelAlsoDeniesConnect(kind: ChannelKind) {
        var draft = draft(kind)
        draft.setPrivate(true)
        #expect(draft.entry(guild)?.deny == view | connect)
        draft.setPrivate(false)
        #expect(draft.entry(guild)?.deny == 0)
        #expect(!draft.isDirty)
    }

    /// A reconnect must not close the editor over unsaved changes.
    @MainActor @Test func aNewSessionOfTheSameAccountKeepsTheEditorOpen() async throws {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let server = try #require(model.allGuilds.first)
        await model.select(scope: .guild(server.id))
        model.menuRequest = .channelPermissions(try #require(model.channelsByGuild[server.id]?.first))
        model.handleSessionReset(reconcilingSameAccount: true)
        #expect(model.menuRequest != nil)
        model.handleSessionReset()
        #expect(model.menuRequest == nil)
    }

    // MARK: Self-lockout

    @Test func goingPrivateWithoutAnOwnGrantLosesAccess() {
        var draft = draft()
        #expect(!draft.losesAccess(member: member, roles: [role]))
        draft.setPrivate(true)
        #expect(draft.losesAccess(member: member, roles: [role]))
        draft.add(role, isRole: true)
        #expect(draft.losesAccess(member: member, roles: [role]), "a neutral entry grants nothing")
        draft.setState(.allow, of: .viewChannel, for: role)
        #expect(!draft.losesAccess(member: member, roles: [role]))
        #expect(draft.losesAccess(member: member, roles: []), "someone else's role does not help")
        draft.add(member, isRole: false)
        draft.setState(.deny, of: .viewChannel, for: member)
        #expect(draft.losesAccess(member: member, roles: [role]), "the member's own entry wins")
    }

    @Test func removingTheOnlyOwnGrantLosesAccessButAnOldLockoutDoesNotWarn() {
        let everyone = PermissionOverwrite(target: guild, isRole: true, allow: 0, deny: view)
        var granted = draft(.text, [everyone, .init(target: role, isRole: true, allow: view, deny: 0)])
        granted.remove(role)
        #expect(granted.losesAccess(member: member, roles: [role]))
        #expect(!draft(.text, [everyone]).losesAccess(member: member, roles: [role]))
    }

    // MARK: Saving

    @Test func grantsGoOutBeforeEveryoneAndRemovalsLast() async {
        var draft = draft(.text, [.init(target: 21, isRole: true, allow: view, deny: 0)])
        draft.setPrivate(true)
        draft.remove(21)
        draft.add(role, isRole: true)
        draft.setState(.allow, of: .viewChannel, for: role)
        var sent: [Snowflake] = []
        let failures = await draft.save { sent.append($0.target) }
        #expect(sent == [role, guild, 21])
        #expect(failures.isEmpty)
        #expect(!draft.isDirty)
        #expect(draft.entries.map(\.target) == [guild, role])
    }

    @Test func aFailedGrantKeepsItsRowAndHoldsBackTheLockingChange() async {
        var draft = draft()
        draft.setPrivate(true)
        for target in [role, 21] {
            draft.add(target, isRole: true)
            draft.setState(.allow, of: .viewChannel, for: target)
        }
        let refused = role
        var sent: [Snowflake] = []
        let failures = await draft.save { change in
            sent.append(change.target)
            if change.target == refused { throw Refused() }
        }
        #expect(sent == [role, 21], "@everyone is not denied while a grant is missing")
        #expect(failures.map(\.target) == [role])
        #expect(draft.hasChange(role))
        #expect(draft.hasChange(guild))
        #expect(!draft.hasChange(21))
        #expect(draft.isPrivate, "the unsaved switch keeps its position")
        // The next attempt sends only what is left.
        sent = []
        _ = await draft.save { sent.append($0.target) }
        #expect(sent == [role, guild])
        #expect(!draft.isDirty)
    }

    @Test func aFailedRemovalStaysPending() async {
        var draft = draft(.text, [.init(target: member, isRole: false, allow: 0, deny: view)])
        draft.remove(member)
        let failures = await draft.save { _ in throw Refused() }
        #expect(failures.count == 1)
        #expect(draft.isRemoved(member))
        #expect(draft.isDirty)
    }

    @Test func savedDraftMatchesTheService() async throws {
        let mock = MockDiscordClient()
        let guild = try #require(try await mock.guilds().flatMap(\.allGuilds).first).id
        let channel = try #require(try await mock.channels(guild: guild).first { $0.kind == .text })
        let before = try await mock.channelPermissionOverwrites(channel: channel.id)
        var draft = ChannelPermissionDraft(guild: guild, kind: channel.kind, overwrites: before)
        draft.setPrivate(true)
        draft.remove(before[1].target)
        let failures = await draft.save { try await $0.send(to: mock, channel: channel.id) }
        #expect(failures.isEmpty)
        let after = try await mock.channelPermissionOverwrites(channel: channel.id)
        #expect(Set(after) == [before[0], .init(target: guild, isRole: true, allow: 0, deny: view)])
    }
}
