import Foundation

/// Strips well-known tracking parameters from the links in an outgoing message, so a pasted
/// share link does not carry the sender's campaign or account identifiers to the recipients.
/// Only the listed parameters go; every other byte of the link and the message stays as typed.
enum LinkCleaner {
    /// A local preference (not an account setting). On unless the person turned it off.
    static let defaultsKey = "PaneCordCleanOutgoingLinks"

    static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// Parameters that are tracking on every host.
    private static let universal: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid", "yclid", "twclid", "ttclid", "igshid", "igsh",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "ref_src", "ref_url", "s_cid", "vero_id", "mkt_tok",
    ]
    private static let universalPrefixes = ["utm_", "oly_", "pk_", "mtm_"]
    /// Parameters that are tracking only on these hosts (`si` is a share id there, `s`/`t` too).
    private static let hostSpecific: [(hosts: Set<String>, names: Set<String>)] = [
        (["youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "open.spotify.com", "spotify.link"], ["si"]),
        (["twitter.com", "mobile.twitter.com", "x.com", "mobile.x.com", "fxtwitter.com", "vxtwitter.com"], ["s", "t"]),
    ]

    static func cleanIfEnabled(_ text: String, defaults: UserDefaults = .standard) -> String {
        isEnabled(defaults) ? clean(text) : text
    }

    /// Cleans every `http(s)` link outside code spans and code blocks.
    static func clean(_ text: String) -> String {
        guard text.contains("http") else { return text }
        var result = ""
        for (blockIndex, block) in text.components(separatedBy: "```").enumerated() {
            if blockIndex > 0 { result += "```" }
            if blockIndex % 2 == 1 { result += block; continue }
            for (spanIndex, span) in block.components(separatedBy: "`").enumerated() {
                if spanIndex > 0 { result += "`" }
                result += spanIndex % 2 == 1 ? span : cleanLinks(in: span)
            }
        }
        return result
    }

    private static let linkPattern = try! NSRegularExpression(pattern: #"https?://[^\s<>]+"#)

    private static func cleanLinks(in text: String) -> String {
        let matches = linkPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text }
        var out = ""
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            out += text[cursor..<range.lowerBound]
            var link = String(text[range])
            // Sentence punctuation and a markdown link's closing bracket are not part of the URL.
            var tail = ""
            while let last = link.last, ".,;:!?)]}'\"*_~|".contains(last) { tail = String(last) + tail; link.removeLast() }
            out += cleanLink(link) + tail
            cursor = range.upperBound
        }
        out += text[cursor...]
        return out
    }

    static func cleanLink(_ link: String) -> String {
        guard let question = link.firstIndex(of: "?") else { return link }
        let fragmentStart = link.firstIndex(of: "#")
        if let fragmentStart, fragmentStart < question { return link }
        let queryEnd = fragmentStart ?? link.endIndex
        let base = link[..<question]
        let query = link[link.index(after: question)..<queryEnd]
        let fragment = link[queryEnd...]
        guard let host = URLComponents(string: String(base))?.host?.lowercased() else { return link }
        let specific = hostSpecific.filter { $0.hosts.contains(host) }.reduce(into: Set<String>()) { $0.formUnion($1.names) }
        let kept = query.split(separator: "&", omittingEmptySubsequences: true).filter { pair in
            let name = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).lowercased() } ?? ""
            let removed = universal.contains(name) || universalPrefixes.contains { name.hasPrefix($0) } || specific.contains(name)
            return !removed
        }
        if kept.count == query.split(separator: "&", omittingEmptySubsequences: true).count { return link }
        return String(base) + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + fragment
    }
}
