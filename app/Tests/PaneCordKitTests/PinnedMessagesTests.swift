import Foundation
import Testing
@testable import PaneCordKit

@Test func mockPinsAreChannelScopedAndDeterministic() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 1_700_000_000), messagesPerChannel: 10)
    let channels = try await client.privateChannels()
    let channel = try #require(channels.first?.id)
    let history = try await client.messages(channel: channel, before: nil, limit: 10)
    let pins = try await client.pins(channel: channel)
    #expect(pins.map(\.id) == Array(history.suffix(3).reversed()).map(\.id))
    #expect(pins.allSatisfy { $0.channelID == channel })
}
