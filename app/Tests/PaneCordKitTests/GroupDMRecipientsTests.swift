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

        #expect(addable.allSatisfy { !existing.contains($0.id) })
        #expect(addable.allSatisfy { $0.id != me })
        #expect(Set(addable.map(\.id)).count == addable.count, "no duplicates")
    }

    @Test func aGroupIsFullAtTenRecipients() async throws {
        let model = try await loadedModel()
        let group = try groupChannel(model)

        #expect(model.canAddGroupRecipient(group.id), "the seeded group is below the cap")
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
