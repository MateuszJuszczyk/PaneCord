import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// A projection with no preference reported yet, which is the state before READY.
private func noSettings() -> UserSettingsView {
    UserSettingsView(theme: nil, locale: nil, messageDisplayCompact: nil, inlineAttachmentMedia: nil,
                     renderEmbeds: nil, gifAutoPlay: nil, animateEmoji: nil,
                     explicitContentFilter: nil, friendSourceFlags: nil,
                     defaultGuildsRestricted: nil, restrictedGuilds: [],
                     filterRequests: nil, unfilteredGuilds: [],
                     allowAccessibilityDetection: nil, detectPlatformAccounts: nil,
                     passwordless: nil, contactSyncEnabled: nil,
                     activityJoiningRestricted: nil, viewNsfwGuilds: nil, viewNsfwCommands: nil,
                     developerMode: nil, disableGamesTab: nil, enableTtsCommand: nil,
                     streamNotificationsEnabled: nil, showCurrentGame: nil)
}

@Test func folderAndGuildOrderFollowSettingsRatherThanReadyOrder() {
    let snapshot = AccountProjection(user: nil, guilds: [
        AccountGuild(id: 1, name: "One", iconUrl: "https://cdn.discordapp.com/icons/1/hash.webp"),
        AccountGuild(id: 2, name: "Two", iconUrl: nil), AccountGuild(id: 3, name: "Three", iconUrl: nil)
    ], folders: [AccountFolder(id: nil, name: nil, color: nil, guildIds: [2]),
                 AccountFolder(id: 90, name: "Saved folder", color: 0x334455, guildIds: [3, 1])], privateChannels: [],
       applicationIds: [], settings: noSettings(), notes: [])
    let nodes = CoreDiscordClient.guilds(snapshot)
    #expect(nodes.map(\.id) == [2, 90])
    guard case .folder(let folder) = nodes[1] else { Issue.record("Missing saved folder"); return }
    #expect(folder.guilds.map(\.id) == [3, 1])
    #expect(folder.color == 0x334455)
    #expect(folder.guilds[1].iconURL?.host == "cdn.discordapp.com")
}
@Test func projectedPresenceAndAvatarAreNotInvented() {
    let unknown = AccountUser(id: 1, username: "friend", displayName: "Friend", bot: false, avatarUrl: "https://cdn.discordapp.com/avatars/1/hash.webp", status: nil, activities: [], activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil)
    #expect(CoreDiscordClient.user(unknown).status == .unknown)
    #expect(CoreDiscordClient.user(unknown).avatarURL?.host == "cdn.discordapp.com")
    let active = AccountUser(id: 1, username: "friend", displayName: "Friend", bot: false, avatarUrl: nil, status: "dnd", activities: ["Playing a game"], activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil)
    #expect(CoreDiscordClient.user(active).status == .dnd)
    #expect(CoreDiscordClient.user(active).activities == ["Playing a game"])
}
@Test func applicationIDsComeFromTheProjectionAndDropZero() {
    let snapshot = AccountProjection(user: nil, guilds: [], folders: [], privateChannels: [],
                                     applicationIds: [7, 0, 3], settings: noSettings(), notes: [])
    #expect(CoreDiscordClient.applicationIDs(snapshot) == [7, 0, 3].filter { $0 != 0 })
    #expect(CoreDiscordClient.applicationIDs(AccountProjection(user: nil, guilds: [], folders: [],
                                                               privateChannels: [], applicationIds: [], settings: noSettings(), notes: [])).isEmpty)
}
@Test func mediaRejectsUnexpectedHostsAndCredentials() {
    for value in ["http://cdn.discordapp.com/a.png", "https://cdn.discordapp.com.evil.test/a.png", "https://user@cdn.discordapp.com/a.png", "https://cdn.discordapp.com:8443/a.png", "file:///tmp/image.png"] {
        #expect(!MediaPipeline.allowed(URL(string: value)!))
    }
    #expect(MediaPipeline.allowed(URL(string: "https://cdn.discordapp.com/avatars/1/hash.webp?size=128")!))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PANECORD_NETWORK_TESTS"] == "1"))
func publicDiscordAvatarDecodesAndUsesMemoryCache() async throws {
    let pipeline = MediaPipeline()
    let url = URL(string: "https://cdn.discordapp.com/embed/avatars/0.png")!
    let first = try #require(await pipeline.image(for: url, pixels: 64))
    let second = try #require(await pipeline.image(for: url, pixels: 64))
    #expect(first === second)
    #expect(first.size.width > 0 && first.size.width <= 64)
}
