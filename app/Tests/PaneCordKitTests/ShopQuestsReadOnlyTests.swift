import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct ShopQuestsReadOnlyTests {
    @MainActor private final class Recorder {
        var launched: [URL] = []
        var confirmed: [String] = []
    }

    private struct Outage: Error {}

    @Test func aMissingPageIsUnavailableAndAnOutageIsRetryable() async {
        #expect(await ShopSection<UInt64>.load { nil } == .unavailable)
        #expect(await ShopSection<UInt64>.load { throw Outage() } == .failed)
        #expect(await ShopSection<UInt64>.load { 5 } == .loaded(5))
        // A tab switch asks again only for what never got an answer.
        #expect(ShopSection<UInt64>.unavailable.answered && ShopSection<UInt64>.loaded(5).answered)
        #expect(!ShopSection<UInt64>.failed.answered && !ShopSection<UInt64>.loading.answered)
    }

    @Test func anotherAccountAndARetryReadAgain() {
        var state = ShopQuestsState(shop: .loaded([]), quests: .loaded([]), orbs: .loaded(1), account: 1)
        state.belong(to: 1)
        #expect(state.orbs == .loaded(1))
        state.forget(.shop)
        #expect(state.shop == .loading && state.quests == .loaded([]))
        state.forget(.quests)
        #expect(state.quests == .loading && state.orbs == .loading)
        state.orbs = .loaded(1)
        state.belong(to: 2)
        #expect(state == ShopQuestsState(account: 2))
    }

    @Test func questDatesParseWithAndWithoutFractions() {
        #expect(ShopQuest.date("2027-01-01T00:00:00+00:00") != nil)
        #expect(ShopQuest.date("2027-01-01T00:00:00.123000+00:00") != nil)
        #expect(ShopQuest.date("soon") == nil)
    }

    @Test func questStatusSaysHowFarTheAccountGot() {
        var quest = ShopQuest(id: 1, name: "Play", game: "Game")
        #expect(quest.status == LocalizedString.string("quests.notAccepted"))
        quest.percent = 40
        #expect(quest.status == LocalizedString.string("quests.progress", Int64(40)))
        quest.completed = true
        #expect(quest.status == LocalizedString.string("quests.completed"))
        quest.claimed = true
        #expect(quest.status == LocalizedString.string("quests.claimed"))
    }

    @Test @MainActor func leavingForTheShopAsksFirstAndGoesOnlyToDiscord() {
        let recorder = Recorder()
        let router = ExternalURLRouter(
            confirm: { recorder.confirmed.append($0); return true },
            launch: { recorder.launched.append($0) })
        let pages = [ExternalHandoff.shopURL, ExternalHandoff.questsURL, ExternalHandoff.questURL(id: 42)]
        pages.forEach(router.openShopPage)
        #expect(recorder.confirmed == ["discord.com", "discord.com", "discord.com"])
        #expect(recorder.launched == pages)
        #expect(pages.map(\.absoluteString) == [
            "https://discord.com/shop", "https://discord.com/quest-home", "https://discord.com/quests/42",
        ])
    }

    @Test @MainActor func everyStateOfBothTabsRenders() {
        let quest = ShopQuest(id: 1, name: "Play", game: "Game", reward: "Halo", orbs: 700,
                              expiresAt: Date(timeIntervalSince1970: 0), percent: 40)
        let collection = ShopCollection(id: 2, name: "Fantasy", summary: "Swords",
                                        items: [.init(id: 3, name: "Halo", summary: "Gold")])
        let states = [
            ShopQuestsState(),
            ShopQuestsState(shop: .unavailable, quests: .unavailable, orbs: .unavailable),
            ShopQuestsState(shop: .failed, quests: .failed, orbs: .failed),
            ShopQuestsState(shop: .loaded([]), quests: .loaded([]), orbs: .loaded(0)),
            ShopQuestsState(shop: .loaded([collection]), quests: .loaded([quest]), orbs: .loaded(1200)),
        ]
        for state in states {
            for tab in ShopQuestsTab.allCases {
                let host = NSHostingView(rootView: ShopQuestsContent(tab: .constant(tab), state: state,
                                                                     retry: {}, open: { _ in })
                    .frame(width: 560, height: 540))
                host.layoutSubtreeIfNeeded()
                #expect(host.fittingSize.width == 560)
            }
        }
    }

    /// A bundle shows several pictures in the room of one, and an item without any keeps that room.
    @Test @MainActor func anItemIsAsTallWhateverPicturesItHas() {
        func height(_ pictures: Int) -> CGFloat {
            let cosmetics = (0..<pictures).map { ShopCosmetic.effect(sku: Snowflake($0), preview: MockMedia.url("emoji", "\($0)", [:])) }
            let shop = [ShopCollection(id: 1, name: "Fantasy", summary: "", items: (1...9).map {
                ShopItem(id: $0, name: "Halo", summary: "", cosmetics: cosmetics)
            })]
            let host = NSHostingView(rootView: ShopQuestsContent(tab: .constant(.shop), state: ShopQuestsState(shop: .loaded(shop)), retry: {}, open: { _ in })
                .frame(width: 560).fixedSize(horizontal: false, vertical: true))
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let single = height(1)
        #expect(single > 9 * 64)
        for pictures in [0, 2, 4, 7] { #expect(height(pictures) == single, "\(pictures) pictures") }
    }

    /// Buying, claiming and enrolling have no code here: the core module only ever sends `GET`,
    /// and no source file names a purchase or billing route for these pages.
    @Test func noWriteOrPaymentRouteExists() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { root.deleteLastPathComponent() }
        let core = try String(contentsOf: root.appendingPathComponent("core/crates/pc-http/src/catalog.rs"), encoding: .utf8)
        for verb in ["\"POST\"", "\"PUT\"", "\"PATCH\"", "\"DELETE\""] { #expect(!core.contains(verb)) }
        let sources = [
            "core/crates/pc-http/src/catalog.rs", "core/crates/pc-ffi/src/catalog.rs",
            "app/Sources/PaneCordKit/Features/Settings/ShopQuestsView.swift",
        ]
        for path in sources {
            let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8).lowercased()
            for route in ["/purchase", "/redeem", "claim-reward", "/enroll", "/billing", "/payment", "/cart", "payment_source"] {
                #expect(!text.contains(route), "\(route) in \(path)")
            }
        }
    }

    @Test func shopStringsExistInAllSixteenLocalizations() throws {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let languages = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".lproj") }
        #expect(languages.count == 16)
        let keys = [
            "settings.tab.shop", "shop.tab.shop", "shop.tab.quests", "shop.readOnly", "shop.openOnDiscord",
            "shop.retry", "shop.loadFailed", "shop.unavailable", "shop.empty", "quests.empty", "orbs.balance",
            "orbs.unavailable", "quests.progress", "quests.notAccepted", "quests.completed", "quests.claimed",
            "quests.reward", "quests.orbs", "quests.ends",
        ]
        for language in languages {
            let data = try Data(contentsOf: root.appendingPathComponent("\(language)/Localizable.strings"))
            let table = try #require(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String])
            for key in keys {
                #expect(table[key]?.isEmpty == false, "missing \(key) in \(language)")
            }
        }
    }
}
