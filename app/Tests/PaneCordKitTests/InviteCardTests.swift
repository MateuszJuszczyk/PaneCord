import Foundation
import Testing
@testable import PaneCordKit

@Test func inviteLinksAreFoundInMessageText() {
    #expect(InviteLinks.codes(in: "join https://discord.gg/abc123 now") == ["abc123"])
    #expect(InviteLinks.codes(in: "https://discord.com/invite/Zz_9-x and https://discordapp.com/invite/other") == ["Zz_9-x", "other"])
    // A repeated link is one card, and a message is capped.
    #expect(InviteLinks.codes(in: "https://discord.gg/a https://discord.gg/a") == ["a"])
    #expect(InviteLinks.codes(in: "https://discord.gg/a https://discord.gg/b https://discord.gg/c https://discord.gg/d").count == 3)
    // Lookalike hosts, channel links and plain text get no card.
    #expect(InviteLinks.codes(in: "https://evil.example/discord.gg/abc").isEmpty)
    #expect(InviteLinks.codes(in: "https://discord.com/channels/1/2/3").isEmpty)
    #expect(InviteLinks.codes(in: "discord.gg/abc").isEmpty)
    #expect(InviteLinks.codes(in: "no links here").isEmpty)
}

@MainActor private final class ResolveCounter {
    var calls: [String] = []
    var fail = false
}

@Suite @MainActor struct InvitePreviewCacheTests {
    @Test func oneRequestServesRepeatedAndConcurrentCards() async {
        let cache = InvitePreviewCache()
        let counter = ResolveCounter()
        let resolve: @Sendable (String) async throws -> InvitePreview = { code in
            await MainActor.run { counter.calls.append(code) }
            try await Task.sleep(for: .milliseconds(20))
            return InvitePreview(code: code, guildID: 5, guildName: "Server")
        }
        async let first = cache.preview(code: "abc", resolve: resolve)
        async let second = cache.preview(code: "abc", resolve: resolve)
        let (a, b) = await (first, second)
        #expect(a?.guildName == "Server" && b?.guildName == "Server")
        #expect(await cache.preview(code: "abc", resolve: resolve)?.guildID == 5)
        #expect(counter.calls == ["abc"])
    }

    @Test func failedLookupsAreRememberedBrieflyThenRetried() async {
        let cache = InvitePreviewCache(failureTTL: 60)
        let counter = ResolveCounter()
        let resolve: @Sendable (String) async throws -> InvitePreview = { code in
            await MainActor.run { counter.calls.append(code) }
            throw DiscordServiceError.unknownChannel
        }
        let now = Date()
        #expect(await cache.preview(code: "dead", now: now, resolve: resolve) == nil)
        #expect(await cache.preview(code: "dead", now: now.addingTimeInterval(30), resolve: resolve) == nil)
        #expect(counter.calls == ["dead"])
        #expect(await cache.preview(code: "dead", now: now.addingTimeInterval(61), resolve: resolve) == nil)
        #expect(counter.calls == ["dead", "dead"])
    }

    @Test func theCacheIsBounded() async {
        let cache = InvitePreviewCache(capacity: 2)
        let counter = ResolveCounter()
        let resolve: @Sendable (String) async throws -> InvitePreview = { code in
            await MainActor.run { counter.calls.append(code) }
            return InvitePreview(code: code)
        }
        for code in ["a", "b", "c"] { _ = await cache.preview(code: code, resolve: resolve) }
        _ = await cache.preview(code: "a", resolve: resolve)   // evicted, so it is asked again
        #expect(counter.calls == ["a", "b", "c", "a"])
    }
}
