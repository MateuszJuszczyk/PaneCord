import Foundation

/// One Rich Presence activity. `kind` is Discord's activity type: 0 playing, 2 listening,
/// 3 watching, 4 custom status. A custom status is a status line, not a presence, so it
/// never reaches this type.
public struct RichActivity: Hashable, Sendable {
    public var kind: UInt64?
    public var name: String?
    public var state: String?
    public var details: String?
    /// Stream or external link the activity points at.
    public var url: URL?
    public var emojiName: String?
    public var largeImage: URL?
    public var largeText: String?
    public var smallImage: URL?
    public var smallText: String?
    public var start: Date?
    public var end: Date?
    public var partyCurrent: Int?
    public var partyMax: Int?
    public var buttons: [RichActivityButton]
    /// The track a Listening to Spotify activity is playing.
    public var spotifyTrackID: String?
    public var isSpotify: Bool { kind == 2 && name == "Spotify" }
    /// The track page in Spotify's web player.
    public var spotifyTrackURL: URL? {
        guard isSpotify, let spotifyTrackID else { return nil }
        return URL(string: "https://open.spotify.com/track/\(spotifyTrackID)")
    }
    /// Playback position in 0...1, when both ends of the track are known.
    public func progress(at now: Date) -> Double? {
        guard let start, let end, end > start else { return nil }
        return min(1, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start)))
    }

    public static let customStatusKind: UInt64 = 4

    public init(kind: UInt64? = nil, name: String? = nil, state: String? = nil, details: String? = nil,
                url: URL? = nil, emojiName: String? = nil, largeImage: URL? = nil, largeText: String? = nil,
                smallImage: URL? = nil, smallText: String? = nil, start: Date? = nil, end: Date? = nil,
                partyCurrent: Int? = nil, partyMax: Int? = nil, buttons: [RichActivityButton] = [],
                spotifyTrackID: String? = nil) {
        self.kind = kind; self.name = name; self.state = state; self.details = details
        self.url = url; self.emojiName = emojiName
        self.largeImage = largeImage; self.largeText = largeText
        self.smallImage = smallImage; self.smallText = smallText
        self.start = start; self.end = end
        self.partyCurrent = partyCurrent; self.partyMax = partyMax
        self.buttons = buttons
        self.spotifyTrackID = spotifyTrackID
    }

    /// The one-line summary the core also puts in `User.activities`, so the profile card can
    /// skip a plain line that a block already covers.
    public var summary: String? {
        let text: String?
        if kind == Self.customStatusKind {
            text = state
        } else if let name, !name.isEmpty {
            text = type.verb.map { "\($0) \(name)" } ?? name
        } else {
            text = nil
        }
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    /// The summary in the interface language. The core always writes its line in English.
    public var line: String? {
        guard let summary, kind != Self.customStatusKind, let name, let key = type.lineKey else { return summary }
        return LocalizedString.string(key, name)
    }

    /// Discord's activity type, with the verb the summary line uses and the symbol the
    /// profile card shows beside it. An unknown or absent type keeps the bare name.
    public var type: RichActivityType { RichActivityType(kind: kind) }

    /// Elapsed time for a running activity, time left for one with a future end, and
    /// `Ended` once the end has passed. Nil when the activity carries no start.
    public static func timerText(start: Date?, end: Date?, now: Date) -> String? {
        guard let start else { return nil }
        if let end {
            let remaining = end.timeIntervalSince(now)
            return remaining > 0 ? LocalizedString.string("activity.time.left", clock(remaining)) : LocalizedString.string("activity.time.ended")
        }
        return LocalizedString.string("activity.time.elapsed", clock(now.timeIntervalSince(start)))
    }

    /// `2 of 5` when the party reports both its size and its cap.
    public var partyText: String? {
        guard let partyCurrent, let partyMax else { return nil }
        return LocalizedString.string("activity.party", partyCurrent, partyMax)
    }

    /// Hours are dropped below an hour, so a short session reads `04:12` rather than `00:04:12`.
    private static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds))
        let (hours, minutes, secs) = (total / 3600, (total % 3600) / 60, total % 60)
        return hours > 0 ? String(format: "%02d:%02d:%02d", hours, minutes, secs)
                         : String(format: "%02d:%02d", minutes, secs)
    }
}

public struct RichActivityButton: Hashable, Sendable, Identifiable {
    public var label: String
    public var url: URL

    public var id: String { "\(label)|\(url.absoluteString)" }

    public init(label: String, url: URL) {
        self.label = label; self.url = url
    }
}

/// Discord's activity types. The verb matches the core's `activity_text`, so the plain
/// summary line and the rich block never disagree.
public enum RichActivityType: Hashable, Sendable, CaseIterable {
    case playing, streaming, listening, watching, custom, competing, unknown

    public init(kind: UInt64?) {
        switch kind {
        case 0: self = .playing
        case 1: self = .streaming
        case 2: self = .listening
        case 3: self = .watching
        case 4: self = .custom
        case 5: self = .competing
        default: self = .unknown
        }
    }

    /// The sentence around the activity name in the interface language. Nil keeps the bare name.
    var lineKey: String? {
        switch self {
        case .playing: "activity.line.playing"
        case .streaming: "activity.line.streaming"
        case .listening: "activity.line.listening"
        case .watching: "activity.line.watching"
        case .competing: "activity.line.competing"
        case .custom, .unknown: nil
        }
    }

    /// The word the core's English summary line puts before the activity name.
    public var verb: String? {
        switch self {
        case .playing: "Playing"
        case .streaming: "Streaming"
        case .listening: "Listening to"
        case .watching: "Watching"
        case .competing: "Competing in"
        case .custom, .unknown: nil
        }
    }

    /// SF Symbol shown beside the activity. A custom status is a status line, not a
    /// presence, so it has no icon of its own.
    public var symbolName: String? {
        switch self {
        case .playing: "gamecontroller.fill"
        case .streaming: "dot.radiowaves.left.and.right"
        case .listening: "music.note"
        case .watching: "play.rectangle.fill"
        case .competing: "trophy.fill"
        case .custom, .unknown: nil
        }
    }

    /// Streaming is the one type Discord tints, so the icon is not a uniform grey.
    public var isLive: Bool { self == .streaming }
}
