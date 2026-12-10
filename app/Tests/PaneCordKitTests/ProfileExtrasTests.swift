import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor
@Suite struct ProfileExtrasTests {
    private func accountUser(tag: GuildTagView?) -> AccountUser {
        AccountUser(id: 7, username: "u", displayName: "U", bot: false, avatarUrl: nil, status: nil,
                    activities: [], activityViews: [], avatarDecoration: nil, nameplate: nil, nameStyle: nil,
                    guildTag: tag)
    }

    @Test func aServerTagReachesTheUserModel() {
        let view = GuildTagView(guildId: 42, tag: "SRN", badgeUrl: "https://cdn.discordapp.com/clan-badges/42/a.png")
        let user = CoreDiscordClient.user(accountUser(tag: view))
        #expect(user.guildTag == GuildTag(guildID: 42, tag: "SRN",
                                          badgeURL: URL(string: "https://cdn.discordapp.com/clan-badges/42/a.png")))
        #expect(CoreDiscordClient.user(accountUser(tag: nil)).guildTag == nil)
    }

    @Test func spotifyArtIsOnlyAllowedBelowItsImagePath() {
        #expect(MediaPipeline.allowed(URL(string: "https://i.scdn.co/image/ab67616d")!))
        #expect(!MediaPipeline.allowed(URL(string: "https://i.scdn.co/other")!))
        #expect(!MediaPipeline.allowed(URL(string: "http://i.scdn.co/image/ab")!))
        #expect(!MediaPipeline.allowed(URL(string: "https://evil.i.scdn.co.example/image/a")!))
    }

    @Test func aPartialProfileIsReportedPerSection() {
        let user = User(id: 1, username: "a", displayName: "A", avatarHue: 0)
        #expect(!UserProfile(user: user).isPartial)
        #expect(UserProfile(user: user, mutualsAvailable: false).isPartial)
        #expect(UserProfile(user: user, profileDetailsAvailable: false).isPartial)
        #expect(!UserProfile(user: user, isPrivate: true).isPartial)
    }

    @Test func frameStaplesOverflowAndRailsHideOnWideCards() {
        let frame = ProfileFrame(sku: 3, innerWidth: 1200, overflowTop: 40, overflowBottom: 20, overflowHorizontal: 60)
        let image = CGSize(width: 440, height: 110)
        let card = CGSize(width: 300, height: 600)
        // Scale 0.25: 10 points of top overflow, 5 of bottom and 15 on each side.
        let top = frame.placements(ProfileFrameLayer(id: 1, kind: .staple, isFront: true, anchor: .top),
                                   card: card, image: image)
        #expect(top == [CGRect(x: -15, y: -10, width: 330, height: 82.5)])
        let bottom = frame.placements(ProfileFrameLayer(id: 2, kind: .staple, isFront: true, anchor: .bottom),
                                      card: card, image: image)
        #expect(bottom == [CGRect(x: -15, y: 600 + 5 - 82.5, width: 330, height: 82.5)])
        let rail = ProfileFrameLayer(id: 3, kind: .rail, isFront: false, anchor: .center, isResponsive: true)
        #expect(frame.placements(rail, card: card, image: image) == [CGRect(x: -15, y: 258.75, width: 330, height: 82.5)])
        #expect(frame.placements(rail, card: CGSize(width: 400, height: 500), image: image).isEmpty)
        let border = frame.placements(ProfileFrameLayer(id: 4, kind: .border, isFront: false),
                                      card: card, image: image)
        #expect(border.count == 8 && border.last?.minY == 7 * 82.5)
        #expect(frame.artworkURL(rail)?.absoluteString
                == "https://cdn.discordapp.com/media/v1/collectibles-shop/3/3/static")
        #expect(frame.placements(rail, card: .zero, image: image).isEmpty)
    }

    @Test func boardGamesAreLookedUpOnceInChunksAndUnknownIDsStayAbsent() async {
        let service = MockDiscordClient()
        for id in UInt64(1)...30 { await service.setGame(GameInfo(id: id, name: "G\(id)")) }
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        let found = await model.loadGames(Array(1...30) + [99, 1])
        #expect(found.count == 30)
        #expect(found[99] == nil)
        #expect(await service.gameRequests.allSatisfy { $0.count <= 24 })
        let requests = await service.gameRequests.count
        _ = await model.loadGames([1, 2])
        #expect(await service.gameRequests.count == requests, "known games are not asked for again")
    }

    @Test func aServerProfileDraftPatchesOnlyChangedFields() {
        let saved = ServerProfile(nick: "Old", bio: "bio", pronouns: "they/them")
        var draft = ServerProfileDraft(saved)
        #expect(draft.patch(from: saved, canChangeNickname: true).isEmpty)
        draft.nick = "  New  "
        draft.pronouns = ""
        draft.avatar = .set("data:image/png;base64,AA==")
        let patch = draft.patch(from: saved, canChangeNickname: true)
        #expect(patch.nick == .set("New"))
        #expect(patch.bio == nil)
        #expect(patch.pronouns == "")
        #expect(patch.avatar == .set("data:image/png;base64,AA=="))
        #expect(draft.patch(from: saved, canChangeNickname: false).nick == nil)
        draft.nick = ""
        #expect(draft.patch(from: saved, canChangeNickname: true).nick == .clear)
        draft.bio = String(repeating: "a", count: ServerProfileDraft.bioLimit + 1)
        #expect(!draft.isValid)
    }

    @Test func aFriendNicknameIsSavedTrimmedAndClearedByAnEmptyValue() async {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.refreshFriends()
        guard let friend = model.friends.first else { Issue.record("the mock seeds no friends"); return }
        #expect(await model.setFriendNickname(friend.id, nickname: "  Buddy "))
        #expect(model.friendNickname(for: friend.id) == "Buddy")
        #expect(await service.friendNicknames[friend.id] == "Buddy")
        #expect(await model.setFriendNickname(friend.id, nickname: " "))
        #expect(model.friendNickname(for: friend.id) == nil)
    }

    @Test func hiddenCosmeticsNeverApplyToTheOwnAccount() {
        let defaults = UserDefaults(suiteName: "ProfileExtrasTests.cosmetics")!
        defaults.removePersistentDomain(forName: "ProfileExtrasTests.cosmetics")
        let preferences = CosmeticPreferences(defaults: defaults)
        preferences.ownID = 1
        #expect(preferences.isShown(.nameplates), "cosmetics show by default")
        preferences.setShown(.nameplates, false)
        #expect(!preferences.allows(.nameplates, for: 2))
        #expect(preferences.allows(.nameplates, for: 1))
        #expect(preferences.allows(.effects, for: 2))
        #expect(!CosmeticPreferences(defaults: defaults).isShown(.nameplates), "the choice persists")
        preferences.setShown(.nameplates, true)
        #expect(preferences.allows(.nameplates, for: 2))
        defaults.removePersistentDomain(forName: "ProfileExtrasTests.cosmetics")
    }

    @Test func badgeDirectoryListsEarnedThenEarnableAndHidesOthersLockedBadges() {
        let catalog = [
            UserBadge(badgeID: 19, isEarnable: true),
            UserBadge(badgeID: 1, owned: true),
            UserBadge(badgeID: 3, owned: true, hidden: true),
            UserBadge(badgeID: 4),
        ]
        #expect(BadgeDirectoryView.directory(catalog, isOwn: true).map(\.badgeID) == [1, 3, 19])
        #expect(BadgeDirectoryView.directory(catalog, isOwn: false).map(\.badgeID) == [1])
        #expect(BadgeProgress(current: 12, threshold: 4).fraction == 1)
        #expect(BadgeProgress(current: 1, threshold: 4).fraction == 0.25)
    }
}
