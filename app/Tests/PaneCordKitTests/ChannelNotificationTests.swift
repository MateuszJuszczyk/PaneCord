import Foundation
import Testing
@testable import PaneCordKit

@Test func notificationUpdatesPreserveOtherFieldsAndChannels() async throws {
    let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
    let original = try await client.readChannelNotifications(guild: 1, channel: 2)
    let changed = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: 0, muted: nil)
    #expect(changed.messageNotifications == 0)
    #expect(changed.muted == original.muted)
    let muted = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil, muted: true)
    #expect(muted.messageNotifications == 0)
    #expect(muted.muted == true)
    #expect(try await client.readChannelNotifications(guild: 1, channel: 3) == original)
    #expect(try await client.readChannelNotifications(guild: 1, channel: 2) == muted)
}
