import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor @Suite struct NewMessageTests {
    private func loadedModel() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        await model.refreshFriends()
        return model
    }

    @Test func actionFollowsTheSelectionSize() {
        typealias Action = AppModel.NewMessageAction
        #expect(Action(selected: 0) == .none)
        #expect(Action(selected: 1) == .direct)
        #expect(Action(selected: 2) == .group)
        #expect(Action(selected: 9) == .group)
        #expect(Action(selected: 10) == .tooMany)
    }

    @Test func candidatesAreUniqueSortedAndExcludeMeAndBots() async throws {
        let model = await loadedModel()
        let me = try #require(model.currentUser?.id)
        let users = model.newMessageCandidates
        #expect(!users.isEmpty)
        #expect(users.allSatisfy { $0.id != me && !$0.isBot })
        #expect(Set(users.map(\.id)).count == users.count)
        let names = users.map(\.displayName)
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        #expect(AppModel.filterCandidates(users, query: "  ").count == users.count)
        let first = try #require(users.first)
        #expect(AppModel.filterCandidates(users, query: first.username.uppercased()).contains { $0.id == first.id })
        #expect(AppModel.filterCandidates(users, query: "zzzz-no-such-person").isEmpty)
    }

    @Test func onePersonOpensTheDirectMessage() async throws {
        let model = await loadedModel()
        let dm = try #require(model.privateChannels.first { !$0.isGroup && $0.recipients.count == 1 })
        let user = try #require(dm.recipients.first)
        let opened = await model.startConversation(with: [user.id])
        #expect(opened)
        #expect(model.selectedChannelID == dm.id)
    }

    @Test func severalPeopleCreateAGroupAndNoneOrTooManyDoNothing() async throws {
        let model = await loadedModel()
        let candidates = model.newMessageCandidates.prefix(2).map(\.id)
        try #require(candidates.count == 2)
        let before = model.selectedChannelID
        #expect(await model.startConversation(with: Array(candidates)))
        #expect(model.selectedChannelID != nil && model.selectedChannelID != before)
        #expect(await model.startConversation(with: []) == false)
        #expect(await model.startConversation(with: (1...10).map { Snowflake($0) }) == false)
    }
}
