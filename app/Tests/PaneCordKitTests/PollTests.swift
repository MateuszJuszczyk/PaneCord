import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@Test func pollResultsDistinguishUnknownFromZero() throws {
    let base = #"{"question":{"text":"Pick"},"answers":[{"answer_id":1,"poll_media":{"text":"One","emoji":{"name":"👍"}}},{"answer_id":2,"poll_media":{"text":"Two"}}],"expiry":null,"allow_multiselect":true,"layout_type":99"#
    let unknown = try #require(CoreDiscordClient.poll(base + "}"))
    #expect(unknown.count(for: unknown.answers[0]) == nil)
    #expect(unknown.layoutType == 99)
    #expect(unknown.allowMultiselect)
    let known = try #require(CoreDiscordClient.poll(base + #", "results":{"is_finalized":true,"answer_counts":[{"id":1,"count":0,"me_voted":true}]}}"#))
    #expect(known.count(for: known.answers[0])?.count == 0)
    #expect(known.count(for: known.answers[0])?.meVoted == true)
    #expect(known.count(for: known.answers[1])?.count == 0)
    #expect(known.count(for: known.answers[1])?.meVoted == false)
    #expect(known.results?.isFinalized == true)
    #expect(known.answers[0].media.emoji?.name == "👍")
}

@Test func pollSurvivesMessageAndForwardMapping() throws {
    let payload = #"{"question":{"text":"Pick"},"answers":[{"answer_id":7,"poll_media":{"text":"One"}}],"expiry":"2026-11-14T12:00:00Z","allow_multiselect":false,"layout_type":1,"results":{"is_finalized":true,"answer_counts":[{"id":7,"count":0,"me_voted":true}]}}"#
    var wire = MessageView(pollJson: payload, id: 999, channelId: 9, guildId: nil, interactionApplicationId: nil,
        author: MessageAuthor(id: 1, username: "fixture", displayName: "Fixture", avatarUrl: nil, bot: false, nameStyle: nil, nameplate: nil),
        content: "", timestampMs: 1000, editedMs: nil, nonce: nil,
        kind: 0, flags: 0, systemText: nil, hideContent: false, mentionsEveryone: false, mentionsMe: false,
        attachments: [], embeds: [], reactions: [], stickers: [], reply: nil,
        forward: ForwardView(pollJson: payload, content: "", timestampMs: nil, edited: false, attachments: [], embeds: [], stickers: []),
        pinned: false, tts: false,
        mentions: [], customEmoji: [], components: [])
    let mapped = CoreDiscordClient.message(wire)
    let poll = try #require(mapped.poll)
    #expect(poll.question.text == "Pick")
    #expect(poll.answers[0].answerID == 7)
    #expect(poll.results?.isFinalized == true)
    #expect(poll.count(for: poll.answers[0])?.count == 0)
    #expect(mapped.forward?.poll == poll)
    wire.pollJson = "malformed"
    #expect(CoreDiscordClient.message(wire).poll == nil)
    #expect(CoreDiscordClient.message(wire).forward?.poll == poll)
}
