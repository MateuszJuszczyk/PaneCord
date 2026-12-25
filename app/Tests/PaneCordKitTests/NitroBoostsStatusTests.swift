import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

@Suite struct NitroBoostsStatusTests {
    @MainActor private final class Recorder {
        var launched: [URL] = []
        var confirmed: [String] = []
        var answer = false
    }

    @Test func everySubscriptionTierHasItsOwnTitle() {
        let titles = [nil, 0, 1, 2, 3].map { NitroBoostsStatus(premiumType: $0, servers: []).subscriptionTitle }
        #expect(Set(titles).count == 5)
        #expect(NitroBoostsStatus(premiumType: 9, servers: []).subscriptionTitle == titles[0])
    }

    @Test func serversListTheMostBoostedFirstAndSayWhatIsMissing() {
        let status = NitroBoostsStatus(premiumType: 0, servers: [
            .init(id: 1, name: "Quiet", tier: 0, boosts: 0),
            .init(id: 2, name: "Unreported", tier: nil, boosts: nil),
            .init(id: 3, name: "Boosted", tier: 3, boosts: 14),
        ])
        #expect(status.servers.map(\.name) == ["Boosted", "Quiet", "Unreported"])
        #expect(status.servers[0].detail.contains("3"))
        #expect(status.servers[0].detail.contains("14"))
        #expect(status.servers[1].detail == [LocalizedString.string("nitro.server.noLevel"),
                                             LocalizedString.string("nitro.server.boosts", Int64(0))].joined(separator: " · "))
        #expect(status.servers[2].detail == LocalizedString.string("nitro.server.unknown"))
    }

    @Test @MainActor func leavingForNitroAsksFirstAndGoesOnlyToDiscord() {
        let recorder = Recorder()
        let router = ExternalURLRouter(
            confirm: { recorder.confirmed.append($0); return recorder.answer },
            launch: { recorder.launched.append($0) })

        router.openNitro(label: LocalizedString.string("chat.composer.gift"))
        #expect(recorder.confirmed == ["discord.com"])
        #expect(recorder.launched.isEmpty)

        recorder.answer = true
        router.openNitro(label: LocalizedString.string("nitro.openOnDiscord"))
        #expect(recorder.confirmed == ["discord.com", "discord.com"])
        #expect(recorder.launched == [ExternalHandoff.nitroURL])
        #expect(ExternalHandoff.nitroURL.absoluteString == "https://discord.com/nitro")
    }

    @Test @MainActor func everyStateOfThePaneRenders() {
        let states: [(NitroBoostsStatus?, Bool)] = [
            (nil, true),
            (nil, false),
            (NitroBoostsStatus(premiumType: nil, servers: []), false),
            (NitroBoostsStatus(premiumType: 2, servers: [.init(id: 1, name: "Home", tier: 1, boosts: 3)]), false),
        ]
        for (status, loading) in states {
            let host = NSHostingView(rootView: NitroBoostsContent(status: status, loading: loading, refresh: {}, open: { _ in })
                .frame(width: 560, height: 540))
            host.layoutSubtreeIfNeeded()
            #expect(host.fittingSize.width == 560)
        }
    }

    @Test func nitroStringsExistInAllFifteenLocalizations() throws {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let languages = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".lproj") }
        #expect(languages.count == 15)
        let keys = [
            "settings.tab.nitro", "chat.composer.gift", "nitro.subscription.section", "nitro.status.none",
            "nitro.status.classic", "nitro.status.nitro", "nitro.status.basic", "nitro.status.unknown",
            "nitro.servers.section", "nitro.servers.empty", "nitro.server.level", "nitro.server.noLevel",
            "nitro.server.boosts", "nitro.server.unknown", "nitro.openOnDiscord", "nitro.retry",
            "nitro.unavailable", "nitro.readOnly",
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
