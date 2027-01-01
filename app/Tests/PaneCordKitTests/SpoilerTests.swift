import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct SpoilerTests {
    @Test func parsesEscapesUnclosedAndMultipleSpoilers() {
        #expect(SpoilerParser.spans("before ||one|| and ||two|| after") == [
            .init(text: "before ", concealed: false), .init(text: "one", concealed: true),
            .init(text: " and ", concealed: false), .init(text: "two", concealed: true),
            .init(text: " after", concealed: false)])
        for literal in ["||||", "https://example.com/a||b||c", "unclosed ||secret", #"\||literal\||"#, "`||code||`", "``a ` ||code||``", "```swift\n||code||\n```",
                        "[label](https://example.com/a||b||c)", "<https://example.com/a||b||c>"] {
            #expect(!SpoilerParser.spans(literal).contains(where: { $0.concealed }), "\(literal)")
        }
        #expect(SpoilerParser.spans(#"\\||hidden||"#).last == .init(text: "hidden", concealed: true))
        #expect(SpoilerParser.preview("||a `||literal||` b||") == "[Spoiler]")
        #expect(SpoilerParser.preview("||one|| ||unclosed") == "[Spoiler] ||unclosed")
        #expect(SpoilerParser.preview("before ||truncated secret…", mayBeTruncated: true) == "before [Spoiler]")
    }

    @Test func publicLinksRemainActiveAndDisclosuresAreIndependent() {
        let parsed = MessageContentRenderer.rich("https://example.com/public ||https://example.com/secret|| ||second||", [], [], .monochrome)
        let hidden = parsed.presentation(revealed: [])
        #expect(hidden.linkLabels[URL(string: "https://example.com/public")!] != nil)
        #expect(hidden.linkLabels[URL(string: "https://example.com/secret")!] == nil)
        let first = parsed.segments.firstIndex { $0.concealed }!
        let partial = parsed.presentation(revealed: [first])
        #expect(partial.linkLabels[URL(string: "https://example.com/secret")!] != nil)
        #expect(!partial.parts.map { String($0.characters) }.joined().contains("second"))
        #expect(SpoilerParser.concealsPreviews("||https://example.com/secret||"))
        #expect(!SpoilerParser.concealsPreviews("`||literal||`"))
    }

    @Test func hiddenPresentationContainsNoSecretLinksEmojiOrCopyText() throws {
        let secret = "||secret [masked](https://example.com/private) <:secret:9>|| public"
        let emoji = CustomEmoji(id: 9, name: "secret", animated: false, url: URL(string: "https://cdn.discordapp.com/emojis/9.png"))
        let parsed = MessageContentRenderer.rich(secret, [], [emoji], .monochrome)
        let hidden = parsed.presentation(revealed: [])
        #expect(hidden.parts.map { String($0.characters) }.joined() == "[Reveal spoiler] public")
        #expect(hidden.emoji.isEmpty)
        #expect(hidden.segments.isEmpty)
        #expect(Set(hidden.linkLabels.keys) == [RichText.revealURL(0)])
        let visible = parsed.presentation(revealed: [0])
        #expect(visible.parts.map { String($0.characters) }.joined().contains("secret masked"))
        #expect(visible.emoji == [emoji])
        #expect(visible.linkLabels[URL(string: "https://example.com/private")!] == ["masked"])
    }

    @Test func spoilerInsideLinkLabelHidesWholeLinkAndRestoresDestination() {
        let parsed = MessageContentRenderer.rich("[public ||secret|| label](https://example.com/private)", [], [], .monochrome)
        let hidden = parsed.presentation(revealed: [])
        #expect(hidden.parts.map { String($0.characters) }.joined() == "[Reveal spoiler]")
        #expect(hidden.linkLabels.keys.allSatisfy { $0.scheme == "panecord-spoiler" })
        let visible = parsed.presentation(revealed: [0])
        #expect(visible.linkLabels[URL(string: "https://example.com/private")!] == ["public secret label"])
    }

    @Test func emptyLinesBesideASpoilerOfSeveralLinesStay() {
        func shape(_ raw: String) -> [String] {
            MessageContentRenderer.blocks(raw, mentions: [], emoji: [], accent: .monochrome).map {
                switch $0 { case .spoiler: "spoiler"; case .blank(let lines): "\(lines) blank"; default: "text" }
            }
        }
        #expect(shape("one\n\n||two\nthree||\n\n\nfour") == ["text", "1 blank", "spoiler", "2 blank", "text"])
        #expect(shape("one\n||two\nthree||\nfour") == ["text", "spoiler", "text"])
        #expect(shape("||two\nthree||\n\n") == ["spoiler"])
    }

    @Test func multilineSpoilerIsGatedBeforeBlockParsing() throws {
        let blocks = MessageContentRenderer.blocks("||hidden\n# heading\n```swift\nsecret\n```\nhttps://example.com||", mentions: [], emoji: [], accent: .monochrome)
        #expect(blocks.count == 1)
        guard case .spoiler(let concealed) = try #require(blocks.first) else { Issue.record("missing gate"); return }
        #expect(concealed.count > 1)
        var mounted = false
        let presentation = SpoilerPresentation.content(isSpoiler: true, revealed: false) { mounted = true; return concealed }
        #expect(presentation == nil)
        #expect(!mounted)
    }

    @Test func attachmentGateNeverBuildsHiddenContentForAnyKind() {
        let fixtures: [(String, String, Int?, [UInt8])] = [
            ("secret.png", "image/png", 100, []), ("secret.mp4", "video/mp4", 100, []),
            ("secret.mp3", "audio/mpeg", nil, []), ("secret.ogg", "audio/ogg", nil, [1, 2]),
            ("secret.pdf", "application/pdf", nil, [])]
        var kinds: Set<PaneCordKit.Attachment.Kind> = []
        for (name, type, dimension, waveform) in fixtures {
            let attachment = PaneCordKit.Attachment(id: 1, filename: name, width: dimension, height: dimension, placeholderHue: 0,
                                        url: URL(string: "https://cdn.discordapp.com/attachments/1/2/secret"),
                                        contentType: type, altText: "secret alt", isSpoiler: true,
                                        durationSecs: waveform.isEmpty ? nil : 1, waveform: waveform)
            kinds.insert(attachment.kind)
            #expect(SpoilerPresentation.attachmentSummary([attachment]) == "Spoiler attachment")
            var builds = 0
            let hidden = SpoilerPresentation.content(isSpoiler: attachment.isSpoiler, revealed: false) { builds += 1; return attachment }
            #expect(hidden == nil)
            #expect(builds == 0) // No URL, alt text, filename, task, player or download action can be mounted.
            #expect(SpoilerPresentation.content(isSpoiler: true, revealed: true) { attachment } == attachment)
            #expect(SpoilerPresentation.content(isSpoiler: false, revealed: false) { attachment } == attachment)
        }
        #expect(kinds == [.image, .video, .audio, .voice, .file])
    }

    @Test func disclosureStateIsMessageChannelAndContentScopedAndPruned() {
        let state = SpoilerRevealState()
        let first = SpoilerContext(state: state, message: .init(channelID: 1, messageID: 2))
        let otherMessage = SpoilerContext(state: state, message: .init(channelID: 1, messageID: 3))
        let otherChannel = SpoilerContext(state: state, message: .init(channelID: 9, messageID: 2))
        var changes = 0
        state.didReveal = { changes += 1 }
        state.reveal(first.key("old"))
        state.reveal(first.key("old"))
        #expect(changes == 1)
        #expect(state.revealed.contains(first.key("old")))
        #expect(!state.revealed.contains(otherMessage.key("old")))
        #expect(!state.revealed.contains(otherChannel.key("old")))
        #expect(!state.revealed.contains(first.key("edited")))
        #expect(!state.revealed.contains(first.key("old", segment: 1)))
        state.retain(messages: [otherMessage.message])
        #expect(state.revealed.isEmpty)
    }
}
