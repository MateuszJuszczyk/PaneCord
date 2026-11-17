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
