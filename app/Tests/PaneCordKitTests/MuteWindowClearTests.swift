import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A stored mute window is cleared by sending an explicit null, not by sending a
/// zero-length window, so the server drops the override instead of keeping one.
@MainActor @Suite struct MuteWindowClearTests {
    private let window = ChannelMuteWindow(selectedTimeWindow: 3_600,
                                           endTime: Date(timeIntervalSince1970: 1_700_003_600))

    @Test func clearingAChannelWindowDropsItFromTheMock() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        _ = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                        muted: true, muteWindow: window)
        let stored = try await client.readChannelNotifications(guild: 1, channel: 2)
        #expect(stored.muteWindow == window)

        let cleared = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                                  muted: false, clearMuteWindow: true)
        #expect(cleared.muteWindow == nil)
        #expect(cleared.muted == false)
        let reread = try await client.readChannelNotifications(guild: 1, channel: 2)
        #expect(reread.muteWindow == nil)
    }

    @Test func clearingAGuildWindowDropsItFromTheMock() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let guild = try #require(try await client.guilds().first?.allGuilds.first?.id)
        _ = try await client.updateGuildNotifications(guild: guild, messageNotifications: nil,
                                                      muted: true, muteWindow: window)
        #expect(try await client.readGuildNotifications(guild: guild).muteWindow == window)

        let cleared = try await client.updateGuildNotifications(guild: guild, messageNotifications: nil,
                                                                muted: false, clearMuteWindow: true)
        #expect(cleared.muteWindow == nil)
        #expect(cleared.muted == false)
        #expect(try await client.readGuildNotifications(guild: guild).muteWindow == nil)
    }

    @Test func aClearWinsOverAWindowSentInTheSameCall() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        _ = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                        muted: true, muteWindow: window)
        let cleared = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                                  muted: false, muteWindow: window,
                                                                  clearMuteWindow: true)
        #expect(cleared.muteWindow == nil)
    }

    @Test func aWriteWithoutAClearKeepsTheStoredWindow() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        _ = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                        muted: true, muteWindow: window)
        let changed = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: 0,
                                                                  muted: nil)
        #expect(changed.muteWindow == window)
    }

    @Test func unmutingAGuildClearsTheCachedWindow() async throws {
        let service = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
        let model = AppModel(service: service, persistsAppearance: false)

        await model.saveGuildNotifications(guild: guild, muted: true, muteWindow: window)
        #expect(model.guildNotificationsByGuild[guild]?.muteWindow == window)

        await model.unmuteGuild(guild)
        #expect(model.guildNotificationsByGuild[guild]?.muteWindow == nil)
        #expect(model.guildNotificationsByGuild[guild]?.muted == false)
        #expect(model.guildNotificationError == nil)
    }

    @Test func theChannelSheetClearsTheWindowWhenItFallsBackToTheServerDefault() async throws {
        let service = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        _ = try await service.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil,
                                                         muted: true, muteWindow: window)
        let model = ChannelNotificationsModel(guild: 1, channel: 2, service: service)
        await model.load()
        #expect(model.settings?.muteWindow == window)

        await model.useServerDefault()
        #expect(model.settings?.muteWindow == nil)
        #expect(model.settings?.muted == false)
        #expect(model.error == nil)
        #expect(try await service.readChannelNotifications(guild: 1, channel: 2).muteWindow == nil)
    }
}
