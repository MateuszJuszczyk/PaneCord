import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ChannelMuteWindowTests {
    private func settingsView(endTime: String?) -> ChannelNotificationSettingsView {
        ChannelNotificationSettingsView(known: true, messageNotifications: 1, muted: true,
                                        muteConfig: ChannelMuteConfig(selectedTimeWindow: 3600, endTime: endTime),
                                        suppressEveryone: true, suppressRoles: false,
                                        guildMessageNotifications: 1, guildMuted: false)
    }

    @Test func mockRoundTripsTheMuteWindowAndSuppressionFlags() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let end = Date(timeIntervalSince1970: 1_700_003_600)
        let updated = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil, muted: true,
                                                                  muteWindow: ChannelMuteWindow(selectedTimeWindow: 3600, endTime: end),
                                                                  suppressEveryone: true, suppressRoles: true)
        #expect(updated.muteWindow == ChannelMuteWindow(selectedTimeWindow: 3600, endTime: end))
        #expect(updated.suppressEveryone == true)
        #expect(updated.suppressRoles == true)
        let read = try await client.readChannelNotifications(guild: 1, channel: 2)
        #expect(read == updated)
        let other = try await client.readChannelNotifications(guild: 1, channel: 3)
        #expect(other.muteWindow == nil)
    }

    @Test func mockKeepsFieldsAnUpdateDidNotSend() async throws {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        _ = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: nil, muted: true,
                                                        muteWindow: ChannelMuteWindow(selectedTimeWindow: 900, endTime: nil),
                                                        suppressEveryone: true, suppressRoles: nil)
        let changed = try await client.updateChannelNotifications(guild: 1, channel: 2, messageNotifications: 0, muted: nil)
        #expect(changed.muteWindow == ChannelMuteWindow(selectedTimeWindow: 900, endTime: nil))
        #expect(changed.suppressEveryone == true)
        #expect(changed.suppressRoles == nil)
        #expect(changed.messageNotifications == 0)
    }

    @Test func malformedEndTimeMapsToNil() {
        let settings = CoreDiscordClient.notificationSettings(settingsView(endTime: "not a date"))
        #expect(settings.muteWindow?.selectedTimeWindow == 3600)
        #expect(settings.muteWindow?.endTime == nil)
        #expect(settings.suppressEveryone == true)
        #expect(settings.suppressRoles == false)
    }

    @Test func endTimeParsesBothIsoForms() throws {
        let plain = try #require(CoreDiscordClient.notificationSettings(settingsView(endTime: "2026-01-01T00:00:00Z")).muteWindow?.endTime)
        let fractional = try #require(CoreDiscordClient.notificationSettings(settingsView(endTime: "2026-01-01T00:00:00.000Z")).muteWindow?.endTime)
        #expect(plain == fractional)
        #expect(CoreDiscordClient.notificationSettings(settingsView(endTime: nil)).muteWindow?.endTime == nil)
    }

    @Test func durationsMatchTheOfferedWindows() {
        #expect(ChannelMuteDuration.all.map(\.seconds) == [900, 3600, 28_800, 86_400, 0])
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(ChannelMuteDuration.all[0].window(from: now) == ChannelMuteWindow(selectedTimeWindow: 900, endTime: now.addingTimeInterval(900)))
        #expect(ChannelMuteDuration.all[4].window(from: now) == ChannelMuteWindow(selectedTimeWindow: 0, endTime: nil))
    }

    @Test func choosingADurationSendsItsSecondsAndEndTime() async {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let model = ChannelNotificationsModel(guild: 1, channel: 2, service: client)
        await model.load()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        await model.mute(for: ChannelMuteDuration.all[1], now: now)
        #expect(model.error == nil)
        #expect(model.settings?.muted == true)
        #expect(model.settings?.muteWindow == ChannelMuteWindow(selectedTimeWindow: 3600, endTime: now.addingTimeInterval(3600)))
        let stored = try? await client.readChannelNotifications(guild: 1, channel: 2)
        #expect(stored?.muteWindow?.selectedTimeWindow == 3600)
    }

    @Test func indefiniteMuteSendsAZeroWindowWithoutAnEndTime() async {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let model = ChannelNotificationsModel(guild: 1, channel: 2, service: client)
        await model.load()
        await model.mute(for: ChannelMuteDuration.all[4], now: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(model.settings?.muteWindow == ChannelMuteWindow(selectedTimeWindow: 0, endTime: nil))
        #expect(model.settings?.muted == true)
    }

    @Test func serverDefaultClearsTheWindowAndUnmutes() async {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let model = ChannelNotificationsModel(guild: 1, channel: 2, service: client)
        await model.load()
        await model.mute(for: ChannelMuteDuration.all[2], now: Date(timeIntervalSince1970: 1_700_000_000))
        await model.useServerDefault()
        #expect(model.settings?.muted == false)
        #expect(model.settings?.muteWindow == ChannelMuteWindow(selectedTimeWindow: 0, endTime: nil))
    }

    @Test func suppressionTogglesRoundTripThroughTheModel() async {
        let client = MockDiscordClient(now: Date(timeIntervalSince1970: 0))
        let model = ChannelNotificationsModel(guild: 1, channel: 2, service: client)
        await model.load()
        await model.save(suppressEveryone: true)
        await model.save(suppressRoles: true)
        #expect(model.settings?.suppressEveryone == true)
        #expect(model.settings?.suppressRoles == true)
        let stored = try? await client.readChannelNotifications(guild: 1, channel: 2)
        #expect(stored?.suppressEveryone == true)
    }
}
