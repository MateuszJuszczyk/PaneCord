import Foundation
import Testing
@testable import PaneCordKit

private func person(_ id: Snowflake, _ name: String) -> User {
    User(id: id, username: name.lowercased(), displayName: name, avatarHue: 0)
}

private func relationship(_ id: Snowflake, _ kind: UInt64?) -> RelationshipEntry {
    RelationshipEntry(id: id, kind: kind, nickname: nil, user: nil)
}

private actor RequestFixture: DiscordClientService {
    let me = person(1, "Me")
    let friend = person(2, "Friend")
    let stranger = person(3, "Stranger")
    /// Absent means the account has no relationship with that user.
    var kinds: [Snowflake: UInt64] = [2: 1, 3: 3]
    var failActions = false
    var pending = true
    var actions: [(String, Snowflake)] = []

    func setKind(_ kind: UInt64?, user: Snowflake) { kinds[user] = kind }
    func setFailActions(_ value: Bool) { failActions = value }
    func recordedActions() -> [(String, Snowflake)] { actions }

    private func label(_ action: FriendAction) -> String {
        switch action {
        case .add: "add"
        case .accept: "accept"
        case .remove: "remove"
        case .block: "block"
        case .ignore: "ignore"
        case .unignore: "unignore"
        }
    }

    func relationships() async -> [RelationshipEntry] {
        kinds.map { RelationshipEntry(id: $0.key, kind: $0.value, nickname: nil, user: nil) }
    }
    func relationshipAction(_ action: FriendAction, user: Snowflake) async throws {
        actions.append((label(action), user))
        if failActions { throw DiscordServiceError.unknownChannel }
        switch action {
        case .add: kinds[user] = 4
        case .accept: kinds[user] = 1
        case .remove: kinds[user] = nil
        case .block: kinds[user] = 2
        case .ignore, .unignore: break
        }
    }
    func acceptMessageRequest(channel: Snowflake) async throws {
        actions.append(("accept-message", channel))
        guard channel == 11, pending, !failActions else { throw DiscordServiceError.unknownChannel }
        pending = false
    }
    func currentUser() async throws -> User { me }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] {
        [PrivateChannel(id: 10, recipients: [friend]),
         PrivateChannel(id: 11, recipients: [stranger], isMessageRequest: pending),
         PrivateChannel(id: 12, recipients: [friend, stranger], name: "Group")]
    }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] {
        [Message(id: 100, channelID: channel, author: stranger, content: "hey there", timestamp: Date(timeIntervalSince1970: 0))]
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test func classificationUsesTheDiscordFlagRegardlessOfFriendship() {
    let ordinary = PrivateChannel(id: 9, recipients: [person(3, "Stranger")])
    let dm = PrivateChannel(id: 10, recipients: [person(3, "Stranger")], isMessageRequest: true)
    #expect(!MessageRequest.isRequest(ordinary, relationship: nil))
    #expect(!MessageRequest.isRequest(ordinary, relationship: relationship(3, 3)))
    #expect(MessageRequest.isRequest(dm, relationship: nil))
    let unresolved = PrivateChannel(id: 13, recipients: [], isMessageRequest: true)
    #expect(MessageRequest.isRequest(unresolved, relationship: nil))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, 0)))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, 3)))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, 1)))
    #expect(!MessageRequest.isRequest(dm, relationship: relationship(3, 2)))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, 4)))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, 99)))
    #expect(MessageRequest.isRequest(dm, relationship: relationship(3, nil)))
}

@Test func groupDMIsNeverARequest() {
    let group = PrivateChannel(id: 12, recipients: [person(2, "Friend"), person(3, "Stranger")], name: "Group")
    #expect(!MessageRequest.isRequest(group, relationship: nil))
    #expect(!MessageRequest.isRequest(group, relationship: relationship(2, 3)))
    let groupWithOneRecipient = PrivateChannel(id: 14, recipients: [person(2, "Friend")], isGroup: true, isMessageRequest: true)
    #expect(!MessageRequest.isRequest(groupWithOneRecipient, relationship: nil))
    #expect(!MessageRequest.isRequest(PrivateChannel(id: 13, recipients: []), relationship: nil))
}

@Test @MainActor func modelSplitsAcceptedConversationsFromRequests() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.acceptedPrivateChannels.map(\.id) == [10, 12])
    #expect(model.messageRequests.map(\.id) == [11])
    #expect(!model.acceptedPrivateChannels.contains { $0.id == 11 })
    #expect(model.isMessageRequest(11))
    #expect(!model.isMessageRequest(10))
    #expect(!model.isMessageRequest(12))
}

@Test @MainActor func acceptingMovesTheConversationIntoTheOrdinaryList() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(await model.acceptMessageRequest(11))
    #expect(model.messageRequests.isEmpty)
    #expect(model.acceptedPrivateChannels.map(\.id) == [10, 11, 12])
    #expect(model.requestError == nil)
    #expect(await service.recordedActions().map(\.0) == ["accept-message"])
}

@Test @MainActor func acceptingWithoutARelationshipKeepsThePersonOutsideFriends() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.setKind(nil, user: 3)
    await model.refreshRelationships()
    #expect(model.messageRequests.map(\.id) == [11])
    #expect(await model.acceptMessageRequest(11))
    #expect(await service.recordedActions().map(\.0) == ["accept-message"])
    #expect(await service.recordedActions().map(\.1) == [11])
    #expect(await service.relationships().allSatisfy { $0.id != 3 })
    #expect(model.messageRequests.isEmpty)
}

@Test @MainActor func blockingMovesTheConversationIntoTheOrdinaryList() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(await model.blockMessageRequest(11))
    #expect(model.messageRequests.isEmpty)
    #expect(model.acceptedPrivateChannels.map(\.id) == [10, 11, 12])
    #expect(model.requestError == nil)
    #expect(await service.recordedActions().map(\.0) == ["block"])
}

@Test @MainActor func requestErrorSurvivesFailureAndClearsOnSuccess() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await service.setFailActions(true)
    #expect(!(await model.acceptMessageRequest(11)))
    #expect(model.requestError != nil)
    #expect(model.messageRequests.map(\.id) == [11])
    await service.setFailActions(false)
    #expect(await model.acceptMessageRequest(11))
    #expect(model.requestError == nil)
    #expect(model.messageRequests.isEmpty)
}

@Test @MainActor func requestPreviewsReadTheNewestMessage() async {
    let service = RequestFixture()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    await model.loadRequestPreviews()
    #expect(model.requestPreviews[11] == "hey there")
    #expect(model.requestPreviews[10] == nil)
}

@Test @MainActor func mockSeedsARequestAndAnAcceptedDM() async throws {
    let service = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 4)
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    #expect(model.messageRequests.count == 1)
    #expect(model.acceptedPrivateChannels.count >= 2)
    #expect(model.acceptedPrivateChannels.contains { $0.isGroup })
    let request = try #require(model.messageRequests.first)
    #expect(await model.acceptMessageRequest(request.id))
    #expect(model.messageRequests.isEmpty)
    #expect(model.acceptedPrivateChannels.contains { $0.id == request.id })
}
