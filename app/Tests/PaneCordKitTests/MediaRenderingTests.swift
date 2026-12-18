import Foundation
import Testing
@testable import PaneCordKit

@Suite struct MediaPipelineURLTests {
    @Test func allowlistCoversDiscordHostsOnly() {
        for ok in ["https://cdn.discordapp.com/attachments/1/2/a.png", "https://media.discordapp.net/attachments/1/2/a.png",
                   "https://images-ext-1.discordapp.net/external/x/https/example.com/a.png", "https://images-ext-12.discordapp.net/x"] {
            #expect(MediaPipeline.allowed(URL(string: ok)!), "\(ok)")
        }
        for bad in ["http://cdn.discordapp.com/a.png", "https://example.com/a.png", "https://images-ext-x.discordapp.net/a",
                    "https://evil.discordapp.net/a", "https://user:pw@cdn.discordapp.com/a", "https://cdn.discordapp.com:8443/a"] {
            #expect(!MediaPipeline.allowed(URL(string: bad)!), "\(bad)")
        }
    }

    @Test func resizedUsesMediaProxyAndKeepsSignature() {
        let url = URL(string: "https://cdn.discordapp.com/attachments/1/2/a.png?ex=6930a1b2&is=692f5032&hm=abc")!
        let resized = MediaPipeline.resized(url, width: 800, height: 450)
        let items = URLComponents(url: resized, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(resized.host == "media.discordapp.net")
        #expect(items.contains(URLQueryItem(name: "hm", value: "abc")))
        #expect(items.contains(URLQueryItem(name: "width", value: "800")))
        #expect(items.contains(URLQueryItem(name: "format", value: "webp")))
        // Non-proxy hosts are left alone.
        let external = URL(string: "https://example.com/a.png")!
        #expect(MediaPipeline.resized(external, width: 10, height: 10) == external)
    }

    @Test func cacheIdentityIgnoresSignatureAndExpiryParses() {
        let a = URL(string: "https://media.discordapp.net/attachments/1/2/a.png?ex=1&is=2&hm=3&width=10")!
        let b = URL(string: "https://media.discordapp.net/attachments/1/2/a.png?width=10&ex=9&is=8&hm=7")!
        #expect(MediaPipeline.cacheIdentity(a) == MediaPipeline.cacheIdentity(b))
        #expect(MediaPipeline.isAttachment(a))
        let upper = URL(string: "HTTPS://cdn.discordapp.com/attachments/1/2/a.png")!
        #expect(MediaPipeline.isAttachment(upper))
        let expiring = URL(string: "https://cdn.discordapp.com/attachments/1/2/a.png?ex=6930a1b2")!
        #expect(MediaPipeline.expiry(expiring) == Date(timeIntervalSince1970: TimeInterval(0x6930a1b2)))
    }

    @Test func decodesAnimatedGIFFramesWithDelays() throws {
        MediaPipeline.mockSchemeEnabled = true
        let data = try #require(MockMedia.data(for: MockMedia.url("gif", "t", ["w": "64", "h": "48"])))
        let animated = try #require(MediaPipeline.decode(data, maxPixel: 64, animated: true))
        #expect(animated.isAnimated)
        #expect(animated.frames.count == 24)
        #expect(abs(animated.duration - 24 * 0.06) < 0.01)
        let still = try #require(MediaPipeline.decode(data, maxPixel: 32, animated: false))
        #expect(still.frames.count == 1)
        #expect(max(still.first.width, still.first.height) <= 32)
    }

    @Test func aspectFitNeverUpscalesAndKeepsRatio() {
        let fitted = AspectFitLayout.fit(CGSize(width: 1600, height: 900), in: CGSize(width: 550, height: 350))
        #expect(fitted == CGSize(width: 550, height: 309))
        #expect(AspectFitLayout.fit(CGSize(width: 200, height: 100), in: CGSize(width: 550, height: 350)) == CGSize(width: 200, height: 100))
        #expect(AspectFitLayout.fit(CGSize(width: 900, height: 1200), in: CGSize(width: 550, height: 350)) == CGSize(width: 263, height: 350))
    }
}

@MainActor @Suite struct MessageRendererTests {
    @Test func customEmojiSplitAndMentionPills() {
        let wave = CustomEmoji(id: 9, name: "wave", animated: false, url: nil)
        let refs = [MentionRef(kind: .user, id: 1, name: "Ali_ce"), MentionRef(kind: .role, id: 2, name: "Mods", color: 0x23A55A),
                    MentionRef(kind: .channel, id: 3, name: "general")]
        let text = MessageContentRenderer.rich("hi <@1> <@&2> in <#3> <:wave:9> **bold**", refs, [wave], .monochrome)
        #expect(text.emoji == [wave])
        #expect(text.parts.count == 2)
        let plain = String(text.parts[0].characters)
        #expect(plain.contains("@Ali_ce"))
        #expect(plain.contains("@Mods"))
        #expect(plain.contains("#general"))
        #expect(String(text.parts[1].characters).contains("bold"))
        #expect(!String(text.parts[1].characters).contains("**"))
    }

    @Test func jumboOnlyForEmojiOnlyMessages() {
        let party = CustomEmoji(id: 5, name: "party", animated: true, url: nil)
        #expect(MessageContentRenderer.jumbo("<a:party:5> 🎉", emoji: [party])?.count == 2)
        #expect(MessageContentRenderer.jumbo("🎉🎉", emoji: [])?.count == 2)
        #expect(MessageContentRenderer.jumbo("hi 🎉", emoji: []) == nil)
        #expect(MessageContentRenderer.jumbo("1", emoji: []) == nil)
    }

    @Test func blocksSplitHeadingsQuotesAndCode() {
        let blocks = MessageContentRenderer.blocks("# Title\n> quoted\ntext\n```swift\nlet a = 1\n```\n-# small", mentions: [], emoji: [], accent: .monochrome)
        #expect(blocks.count == 5)
        if case .heading(_, let level) = blocks[0] { #expect(level == 1) } else { Issue.record("heading") }
        if case .quote = blocks[1] {} else { Issue.record("quote") }
        if case .code(let language, let body) = blocks[3] { #expect(language == "swift"); #expect(body == "let a = 1") } else { Issue.record("code") }
        if case .subtext = blocks[4] {} else { Issue.record("subtext") }
    }

    @Test func timelineRemovesDeletedMessages() async throws {
        let timeline = ChannelTimeline(channelID: 1, service: MockDiscordClient(messagesPerChannel: 10))
        let user = User(id: 7, username: "a", displayName: "A", avatarHue: 0)
        timeline.receive(Message(id: 100, channelID: 1, author: user, content: "x", timestamp: Date()))
        #expect(timeline.messages.contains { $0.id == 100 })
        timeline.remove(id: 100)
        #expect(!timeline.messages.contains { $0.id == 100 })
    }
}
