import Foundation
import PaneCordCore
import Testing
@testable import PaneCordKit

/// Discord's six activity types, the verb each puts in the summary line and the symbol the
/// profile card draws beside the name.
@Suite struct ActivityTypeTests {
    @Test func everyKindMapsToItsType() {
        #expect(RichActivityType(kind: 0) == .playing)
        #expect(RichActivityType(kind: 1) == .streaming)
        #expect(RichActivityType(kind: 2) == .listening)
        #expect(RichActivityType(kind: 3) == .watching)
        #expect(RichActivityType(kind: 4) == .custom)
        #expect(RichActivityType(kind: 5) == .competing)
        #expect(RichActivityType(kind: 9) == .unknown)
        #expect(RichActivityType(kind: nil) == .unknown)
    }

    @Test func theVerbMatchesTheCoreSummary() {
        #expect(RichActivityType.playing.verb == "Playing")
        #expect(RichActivityType.streaming.verb == "Streaming")
        #expect(RichActivityType.listening.verb == "Listening to")
        #expect(RichActivityType.watching.verb == "Watching")
        #expect(RichActivityType.competing.verb == "Competing in")
        // A custom status is its own line and an unknown type keeps the bare name.
        #expect(RichActivityType.custom.verb == nil)
        #expect(RichActivityType.unknown.verb == nil)
    }

    @Test func onlyThePresenceTypesCarryASymbol() {
        for type in [RichActivityType.playing, .streaming, .listening, .watching, .competing] {
            #expect(type.symbolName != nil)
        }
        #expect(RichActivityType.custom.symbolName == nil)
        #expect(RichActivityType.unknown.symbolName == nil)
        // Streaming is the one type Discord tints.
        #expect(RichActivityType.streaming.isLive)
        #expect(!RichActivityType.playing.isLive)
    }

    @Test func theSummaryNamesEveryKind() {
        func summary(_ kind: UInt64?, _ name: String?) -> String? {
            RichActivity(kind: kind, name: name).summary
        }
        #expect(summary(0, "Game") == "Playing Game")
        #expect(summary(1, "Ranked") == "Streaming Ranked")
        #expect(summary(2, "Spotify") == "Listening to Spotify")
        #expect(summary(3, "Video") == "Watching Video")
        #expect(summary(5, "Cup") == "Competing in Cup")
        #expect(summary(9, "Odd") == "Odd")
        #expect(summary(nil, "Bare") == "Bare")
        #expect(summary(0, nil) == nil)
        #expect(summary(0, "") == nil)
    }

    @Test func aCustomStatusSummarisesItsStateNotItsName() {
        let custom = RichActivity(kind: RichActivity.customStatusKind, name: "Custom Status", state: "brb")
        #expect(custom.summary == "brb")
        #expect(custom.type == .custom)
        #expect(RichActivity(kind: RichActivity.customStatusKind, name: "Custom Status").summary == nil)
    }

    @Test func theProjectionKeepsTheSmallImageAndItsText() throws {
        let view = ActivityView(
            text: "Streaming Ranked", kind: 1, name: "Ranked", state: nil, details: nil,
            url: "https://twitch.tv/example", emoji: nil,
            assets: ActivityAssetsView(largeImage: "https://cdn.example/big.png", largeText: "Big",
                                       smallImage: "https://cdn.example/small.png", smallText: "Small"),
            timestamps: nil, party: nil, buttons: [])
        let activity = try #require(CoreDiscordClient.richActivities([view]).first)
        #expect(activity.smallImage?.absoluteString == "https://cdn.example/small.png")
        #expect(activity.smallText == "Small")
        #expect(activity.type == .streaming)
        #expect(activity.summary == "Streaming Ranked")
    }

    @Test func anUnresolvableSmallImageIsDroppedRatherThanDrawn() throws {
        let view = ActivityView(
            text: "Playing Game", kind: 0, name: "Game", state: nil, details: nil,
            url: nil, emoji: nil,
            assets: ActivityAssetsView(largeImage: "big", largeText: nil, smallImage: "small", smallText: "Small"),
            timestamps: nil, party: nil, buttons: [])
        let activity = try #require(CoreDiscordClient.richActivities([view]).first)
        #expect(activity.largeImage == nil)
        #expect(activity.smallImage == nil)
        #expect(activity.smallText == "Small")
    }

    @Test func aCustomStatusNeverReachesTheRichList() {
        let view = ActivityView(
            text: "brb", kind: RichActivity.customStatusKind, name: "Custom Status", state: "brb",
            details: nil, url: nil, emoji: nil, assets: nil, timestamps: nil, party: nil, buttons: [])
        #expect(CoreDiscordClient.richActivities([view]).isEmpty)
    }
}
