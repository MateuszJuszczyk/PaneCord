import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

private func activityView(kind: UInt64? = 0, name: String? = "PaneCord", state: String? = nil,
                          details: String? = nil, url: String? = nil, emoji: ActivityEmojiView? = nil,
                          assets: ActivityAssetsView? = nil, timestamps: ActivityTimestampsView? = nil,
                          party: ActivityPartyView? = nil, buttons: [ActivityButtonView] = []) -> ActivityView {
    ActivityView(text: name ?? "", kind: kind, name: name, state: state, details: details, url: url,
                 emoji: emoji, assets: assets, timestamps: timestamps, party: party, buttons: buttons)
}

private func accountUser(_ views: [ActivityView], activities: [String] = []) -> AccountUser {
    AccountUser(id: 7, username: "maya", displayName: "Maya Chen", bot: false, avatarUrl: nil,
                status: "online", activities: activities, activityViews: views, avatarDecoration: nil, nameplate: nil, nameStyle: nil)
}

@Test func coreProjectionMapsEveryActivityField() throws {
    let view = activityView(
        kind: 0, name: "PaneCord", state: "In the Lounge", details: "Rendering the timeline",
        url: "https://twitch.tv/panecord",
        emoji: ActivityEmojiView(name: "sparkles", id: "42", animated: true),
        assets: ActivityAssetsView(largeImage: "https://cdn.discordapp.com/app-assets/1/large.png",
                                   largeText: "PaneCord", smallImage: "https://cdn.discordapp.com/app-assets/1/small.png",
                                   smallText: "Live"),
        timestamps: ActivityTimestampsView(start: 1_700_000_000_000, end: 1_700_003_600_000),
        party: ActivityPartyView(id: "party-1", current: 2, max: 5),
        buttons: [ActivityButtonView(label: "Join server", url: "https://discord.gg/panecord")])
    let user = CoreDiscordClient.user(accountUser([view], activities: ["Playing PaneCord"]))
    let activity = try #require(user.richActivities.first)
    #expect(user.richActivities.count == 1)
    #expect(user.activities == ["Playing PaneCord"])
    #expect(activity.kind == 0)
    #expect(activity.name == "PaneCord")
    #expect(activity.state == "In the Lounge")
    #expect(activity.details == "Rendering the timeline")
    #expect(activity.url?.absoluteString == "https://twitch.tv/panecord")
    #expect(activity.emojiName == "sparkles")
    #expect(activity.largeImage?.path == "/app-assets/1/large.png")
    #expect(activity.largeText == "PaneCord")
    #expect(activity.smallImage?.path == "/app-assets/1/small.png")
    #expect(activity.smallText == "Live")
    #expect(activity.start == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(activity.end == Date(timeIntervalSince1970: 1_700_003_600))
    #expect(activity.partyCurrent == 2)
    #expect(activity.partyMax == 5)
    #expect(activity.buttons.map(\.label) == ["Join server"])
    #expect(activity.buttons.first?.url.absoluteString == "https://discord.gg/panecord")
}

@Test func customStatusIsNotAPresence() {
    let status = activityView(kind: 4, name: nil, state: "heads down")
    let playing = activityView(kind: 0, name: "PaneCord")
    let user = CoreDiscordClient.user(accountUser([playing, status], activities: ["Playing PaneCord", "heads down"]))
    #expect(user.richActivities.map(\.name) == ["PaneCord"])
    #expect(user.activities == ["Playing PaneCord", "heads down"])
    #expect(user.customStatusText == "heads down")
    #expect(CoreDiscordClient.user(accountUser([playing], activities: ["Playing PaneCord"])).customStatusText == nil)
}

@Test func activityWithoutExtrasProjectsEmptyOptionals() throws {
    let user = CoreDiscordClient.user(accountUser([activityView(kind: 0, name: "Rust")]))
    let activity = try #require(user.richActivities.first)
    #expect(activity.name == "Rust")
    #expect(activity.state == nil)
    #expect(activity.details == nil)
    #expect(activity.url == nil)
    #expect(activity.emojiName == nil)
    #expect(activity.largeImage == nil)
    #expect(activity.largeText == nil)
    #expect(activity.smallImage == nil)
    #expect(activity.smallText == nil)
    #expect(activity.start == nil)
    #expect(activity.end == nil)
    #expect(activity.partyCurrent == nil)
    #expect(activity.partyMax == nil)
    #expect(activity.buttons.isEmpty)
    #expect(activity.partyText == nil)
    #expect(RichActivity.timerText(start: activity.start, end: activity.end, now: Date()) == nil)
}

@Test func assetHashWithoutHostFallsBackToThePlaceholder() {
    let view = activityView(assets: ActivityAssetsView(largeImage: "mp:external/abc123", largeText: nil,
                                                       smallImage: nil, smallText: nil))
    let user = CoreDiscordClient.user(accountUser([view]))
    #expect(user.richActivities.first?.largeImage == nil)
}

@Test func timerTextTicksForARunningActivityAndStopsWhenFinished() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let now = start.addingTimeInterval(5_025)
    #expect(RichActivity.timerText(start: start, end: nil, now: now) == "01:23:45 elapsed")
    #expect(RichActivity.timerText(start: start, end: nil, now: start.addingTimeInterval(252)) == "04:12 elapsed")
    #expect(RichActivity.timerText(start: start, end: start.addingTimeInterval(600), now: now) == "Ended")
    #expect(RichActivity.timerText(start: start, end: start.addingTimeInterval(7_200), now: now) == "36:15 left")
    #expect(RichActivity.timerText(start: nil, end: nil, now: now) == nil)
}

@Test func partyLineReadsAsASizeOfACap() {
    #expect(RichActivity(partyCurrent: 2, partyMax: 5).partyText == "2 of 5")
    #expect(RichActivity(partyCurrent: 2).partyText == nil)
    #expect(RichActivity(partyMax: 5).partyText == nil)
    #expect(RichActivity().partyText == nil)
}

@Test func summaryMirrorsTheCoreActivityText() {
    #expect(RichActivity(kind: 0, name: "PaneCord").summary == "Playing PaneCord")
    #expect(RichActivity(kind: 2, name: "Lo-fi").summary == "Listening to Lo-fi")
    #expect(RichActivity(kind: 3, name: "A stream").summary == "Watching A stream")
    #expect(RichActivity(kind: 4, state: "heads down").summary == "heads down")
    #expect(RichActivity(kind: 0).summary == nil)
}

@Test func seededMockUsersCarryRichAndPlainActivities() async throws {
    let mock = MockDiscordClient()
    let guild = try #require(try await mock.guilds().first)
    let members = try await mock.members(guild: guild.id)
    let rich = try #require(members.first { $0.user.username == "maya" })
    let activity = try #require(rich.user.richActivities.first)
    #expect(activity.name == "PaneCord")
    #expect(activity.largeImage?.scheme == MediaPipeline.mockScheme)
    #expect(activity.start != nil)
    #expect(activity.end == nil)
    #expect(activity.partyText == "2 of 5")
    #expect(activity.buttons.map(\.label) == ["Join server"])
    #expect(rich.user.activities == ["Playing PaneCord"])

    let plain = try #require(members.first { $0.user.username == "oliver" })
    let bare = try #require(plain.user.richActivities.first)
    #expect(bare.name == "Rust")
    #expect(bare.largeImage == nil)
    #expect(bare.start == nil)
    #expect(bare.partyText == nil)
    #expect(bare.buttons.isEmpty)
}
