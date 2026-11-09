import SwiftUI

/// Minimal Discord-markdown renderer for the mock phase. The real parser lives in Rust
/// (`pc-markdown`, D9); Swift will only map its AST to AttributedString.
enum MessageSegment: Hashable {
    case text(AttributedString)
    case code(language: String, body: String)
}

@MainActor
enum MessageContentRenderer {
    private static var cache: [CacheKey: [MessageSegment]] = [:]
    private struct CacheKey: Hashable { let id: Snowflake; let content: String; let accent: AccentChoice }
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func segments(for message: Message, accent: AccentChoice) -> [MessageSegment] {
        let key = CacheKey(id: message.id, content: message.content, accent: accent)
        if let hit = cache[key] { return hit }
        if cache.count > 4_000 { cache.removeAll(keepingCapacity: true) }
        var result: [MessageSegment] = []
        let parts = message.content.components(separatedBy: "```")
        for (index, part) in parts.enumerated() {
            if index % 2 == 1 {
                var lines = part.components(separatedBy: "\n")
                let language = lines.count > 1 ? lines.removeFirst().trimmingCharacters(in: .whitespaces) : ""
                result.append(.code(language: language, body: lines.joined(separator: "\n").trimmingCharacters(in: .newlines)))
            } else {
                let trimmed = part.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty { result.append(.text(inline(trimmed, message: message, accent: accent))) }
            }
        }
        cache[key] = result
        return result
    }

    static func inline(_ raw: String, message: Message, accent: AccentChoice) -> AttributedString {
        var source = raw
        for user in message.mentions {
            source = source.replacingOccurrences(of: "<@\(user.id)>", with: "@\(user.displayName)")
        }
        var attributed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)

        // Bare URLs.
        let plain = String(attributed.characters)
        if let detector {
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = match.url, let range = Range(match.range, in: plain),
                      let lower = AttributedString.Index(range.lowerBound, within: attributed),
                      let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
                attributed[lower..<upper].link = url
                attributed[lower..<upper].foregroundColor = accent.color
            }
        }
        // Mentions.
        for user in message.mentions {
            var searchStart = attributed.startIndex
            while let range = attributed[searchStart...].range(of: "@\(user.displayName)") {
                attributed[range].foregroundColor = accent.color
                attributed[range].backgroundColor = accent.color.opacity(0.16)
                attributed[range].font = .system(size: 14.5, weight: .semibold)
                searchStart = range.upperBound
            }
        }
        return attributed
    }
}
