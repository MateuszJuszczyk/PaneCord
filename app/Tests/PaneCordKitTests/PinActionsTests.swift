import Foundation
import Testing
@testable import PaneCordKit

/// Implements only the required members, so `setPin` resolves to the protocol default.
private actor PinFixture: DiscordClientService {
    func currentUser() async throws -> User { User(id: 1, username: "me", displayName: "Me", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Suite @MainActor struct PinActionsTests {
    private func client() -> MockDiscordClient {
        MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 10)
    }

    /// The oldest message of the first DM, which the mock's three-message fallback never covers.
    private func oldestMessage(_ client: MockDiscordClient) async throws -> (channel: Snowflake, message: Message) {
        let channel = try #require(try await client.privateChannels().first?.id)
        let history = try await client.messages(channel: channel, before: nil, limit: 10)
        return (channel, try #require(history.first))
    }

    @Test func mockPinThenUnpinRoundTripsThroughPins() async throws {
        let client = client()
        let (channel, target) = try await oldestMessage(client)
        try await client.setPin(channel: channel, message: target.id, pinned: true)
        let pinned = try await client.pins(channel: channel)
        #expect(pinned.contains { $0.id == target.id })
        try await client.setPin(channel: channel, message: target.id, pinned: false)
        let unpinned = try await client.pins(channel: channel)
        #expect(unpinned.contains { $0.id == target.id } == false)
    }

    @Test func mockPinRejectsUnknownMessage() async throws {
        let client = client()
        let (channel, _) = try await oldestMessage(client)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.setPin(channel: channel, message: 999_999_999, pinned: true)
        }
    }

    @Test func mockPinRejectsZeroIDs() async throws {
        let client = client()
        let (channel, target) = try await oldestMessage(client)
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.setPin(channel: 0, message: target.id, pinned: true)
        }
        await #expect(throws: DiscordServiceError.unknownChannel) {
            try await client.setPin(channel: channel, message: 0, pinned: true)
        }
    }

    @Test func setPinnedUpdatesTheCache() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, target) = try await oldestMessage(client)
        await model.setPinned(target, pinned: true)
        #expect(model.pinnedMessageIDs[channel]?.contains(target.id) == true)
        #expect(model.pinError == nil)
        await model.setPinned(target, pinned: false)
        #expect(model.pinnedMessageIDs[channel]?.contains(target.id) == false)
        #expect(model.pinError == nil)
    }

    @Test func refreshPinsRecordsTheServerList() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, target) = try await oldestMessage(client)
        try await client.setPin(channel: channel, message: target.id, pinned: true)
        let pins = await model.refreshPins(channel: channel)
        #expect(pins?.map(\.id) == [target.id])
        #expect(model.pinnedMessageIDs[channel] == [target.id])
    }

    @Test func pinErrorIsSetOnFailureAndClearedByTheNextSuccess() async throws {
        let client = client()
        let model = AppModel(service: client, persistsAppearance: false)
        let (channel, target) = try await oldestMessage(client)
        let unknown = Message(id: 999_999_999, channelID: channel, author: target.author,
                              content: "", timestamp: target.timestamp)
        await model.setPinned(unknown, pinned: true)
        #expect(model.pinError != nil)
        #expect(model.pinnedMessageIDs[channel]?.contains(unknown.id) != true)
        await model.setPinned(target, pinned: true)
        #expect(model.pinError == nil)
        #expect(model.pinnedMessageIDs[channel]?.contains(target.id) == true)
    }

    @Test func protocolDefaultSetPinThrows() async throws {
        let fixture = PinFixture()
        await #expect(throws: MessageSearchError.notImplemented) {
            try await fixture.setPin(channel: 1, message: 2, pinned: true)
        }
    }
}
