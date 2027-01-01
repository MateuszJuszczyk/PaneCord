import Foundation

/// Decides which incoming messages are read aloud, and what they say.
///
/// Discord marks a message for speech with `tts: true`; the account's `enableTtsCommand`
/// covers both sending and playback. The gate is pure so the decision can be tested
/// without a synthesizer.
public struct SpokenMessage: Equatable, Sendable {
    /// Message ids already spoken this session, so an edit or a re-delivery is not repeated.
    public var spoken: Set<Snowflake>

    public init(spoken: Set<Snowflake> = []) {
        self.spoken = spoken
    }

    /// True when the message should be read out.
    ///
    /// The signed-in account's own messages are never spoken back to it, and a message
    /// still being delivered has no server id worth remembering.
    public func shouldSpeak(_ message: Message, me: Snowflake?, enabled: Bool) -> Bool {
        guard enabled, message.tts, message.delivery == .sent else { return false }
        guard message.author.id != me else { return false }
        guard !spoken.contains(message.id) else { return false }
        return Self.text(for: message) != nil
    }

    /// Records one message as spoken. Returns the same value when it was already recorded.
    public func speaking(_ messageID: Snowflake) -> SpokenMessage {
        guard !spoken.contains(messageID) else { return self }
        var next = self
        next.spoken.insert(messageID)
        return next
    }

    /// The words to read, or nil when the body has nothing a voice can say.
    ///
    /// Mention and channel tokens are dropped rather than read as digits, and a custom
    /// emoji is read by its name. Markdown punctuation is left alone: the synthesizer
    /// already ignores it, and stripping it would mangle code and URLs.
    public static func text(for message: Message) -> String? {
        var body = SpoilerParser.preview(message.content, mayBeTruncated: true)
        for (pattern, replacement) in replacements {
            body = body.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        let collapsed = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Ordered so an emoji token is rewritten before the mention pattern can see its id.
    private static let replacements: [(String, String)] = [
        // `<a:name:id>` and `<:name:id>` become the name.
        (#"<a?:([A-Za-z0-9_~]+):\d+>"#, "$1"),
        // `</command:id>` becomes the command.
        (#"</([^:<>]+):\d+>"#, "$1"),
        // `<@id>`, `<@!id>`, `<@&id>` and `<#id>` have no name here, so they say nothing.
        (#"<@[!&]?\d+>"#, ""),
        (#"<#\d+>"#, ""),
    ]
}
