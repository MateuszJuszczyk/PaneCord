import SwiftUI

/// Inline text with custom emoji slots: `parts.count == emoji.count + 1`, emoji[i] sits
/// between parts[i] and parts[i + 1]. Kept separate so emoji images can arrive later
/// without re-parsing markdown.
struct RichText: Hashable {
    var parts: [AttributedString]
    var emoji: [CustomEmoji]

    var linkLabels: [URL: [String]] {
        var labels: [URL: [String]] = [:]
        for part in parts {
            for run in part.runs {
                if let url = run.link { labels[url, default: []].append(String(part[run.range].characters)) }
            }
        }
        return labels
    }
}

enum MessageBlock: Hashable {
    case paragraph(RichText)
    case heading(RichText, level: Int)
    case subtext(RichText)
    case quote(RichText)
    case code(language: String, body: String)
}

/// Minimal Discord-markdown renderer. The real parser is planned in Rust (`pc-markdown`, D9);
/// this one handles code blocks, headings, `-#` subtext, quotes, inline markdown, links,
/// mentions (`<@id>`, `<@&id>`, `<#id>`), custom emoji and `<t:…>` timestamps.
@MainActor
enum MessageContentRenderer {
    private static var cache: [CacheKey: [MessageBlock]] = [:]
    private struct CacheKey: Hashable { let raw: String; let mentions: [MentionRef]; let emoji: [CustomEmoji]; let accent: AccentChoice }
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    static let bodySize: CGFloat = 14.5

    /// Mention table for a message: resolved refs from the core plus mock `mentions` users.
    static func mentionTable(_ message: Message) -> [MentionRef] {
        var refs = message.mentionRefs
        for user in message.mentions where !refs.contains(where: { $0.kind == .user && $0.id == user.id }) {
            refs.append(MentionRef(kind: .user, id: user.id, name: user.displayName))
        }
        return refs
    }

    static func blocks(_ raw: String, mentions: [MentionRef], emoji: [CustomEmoji], accent: AccentChoice) -> [MessageBlock] {
        let key = CacheKey(raw: raw, mentions: mentions, emoji: emoji, accent: accent)
        if let hit = cache[key] { return hit }
        if cache.count > 4_000 { cache.removeAll(keepingCapacity: true) }
        var result: [MessageBlock] = []
        for (index, part) in raw.components(separatedBy: "```").enumerated() {
            if index % 2 == 1 {
                var lines = part.components(separatedBy: "\n")
                let language = lines.count > 1 ? lines.removeFirst().trimmingCharacters(in: .whitespaces) : ""
                result.append(.code(language: language, body: lines.joined(separator: "\n").trimmingCharacters(in: .newlines)))
                continue
            }
            var paragraph: [String] = []
            var quote: [String] = []
            func flushParagraph() {
                let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !text.isEmpty { result.append(.paragraph(rich(text, mentions, emoji, accent))) }
                paragraph = []
            }
            func flushQuote() {
                if !quote.isEmpty { result.append(.quote(rich(quote.joined(separator: "\n"), mentions, emoji, accent))) }
                quote = []
            }
            var quoteRest = false
            for line in part.components(separatedBy: "\n") {
                if quoteRest { quote.append(line); continue }
                if line.hasPrefix(">>> ") { flushParagraph(); quoteRest = true; quote.append(String(line.dropFirst(4))); continue }
                if line.hasPrefix("> ") || line == ">" { flushParagraph(); quote.append(String(line.dropFirst(min(2, line.count)))); continue }
                flushQuote()
                if let (level, text) = heading(line) {
                    flushParagraph()
                    result.append(level == 0 ? .subtext(rich(text, mentions, emoji, accent)) : .heading(rich(text, mentions, emoji, accent), level: level))
                } else {
                    paragraph.append(line)
                }
            }
            flushParagraph(); flushQuote()
        }
        cache[key] = result
        return result
    }

    private static func heading(_ line: String) -> (Int, String)? {
        for (prefix, level) in [("### ", 3), ("## ", 2), ("# ", 1), ("-# ", 0)] where line.hasPrefix(prefix) {
            return (level, String(line.dropFirst(prefix.count)))
        }
        return nil
    }

    private static let emojiMarker: Character = "\u{FFFC}"

    /// Inline markdown with tokens swapped for sentinels before parsing, so names containing
    /// markdown characters are never interpreted.
    static func rich(_ raw: String, _ mentions: [MentionRef], _ emojiTable: [CustomEmoji], _ accent: AccentChoice) -> RichText {
        var source = ""
        var replacements: [AttributedString] = []
        var emoji: [CustomEmoji] = []
        var rest = Substring(raw)
        while let open = rest.firstIndex(of: "<") {
            source += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ">"), rest.distance(from: open, to: close) <= 100 else {
                source += "<"; rest = rest[rest.index(after: open)...]; continue
            }
            let inner = String(rest[rest.index(after: open)..<close])
            if let token = Token(inner) {
                switch token {
                case .emoji(let name, let id, let animated):
                    emoji.append(emojiTable.first { $0.id == id } ?? CustomEmoji(id: id, name: name, animated: animated, url: nil))
                    source.append(emojiMarker)
                case .timestamp(let seconds, let style):
                    source += timestampText(seconds, style)
                default:
                    source += "\u{E000}\(replacements.count)\u{E001}"
                    replacements.append(pill(token, mentions, accent))
                }
            } else {
                source += "<" + inner + ">"
            }
            rest = rest[rest.index(after: close)...]
        }
        source += rest

        var attributed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
        let plain = String(attributed.characters)
        if let detector {
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = match.url, let range = Range(match.range, in: plain),
                      let lower = AttributedString.Index(range.lowerBound, within: attributed),
                      let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
                // Do not overwrite a markdown destination with a detector match in its label.
                guard !attributed[lower..<upper].runs.contains(where: { $0.link != nil }) else { continue }
                attributed[lower..<upper].link = url
            }
        }
        for run in attributed.runs where run.link != nil { attributed[run.range].foregroundColor = accent.color }
        for (index, replacement) in replacements.enumerated() {
            if let range = attributed.range(of: "\u{E000}\(index)\u{E001}") { attributed.replaceSubrange(range, with: replacement) }
        }
        // Split at emoji markers.
        var parts: [AttributedString] = []
        var cursor = attributed.startIndex
        var searchStart = attributed.startIndex
        while let range = attributed[searchStart...].range(of: String(emojiMarker)) {
            parts.append(AttributedString(attributed[cursor..<range.lowerBound]))
            cursor = range.upperBound; searchStart = range.upperBound
        }
        parts.append(AttributedString(attributed[cursor...]))
        if parts.count != emoji.count + 1 { return RichText(parts: [attributed], emoji: []) }
        return RichText(parts: parts, emoji: emoji)
    }

    private static func pill(_ token: Token, _ mentions: [MentionRef], _ accent: AccentChoice) -> AttributedString {
        let text: String
        var color = accent.color
        switch token {
        case .user(let id): text = "@" + (mentions.first { $0.kind == .user && $0.id == id }?.name ?? "unknown-user")
        case .role(let id):
            let ref = mentions.first { $0.kind == .role && $0.id == id }
            text = "@" + (ref?.name ?? "unknown-role")
            if let rgb = ref?.color { color = Color(rgb: rgb) }
        case .channel(let id): text = "#" + (mentions.first { $0.kind == .channel && $0.id == id }?.name ?? "unknown")
        default: text = ""
        }
        var result = AttributedString("\u{2009}\(text)\u{2009}")
        result.foregroundColor = color
        result.backgroundColor = color.opacity(0.16)
        result.font = .system(size: bodySize, weight: .medium)
        return result
    }

    private static func timestampText(_ seconds: Int, _ style: String) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        switch style {
        case "t": return date.formatted(date: .omitted, time: .shortened)
        case "T": return date.formatted(date: .omitted, time: .standard)
        case "d": return date.formatted(date: .numeric, time: .omitted)
        case "D": return date.formatted(date: .long, time: .omitted)
        case "F": return date.formatted(date: .complete, time: .shortened)
        case "R": return date.formatted(.relative(presentation: .named))
        default: return date.formatted(date: .long, time: .shortened)
        }
    }

    enum Token {
        case user(Snowflake), role(Snowflake), channel(Snowflake), emoji(String, Snowflake, Bool), timestamp(Int, String)
        init?(_ inner: String) {
            if inner.hasPrefix("@&"), let id = Snowflake(inner.dropFirst(2)) { self = .role(id) }
            else if inner.hasPrefix("@!"), let id = Snowflake(inner.dropFirst(2)) { self = .user(id) }
            else if inner.hasPrefix("@"), let id = Snowflake(inner.dropFirst()) { self = .user(id) }
            else if inner.hasPrefix("#"), let id = Snowflake(inner.dropFirst()) { self = .channel(id) }
            else if inner.hasPrefix("t:") {
                let parts = inner.split(separator: ":")
                guard parts.count >= 2, let seconds = Int(parts[1]) else { return nil }
                self = .timestamp(seconds, parts.count > 2 ? String(parts[2]) : "f")
            } else {
                let animated = inner.hasPrefix("a:")
                let body = animated ? inner.dropFirst(2) : (inner.hasPrefix(":") ? inner.dropFirst() : Substring(""))
                let parts = body.split(separator: ":", omittingEmptySubsequences: false)
                guard parts.count == 2, !parts[0].isEmpty, let id = Snowflake(parts[1]) else { return nil }
                self = .emoji(String(parts[0]), id, animated)
            }
        }
    }

    /// Emoji-only messages (≤ 30 emoji, custom or Unicode) render as jumbo emoji.
    enum JumboItem: Hashable { case custom(CustomEmoji), unicode(String) }
    static func jumbo(_ raw: String, emoji table: [CustomEmoji]) -> [JumboItem]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 400 else { return nil }
        var items: [JumboItem] = []
        var rest = Substring(trimmed)
        while let first = rest.first {
            if first.isWhitespace { rest = rest.dropFirst(); continue }
            if first == "<", let close = rest.firstIndex(of: ">"), case .emoji(let name, let id, let animated)? = Token(String(rest[rest.index(after: rest.startIndex)..<close])) {
                items.append(.custom(table.first { $0.id == id } ?? CustomEmoji(id: id, name: name, animated: animated, url: nil)))
                rest = rest[rest.index(after: close)...]
                continue
            }
            guard isEmoji(first) else { return nil }
            items.append(.unicode(String(first)))
            rest = rest.dropFirst()
        }
        return items.isEmpty || items.count > 30 ? nil : items
    }
    private static func isEmoji(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && character.unicodeScalars.count > 1)
    }
}

/// Main-actor cache of inline custom-emoji images at fixed point sizes. Until an image is
/// loaded a transparent image of the same size stands in, so text never reflows.
@MainActor @Observable
final class EmojiStore {
    static let shared = EmojiStore()
    private(set) var revision = 0
    @ObservationIgnored private var images: [String: NSImage] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    @ObservationIgnored private var placeholders: [CGFloat: NSImage] = [:]
    @ObservationIgnored private var bumpScheduled = false

    func image(_ emoji: CustomEmoji, points: CGFloat) -> NSImage {
        guard let url = emoji.url else { return placeholder(points) }
        let key = "\(url.absoluteString)|\(points)"
        if let image = images[key] { return image }
        let request = MediaRequest(url: url, maxPixel: 96, animated: false)
        if let decoded = MediaPipeline.shared.cached(request) {
            let image = NSImage(cgImage: decoded.first, size: NSSize(width: points, height: points))
            images[key] = image
            return image
        }
        if loading.insert(key).inserted {
            Task {
                guard let decoded = await MediaPipeline.shared.image(request) else { return }
                images[key] = NSImage(cgImage: decoded.first, size: NSSize(width: points, height: points))
                scheduleBump()
            }
        }
        return placeholder(points)
    }
    private func placeholder(_ points: CGFloat) -> NSImage {
        if let image = placeholders[points] { return image }
        let image = NSImage(size: NSSize(width: points, height: points))
        placeholders[points] = image
        return image
    }
    /// One re-render per run-loop turn, however many emoji finished.
    private func scheduleBump() {
        guard !bumpScheduled else { return }
        bumpScheduled = true
        Task { @MainActor in
            bumpScheduled = false
            revision &+= 1
        }
    }
}

/// `RichText` as one SwiftUI `Text`, with custom emoji inline as images.
struct RichTextView: View {
    var text: RichText
    var size: CGFloat = MessageContentRenderer.bodySize
    var weight: Font.Weight = .regular
    var suffix: Text?
    var lineSpacing: CGFloat = 2

    var body: some View {
        let store = EmojiStore.shared
        _ = store.revision
        let emojiSize = (size * 1.45).rounded()
        var result = Text(text.parts[0])
        for (index, emoji) in text.emoji.enumerated() {
            let image = Text(Image(nsImage: store.image(emoji, points: emojiSize))).baselineOffset(-emojiSize * 0.22)
            result = Text("\(result)\(image)\(Text(text.parts[index + 1]))")
        }
        if let suffix { result = Text("\(result)\(suffix)") }
        return result
            .font(.system(size: size, weight: weight))
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .environment(\.openURL, ExternalURLRouter.shared.action(labels: text.linkLabels))
    }


}

/// Renders message blocks (shared by message content, embeds, forwards and components).
struct MarkdownBlocks: View {
    var blocks: [MessageBlock]
    var size: CGFloat = MessageContentRenderer.bodySize
    var lineSpacing: CGFloat = 2
    var suffix: Text?
    var dimmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let last = index == blocks.count - 1
                switch block {
                case .paragraph(let text):
                    RichTextView(text: text, size: size, suffix: last ? suffix : nil, lineSpacing: lineSpacing)
                        .foregroundStyle(dimmed ? .secondary : .primary)
                case .heading(let text, let level):
                    RichTextView(text: text, size: [0, 22, 19, 16.5][min(level, 3)], weight: .bold, suffix: last ? suffix : nil)
                        .padding(.top, 2)
                case .subtext(let text):
                    RichTextView(text: text, size: 12, suffix: last ? suffix : nil).foregroundStyle(.secondary)
                case .quote(let text):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.25)).frame(width: 3)
                        RichTextView(text: text, size: size, suffix: last ? suffix : nil, lineSpacing: lineSpacing)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                case .code(let language, let body):
                    CodeBlock(language: language, code: body)
                }
            }
        }
    }
}

struct CodeBlock: View {
    var language: String
    var code: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            Text(code)
                .font(.system(size: 12.5, design: .monospaced))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.primary.opacity(0.05)))
        .hairline(cornerRadius: 10)
    }
}
