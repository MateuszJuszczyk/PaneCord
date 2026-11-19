import Foundation
import Testing
@testable import PaneCordKit

@MainActor
@Suite struct IgnoreUserTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await model.refreshFriends()
        return model
    }

    @Test func ignoringAUserMarksTheRelationship() async throws {
        let model = await self.model()
        let entry = try #require(model.friends.first)
        #expect(!entry.ignored)
        await model.performFriendAction(.ignore, user: entry.id)
        let updated = try #require(model.friends.first { $0.id == entry.id })
        #expect(updated.ignored)
        #expect(updated.kind == entry.kind, "ignoring does not change the relationship kind")
    }

    @Test func unignoringClearsTheFlag() async throws {
        let model = await self.model()
        let entry = try #require(model.friends.first)
        await model.performFriendAction(.ignore, user: entry.id)
        #expect(model.friends.first { $0.id == entry.id }?.ignored == true)
        await model.performFriendAction(.unignore, user: entry.id)
        #expect(model.friends.first { $0.id == entry.id }?.ignored == false)
    }

    @Test func ignoringIsIdempotent() async throws {
        let model = await self.model()
        let entry = try #require(model.friends.first)
        await model.performFriendAction(.ignore, user: entry.id)
        await model.performFriendAction(.ignore, user: entry.id)
        #expect(model.friends.first { $0.id == entry.id }?.ignored == true)
        #expect(model.friendActions[entry.id] == nil, "the action settles")
    }

    @Test func ignoringDoesNotBlock() async throws {
        let model = await self.model()
        let entry = try #require(model.friends.first)
        await model.performFriendAction(.ignore, user: entry.id)
        let updated = try #require(model.friends.first { $0.id == entry.id })
        #expect(updated.kind != 2, "an ignored user is not blocked")
    }

    @Test func theMockRejectsIgnoringYourself() async throws {
        let mock = MockDiscordClient()
        let me = try await mock.currentUser().id
        await #expect(throws: (any Error).self) {
            try await mock.relationshipAction(.ignore, user: me)
        }
    }

    @Test func aRelationshipEntryDefaultsToNotIgnored() {
        let entry = RelationshipEntry(id: 1, kind: 1, nickname: nil, user: nil)
        #expect(!entry.ignored)
    }
}
