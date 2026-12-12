import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

/// The announcement strings the annotated rows hand to VoiceOver. Each one is built from a
/// model value, so the wording is testable without a running view.
@MainActor @Suite struct AccessibilityTests {
    private func user(_ id: Snowflake, _ name: String) -> User {
        User(id: id, username: name, displayName: name, avatarHue: 0)
    }

    private func message(_ content: String, id: Snowflake = 1) -> Message {
        Message(id: id, channelID: 9, author: user(1, "Alice"), content: content,
                timestamp: Date(timeIntervalSince1970: 1_700_000_000))
    }

    /// The same numeric form the row's header shows for a message older than yesterday.
    private func stamp(_ message: Message) -> String {
        message.timestamp.formatted(date: .numeric, time: .shortened)
    }

    @Test func polishMentionBadgeUsesTheFullCountAndCorrectForm() {
        for (number, expected) in [(0, "0 wzmianek"), (1, "1 wzmianka"), (2, "2 wzmianki"),
                                   (5, "5 wzmianek"), (12, "12 wzmianek"), (14, "14 wzmianek"),
                                   (22, "22 wzmianki"), (101, "101 wzmianek"), (122, "122 wzmianki")] {
            #expect(MentionBadge.announcement(number, language: "pl") == expected)
        }
    }

    @Test func plainMessageAnnouncesAuthorTimeAndBody() {
        let row = message("hello there")
        #expect(MessageAnnouncement.text(for: row) == "Alice, \(stamp(row)). hello there")
    }

    @Test func displayNameOverrideWins() {
        let row = message("hello there")
        #expect(MessageAnnouncement.text(for: row, names: [1: "Alice (nickname)"])
                == "Alice (nickname), \(stamp(row)). hello there")
    }

    @Test func markdownAndCustomEmojiAreReadAsWords() {
        #expect(MessageAnnouncement.bodyText(message("**bold** and `code`")) == "bold and code")
        var row = message("<:party:42>")
        row.customEmoji = [CustomEmoji(id: 42, name: "party", animated: false, url: nil)]
        #expect(MessageAnnouncement.bodyText(row) == "party")
    }

    @Test func spoilerBodyIsNotReadAloud() {
        #expect(MessageAnnouncement.bodyText(message("before ||secret|| after")) == "before [Reveal spoiler] after")
    }

    @Test func automaticAnnouncementProtectsTruncatedRepliesAndSpoilerFilenames() {
        var row = message("visible ||private body")
        row.reply = ReplyPreview(messageID: 2, author: user(2, "Bob"), excerpt: "reply ||private reply")
        row.attachments = [Attachment(id: 3, filename: "SPOILER_private.png", width: 640, height: 480,
                                      placeholderHue: 0, contentType: "image/png", isSpoiler: true)]
        let spoken = MessageAnnouncement.text(for: row)
        #expect(!spoken.contains("private"))
        #expect(spoken.contains("visible"))
        #expect(spoken.contains("Bob"))
        #expect(spoken.contains(LocalizedString.string("composer.format.spoiler")))
    }

    @Test func searchSnippetHidesSpoilersIncludingTruncatedOnes() {
        // A search excerpt can be cut mid-spoiler by the server; the hidden text must
        // not appear in the snippet VoiceOver reads.
        let closed = ResultRow.snippet(message("before ||secret|| after"), terms: [], highlight: .yellow)
        #expect(!String(closed.characters).contains("secret"))
        let truncated = ResultRow.snippet(message("before ||secret"), terms: [], highlight: .yellow)
        #expect(!String(truncated.characters).contains("secret"))
        #expect(String(truncated.characters).contains("before"))
    }

    @Test func replyAnnouncesWhatItRepliesTo() {
        var row = message("agreed")
        row.reply = ReplyPreview(messageID: 2, author: user(2, "Bob"), excerpt: "the original point")
        #expect(MessageAnnouncement.text(for: row).hasSuffix("agreed. Replying to Bob: the original point"))

        row.reply = ReplyPreview(messageID: 2, author: user(2, "Bob"), excerpt: "", hasMedia: true)
        #expect(MessageAnnouncement.text(for: row).hasSuffix("agreed. Replying to Bob, attachment"))

        row.reply = ReplyPreview(messageID: 2, author: user(2, "Bob"), excerpt: "", state: .deleted)
        #expect(MessageAnnouncement.text(for: row).hasSuffix("agreed. Replying to Bob, the original message was deleted"))

        row.reply = ReplyPreview(messageID: 2, author: user(2, "Bob"), excerpt: "", state: .unknown)
        #expect(MessageAnnouncement.text(for: row).hasSuffix("agreed. Replying to Bob, the original message could not be loaded"))
    }

    @Test func editedMessageSaysSo() {
        var row = message("fixed typo")
        row.editedAt = Date(timeIntervalSince1970: 1_700_000_100)
        #expect(MessageAnnouncement.text(for: row).hasSuffix("fixed typo. Edited"))
    }

    @Test func reactionsAnnounceCounts() {
        var row = message("nice")
        row.reactions = [Reaction(emoji: "👍", count: 2, me: false), Reaction(emoji: "❤️", count: 1, me: true)]
        #expect(MessageAnnouncement.text(for: row).hasSuffix("nice. 2 reactions: 👍 2, ❤️ 1"))

        row.reactions = [Reaction(emoji: "👍", count: 1, me: true)]
        #expect(MessageAnnouncement.text(for: row).hasSuffix("nice. 1 reaction: 👍 1"))

        row.reactions = [Reaction(emoji: "party", count: 4, me: false,
                                  custom: CustomEmoji(id: 42, name: "party", animated: false, url: nil))]
        #expect(MessageAnnouncement.text(for: row).hasSuffix("nice. 1 reaction: party 4"))
    }

    @Test func attachmentsAnnounceKindAndName() {
        var row = message("look")
        row.attachments = [Attachment(id: 3, filename: "cat.png", width: 640, height: 480, placeholderHue: 0,
                                      contentType: "image/png")]
        #expect(MessageAnnouncement.text(for: row).hasSuffix("look. Image attachment, cat.png"))

        row.attachments = [Attachment(id: 4, filename: "notes.pdf", width: nil, height: nil, placeholderHue: 0,
                                      contentType: "application/pdf"),
                           Attachment(id: 5, filename: "clip.mp4", width: 1280, height: 720, placeholderHue: 0,
                                      contentType: "video/mp4")]
        #expect(MessageAnnouncement.text(for: row).hasSuffix("look. File attachment, notes.pdf. Video attachment, clip.mp4"))
    }

    @Test func participantAnnouncesEveryFlag() {
        let quiet = VoiceParticipant(user: 1)
        #expect(VoiceParticipantAnnouncement.text(name: "Alice", participant: quiet) == "Alice")

        let flags: [(VoiceParticipant, String)] = [
            (VoiceParticipant(user: 1, speaking: true), "speaking"),
            (VoiceParticipant(user: 1, speakingSoundboard: true), "playing a soundboard sound"),
            (VoiceParticipant(user: 1, suppressed: true), "suppressed"),
            (VoiceParticipant(user: 1, muted: true), "server muted"),
            (VoiceParticipant(user: 1, deafened: true), "server deafened"),
            (VoiceParticipant(user: 1, selfMuted: true), "muted"),
            (VoiceParticipant(user: 1, selfDeafened: true), "deafened"),
        ]
        for (participant, word) in flags {
            #expect(VoiceParticipantAnnouncement.text(name: "Alice", participant: participant) == "Alice, \(word)")
        }

        #expect(VoiceParticipantAnnouncement.text(name: "Alice", participant: quiet, mutedForYou: true)
                == "Alice, muted for you")

        let all = VoiceParticipant(user: 1, muted: true, deafened: true, selfMuted: true, selfDeafened: true,
                                   suppressed: true, speaking: true, speakingSoundboard: true)
        #expect(VoiceParticipantAnnouncement.text(name: "Alice", participant: all, mutedForYou: true)
                == "Alice, speaking, playing a soundboard sound, suppressed, server muted, server deafened, muted, deafened, muted for you")
    }

    @Test func channelRowAnnouncesNameKindUnreadAndMentions() {
        let unread = Channel(id: 5, guildID: 1, name: "general", kind: .text, position: 0,
                             hasUnread: true, mentionCount: 3)
        #expect(ChannelAnnouncement.text(for: unread) == "general, text channel, unread, 3 mentions")

        let quiet = Channel(id: 6, guildID: 1, name: "Lounge", kind: .voice, position: 1)
        #expect(ChannelAnnouncement.text(for: quiet) == "Lounge, voice channel")

        let one = Channel(id: 7, guildID: 1, name: "news", kind: .announcement, position: 2,
                          hasUnread: true, mentionCount: 1)
        #expect(ChannelAnnouncement.text(for: one) == "news, announcement channel, unread, 1 mention")
    }

    @Test func microphoneToggleAnnouncesWhetherAudioIsBeingSent() {
        let live = MicrophoneAccessibility.microphone(muted: false, deafened: false,
                                                      serverMuted: false, syncError: nil)
        #expect(live.isLive)
        #expect(!live.isSelected)
        #expect(live.label == "Mute")

        let muted = MicrophoneAccessibility.microphone(muted: true, deafened: false,
                                                       serverMuted: false, syncError: nil)
        #expect(!muted.isLive)
        #expect(muted.isSelected)
        #expect(muted.label == "Unmute")
        #expect(muted.value == "muted")

        let deafened = MicrophoneAccessibility.microphone(muted: false, deafened: true,
                                                          serverMuted: false, syncError: nil)
        #expect(!deafened.isLive, "deafen also stops the microphone from being sent")
        #expect(deafened.value == "muted")
    }

    @Test func serverMuteAndPendingSyncAreSpokenSeparatelyFromLocalFlags() {
        let server = MicrophoneAccessibility.microphone(muted: false, deafened: false,
                                                        serverMuted: true, syncError: nil)
        #expect(!server.isLive, "a server mute stops transmission even with the local flag off")
        #expect(server.value == "server muted")

        let pending = MicrophoneAccessibility.microphone(
            muted: true, deafened: false, serverMuted: false,
            syncError: "Could not update voice controls. Try again.")
        #expect(!pending.isLive)
        #expect(pending.value.contains("muted"))
        #expect(pending.value.contains("Could not update voice controls. Try again."),
                "the pending synchronisation is part of the spoken state")

        let deafen = MicrophoneAccessibility.deafen(deafened: true, serverDeafened: false,
                                                    syncError: nil)
        #expect(!deafen.isLive)
        #expect(deafen.label == "Undeafen")
        #expect(deafen.value == "deafened")
    }
}
