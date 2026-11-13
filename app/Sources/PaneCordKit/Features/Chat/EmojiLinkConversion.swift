import Foundation

/// Explicit draft editing only. This does not grant emoji permissions or send a message.
enum EmojiLinkConversion {
    static func convert(_ source: String) -> String? {
        // Keep code, spoilers and markdown destinations intact. Mixed syntax can be
        // supported after sharing a complete markdown parser with the renderer.
        guard !source.contains("`"), !source.contains("||"), !source.contains("](") else { return nil }
        let pattern = #"<(a?):[A-Za-z0-9_]{2,32}:([0-9]{1,20})>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let result = NSMutableString(string: source)
        var changed = false
        for match in regex.matches(in: source, range: NSRange(source.startIndex..., in: source)).reversed() {
            guard let range = Range(match.range, in: source),
                  let idRange = Range(match.range(at: 2), in: source),
                  let id = UInt64(source[idRange]), id > 0 else { continue }
            var cursor = range.lowerBound
            var escapes = 0
            while cursor > source.startIndex {
                let previous = source.index(before: cursor)
                guard source[previous] == "\\" else { break }
                escapes += 1; cursor = previous
            }
            guard escapes % 2 == 0 else { continue }
            let suffix = match.range(at: 1).length == 0 ? "png" : "gif"
            result.replaceCharacters(in: match.range, with: "https://cdn.discordapp.com/emojis/\(id).\(suffix)?size=96")
            changed = true
        }
        guard changed, result.length <= 2_000 else { return nil }
        return result as String
    }
}
