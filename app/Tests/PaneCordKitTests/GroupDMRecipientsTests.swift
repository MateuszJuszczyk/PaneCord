import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct GroupDMRecipientsTests {
    /// The seeded group DM, which the mock gives three recipients and a name.
    private func groupChannel(_ model: AppModel) throws -> PrivateChannel {
        try #require(model.privateChannels.first { $0.isGroup })
    }

    private func loadedModel() async throws -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await model.refreshFriends()
        return model
    }

    @Test func recipientsComeFromTheCachedChannel() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        let recipients = model.groupDMRecipients(group.id)
        #expect(recipients.count == group.recipients.count)
        #expect(recipients.map(\.id) == group.recipients.map(\.id))
        #expect(model.groupDMRecipients(999) == [], "an unknown channel has no recipients")
    }

    @Test func addableRecipientsExcludeMembersAndTheSignedInUser() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        let existing = Set(group.recipients.map(\.id))
        let me = try #require(model.currentUser?.id)
        let addable = model.addableGroupRecipients(group.id)

        let friends = Set(model.friends.filter { $0.kind == 1 }.map(\.id))
        #expect(addable.allSatisfy { friends.contains($0.id) })
        #expect(addable.allSatisfy { !existing.contains($0.id) })
        #expect(addable.allSatisfy { $0.id != me })
        #expect(Set(addable.map(\.id)).count == addable.count, "no duplicates")
    }

    @Test func aGroupIsFullAtTenRecipients() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        #expect(model.canAddGroupRecipient(group.id), "the seeded group is below the cap")
        let members = (100...108).map { User(id: UInt64($0), username: "member", displayName: "Member", avatarHue: 0) }
        model.privateChannels = [PrivateChannel(id: group.id, recipients: Array(members.prefix(8)), isGroup: true)]
        #expect(model.canAddGroupRecipient(group.id))
        model.privateChannels[0].recipients = members
        #expect(!model.canAddGroupRecipient(group.id))
        #expect(model.canAddGroupRecipient(999) == false, "an unknown channel cannot take one")
    }

    @Test func addingARecipientFoldsIntoTheCache() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)
        let candidate = try #require(model.addableGroupRecipients(group.id).first)

        let before = model.groupDMRecipients(group.id).count
        let ok = await model.addGroupRecipient(group.id, user: candidate.id)
        #expect(ok)

        let after = model.groupDMRecipients(group.id)
        #expect(after.count == before + 1)
        #expect(after.contains { $0.id == candidate.id })
        #expect(model.addableGroupRecipients(group.id).contains { $0.id == candidate.id } == false,
                "a new member is no longer a candidate")
    }

    @Test func removingARecipientFoldsIntoTheCache() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)
        let victim = try #require(model.groupDMRecipients(group.id).first)

        let before = model.groupDMRecipients(group.id).count
        let ok = await model.removeGroupRecipient(group.id, user: victim.id)
        #expect(ok)

        let after = model.groupDMRecipients(group.id)
        #expect(after.count == before - 1)
        #expect(after.contains { $0.id == victim.id } == false)
    }

    @Test func renamingAGroupUpdatesTheCachedName() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        let ok = await model.editGroupDM(group.id, name: "Renamed Group")
        #expect(ok)
        #expect(model.privateChannels.first { $0.id == group.id }?.name == "Renamed Group")

        let cleared = await model.editGroupDM(group.id, name: nil, clearName: true)
        #expect(cleared)
        #expect(model.privateChannels.first { $0.id == group.id }?.name == nil)
    }

    @Test func aFailedMutationReportsThroughTheLoadError() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        let ok = await model.addGroupRecipient(group.id, user: 999_999)
        #expect(ok == false)
        #expect(model.loadError != nil)
    }
}

/// Leaving a group DM must not go through the channel-delete route: that removes the
/// conversation for every recipient and only the owner may call it.
@MainActor @Suite struct GroupDMLeaveTests {
    private func loadedModel() async throws -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    @Test func leavingDropsTheConversationFromThisAccount() async throws {
        let model = try await loadedModel()
        let group = try #require(model.privateChannels.first { $0.isGroup })
        let before = model.privateChannels.count

        let left = await model.leaveConversation(group.id)
        #expect(left)
        #expect(model.privateChannels.count == before - 1)
        #expect(model.privateChannels.contains { $0.id == group.id } == false)
        #expect(model.loadError == nil)
    }

    @Test func leavingAnUnknownChannelFails() async throws {
        let model = try await loadedModel()
        let left = await model.leaveConversation(999)
        #expect(!left)
        #expect(model.loadError != nil)
    }

    @Test func theMockRefusesToLeaveAChannelItDoesNotHave() async throws {
        let mock = MockDiscordClient()
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.leaveGroupDM(0)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await mock.leaveGroupDM(999)
        }
    }
}

@MainActor @Suite struct GroupDMIconTests {
    private let upload = "data:image/png;base64,AQID"

    @Test func aConfirmedIconCanBeReplacedAndRemoved() async throws {
        var replaced = GroupDMIconFixture.group
        replaced.iconURL = GroupDMIconFixture.replacementIcon
        var removed = replaced
        removed.iconURL = nil
        let fixture = GroupDMIconFixture(replies: [.success(replaced), .success(removed)])
        let model = AppModel(service: fixture, persistsAppearance: false)
        await model.bootstrap()
        let group = try #require(model.privateChannels.first { $0.id == replaced.id })

        #expect(!(await model.editGroupDM(GroupDMIconFixture.direct.id, icon: upload)))
        #expect(await fixture.edits.isEmpty)
        #expect(await model.editGroupDM(group.id, icon: upload))
        #expect(model.privateChannels.first { $0.id == group.id }?.iconURL == replaced.iconURL)
        #expect(await model.editGroupDM(group.id, clearIcon: true))
        let updated = try #require(model.privateChannels.first { $0.id == group.id })
        #expect(updated.iconURL == nil)
        let expected: [GroupDMIconFixture.Edit] = [
            .init(channel: group.id, name: nil, clearName: false, icon: upload, clearIcon: false),
            .init(channel: group.id, name: nil, clearName: false, icon: nil, clearIcon: true),
        ]
        #expect(await fixture.edits == expected)
    }

    enum RejectedEdit: CaseIterable, Sendable {
        case missingReplacement, unconfirmedRemoval, wrongChannel, wrongKind, failure

        var reply: Result<PrivateChannel, DiscordServiceError> {
            switch self {
            case .missingReplacement:
                var group = GroupDMIconFixture.group
                group.iconURL = nil
                return .success(group)
            case .unconfirmedRemoval:
                return .success(GroupDMIconFixture.group)
            case .wrongChannel:
                var other = GroupDMIconFixture.otherGroup
                other.iconURL = GroupDMIconFixture.replacementIcon
                return .success(other)
            case .wrongKind:
                return .success(PrivateChannel(id: GroupDMIconFixture.group.id,
                                               recipients: GroupDMIconFixture.direct.recipients,
                                               iconURL: GroupDMIconFixture.replacementIcon))
            case .failure:
                return .failure(.unknownChannel)
            }
        }
    }

    @Test(arguments: RejectedEdit.allCases)
    func rejectedIconEditsPreserveCachedConversations(_ outcome: RejectedEdit) async throws {
        let fixture = GroupDMIconFixture(replies: [outcome.reply])
        let model = AppModel(service: fixture, persistsAppearance: false)
        await model.bootstrap()
        let group = try #require(model.privateChannels.first { $0.id == GroupDMIconFixture.group.id })
        let before = model.privateChannels
        let removing = outcome == .unconfirmedRemoval

        #expect(!(await model.editGroupDM(group.id, icon: removing ? nil : upload, clearIcon: removing)))
        #expect(model.privateChannels == before)
        #expect(model.loadError != nil)
        let expected = GroupDMIconFixture.Edit(channel: group.id, name: nil, clearName: false,
                                               icon: removing ? nil : upload, clearIcon: removing)
        #expect(await fixture.edits == [expected])
    }
}

private actor GroupDMIconFixture: DiscordClientService {
    private static let member = User(id: 2, username: "friend", displayName: "Friend", avatarHue: 0)
    static let group = PrivateChannel(id: 30, recipients: [member], name: "Group",
                                      isGroup: true, iconURL: URL(string: "https://example.test/old.png")!)
    static let otherGroup = PrivateChannel(id: 31, recipients: [member], name: "Other", isGroup: true)
    static let direct = PrivateChannel(id: 32, recipients: [member])
    static let replacementIcon = URL(string: "https://example.test/new.png")!

    struct Edit: Equatable, Sendable {
        let channel: Snowflake
        let name: String?
        let clearName: Bool
        let icon: String?
        let clearIcon: Bool
    }

    private var replies: [Result<PrivateChannel, DiscordServiceError>]
    private(set) var edits: [Edit] = []

    init(replies: [Result<PrivateChannel, DiscordServiceError>]) { self.replies = replies }

    func editGroupDM(channel: Snowflake, name: String?, clearName: Bool, icon: String?, clearIcon: Bool) async throws -> PrivateChannel {
        edits.append(Edit(channel: channel, name: name, clearName: clearName, icon: icon, clearIcon: clearIcon))
        guard !replies.isEmpty else { throw DiscordServiceError.unknownChannel }
        return try replies.removeFirst().get()
    }

    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [Self.group, Self.otherGroup, Self.direct] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}
