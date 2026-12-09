import Foundation
import Testing
@testable import PaneCordKit

struct LinkCleanerTests {
    @Test func stripsUniversalTrackingAndKeepsTheRest() {
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x&id=7&fbclid=abc#top") == "https://example.com/a?id=7#top")
        #expect(LinkCleaner.clean("https://example.com/a?utm_source=x&utm_medium=y") == "https://example.com/a")
        #expect(LinkCleaner.clean("https://example.com/a?q=a%20b&ref=home") == "https://example.com/a?q=a%20b&ref=home")
    }

    @Test func hostSpecificShareIDsOnlyGoOnTheirHosts() {
        #expect(LinkCleaner.clean("https://youtu.be/abc?si=XYZ&t=30") == "https://youtu.be/abc?t=30")
        #expect(LinkCleaner.clean("https://open.spotify.com/track/1?si=q") == "https://open.spotify.com/track/1")
        #expect(LinkCleaner.clean("https://x.com/u/status/1?s=20&t=zz") == "https://x.com/u/status/1")
        #expect(LinkCleaner.clean("https://example.com/p?si=keep&s=keep&t=keep") == "https://example.com/p?si=keep&s=keep&t=keep")
    }

    @Test func surroundingTextAndPunctuationAreUntouched() {
        #expect(LinkCleaner.clean("see https://example.com/a?utm_source=x. Nice!") == "see https://example.com/a. Nice!")
        #expect(LinkCleaner.clean("[doc](https://example.com/a?gclid=1&b=2) and <https://example.com/?utm_id=3>")
                == "[doc](https://example.com/a?b=2) and <https://example.com/>")
        #expect(LinkCleaner.clean("two https://a.com/?fbclid=1 https://b.com/?x=1") == "two https://a.com/ https://b.com/?x=1")
    }

    @Test func codeIsNeverRewritten() {
        let inline = "run `curl https://example.com/?utm_source=x` now"
        #expect(LinkCleaner.clean(inline) == inline)
        let block = "```\nhttps://example.com/?utm_source=x\n```\nhttps://example.com/?utm_source=x"
        #expect(LinkCleaner.clean(block) == "```\nhttps://example.com/?utm_source=x\n```\nhttps://example.com/")
    }

    @Test func untouchedWhenThereIsNothingToStrip() {
        for text in ["no links here", "http://x.y", "https://example.com/?a=1&b=2", "mailto:a@b.c?utm_source=1", "https://example.com/#a?utm_source=1"] {
            #expect(LinkCleaner.clean(text) == text)
        }
    }

    @Test @MainActor func editsAreLinkCleanedThroughTheEditPipeline() async throws {
        // The composer edit path goes through applyPluginEditHooks; it must clean exactly
        // like a send (before any plugin hook), and honour the preference.
        let suiteName = "link-cleaner-edit-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false, persistsDrafts: false)
        let dirty = "see https://example.com/a?utm_source=x&id=7"
        #expect(await model.applyPluginEditHooks(dirty, channel: 1, defaults: defaults) == "see https://example.com/a?id=7")
        defaults.set(false, forKey: LinkCleaner.defaultsKey)
        #expect(await model.applyPluginEditHooks(dirty, channel: 1, defaults: defaults) == dirty)
    }

    @Test func preferenceDefaultsOnAndCanBeSwitchedOff() throws {
        let suite = "link-cleaner-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(LinkCleaner.isEnabled(defaults))
        #expect(LinkCleaner.cleanIfEnabled("https://a.com/?fbclid=1", defaults: defaults) == "https://a.com/")
        defaults.set(false, forKey: LinkCleaner.defaultsKey)
        #expect(!LinkCleaner.isEnabled(defaults))
        #expect(LinkCleaner.cleanIfEnabled("https://a.com/?fbclid=1", defaults: defaults) == "https://a.com/?fbclid=1")
    }
}
