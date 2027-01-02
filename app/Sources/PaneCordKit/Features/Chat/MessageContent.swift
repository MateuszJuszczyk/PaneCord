import SwiftUI

/// Shared by visible rows and their offscreen height measurer. Content is part of the
/// key so an edit never reveals new data using an older disclosure decision.
@MainActor @Observable
final class SpoilerRevealState {
    struct Key: Hashable {
        var message: MessagePresentationIdentity
        var content: AnyHashable
        var segment: Int
    }
    private(set) var revealed: Set<Key> = []
    var didReveal: (() -> Void)?
    /// Called with the message whose spoiler was revealed, so a list re-measures one row.
    var didRevealMessage: ((MessagePresentationIdentity) -> Void)?
    /// Shared by rows drawn without list actions (previews, tests), so no row allocates one.
    @MainActor static let fallback = SpoilerRevealState()
    func reveal(_ key: Key) {
        guard revealed.insert(key).inserted else { return }
        didReveal?()
        didRevealMessage?(key.message)
    }
    func retain(messages: Set<MessagePresentationIdentity>) {
        revealed = revealed.filter { messages.contains($0.message) }
    }
}

struct SpoilerContext {
    var state: SpoilerRevealState
    var message: MessagePresentationIdentity
    func key(_ content: AnyHashable, segment: Int = 0) -> SpoilerRevealState.Key {
        .init(message: message, content: content, segment: segment)
    }
}

private struct SpoilerContextKey: EnvironmentKey {
    static var defaultValue: SpoilerContext? { nil }
}

private struct OpenDiscordLinkKey: EnvironmentKey {
    static var defaultValue: (@MainActor (DeepLink) -> Void)? { nil }
}

private struct OpenMentionProfileKey: EnvironmentKey {
    static var defaultValue: (@MainActor (Snowflake, CGRect?) -> Void)? { nil }
}

extension EnvironmentValues {
    /// Follows a Discord link inside the app. Nil sends every link to the external router.
    var openDiscordLink: (@MainActor (DeepLink) -> Void)? {
        get { self[OpenDiscordLinkKey.self] }
        set { self[OpenDiscordLinkKey.self] = newValue }
    }

    /// Opens the card of a mentioned user. The rectangle is the mention in `.messageBody`.
    var openMentionProfile: (@MainActor (Snowflake, CGRect?) -> Void)? {
        get { self[OpenMentionProfileKey.self] }
        set { self[OpenMentionProfileKey.self] = newValue }
    }

    var spoilerContext: SpoilerContext? {
        get { self[SpoilerContextKey.self] }
        set { self[SpoilerContextKey.self] = newValue }
    }
}

/// Inline text with custom emoji slots: `parts.count == emoji.count + 1`, emoji[i] sits
/// between parts[i] and parts[i + 1]. Kept separate so emoji images can arrive later
/// without re-parsing markdown.
struct RichText: Hashable {
    var parts: [AttributedString]
    var emoji: [CustomEmoji]
    var segments: [RichTextSegment] = []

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

/// Parsed spans retain source data; only `presentation` is handed to the text view.
struct RichTextSegment: Hashable {
    var text: RichText
    var concealed: Bool
}

extension RichText {
    static let mentionScheme = "panecord-mention"

    /// Only destinations emitted for visible mention pills reach the profile action, or open a channel.
    func mentionedUser(at url: URL) -> Snowflake? { mention("user", at: url) }
    func mentionedChannel(at url: URL) -> Snowflake? { mention("channel", at: url) }
    func mentionedPage(at url: URL) -> GuildPage? {
        guard url.scheme == Self.mentionScheme, url.host == "page", linkLabels[url] != nil else { return nil }
        return GuildPage(rawValue: url.lastPathComponent)
    }

    private func mention(_ kind: String, at url: URL) -> Snowflake? {
        guard url.scheme == Self.mentionScheme, url.host == kind,
              let id = Snowflake(url.lastPathComponent), id > 0, linkLabels[url] != nil else { return nil }
        return id
    }

    static func revealURL(_ index: Int) -> URL { URL(string: "panecord-spoiler://reveal/\(index)")! }

    func presentation(revealed: Set<Int>) -> RichText {
        guard !segments.isEmpty else { return self }
        var result = RichText(parts: [AttributedString("")], emoji: [])
        for (index, segment) in segments.enumerated() {
            let visible: RichText
            if segment.concealed && !revealed.contains(index) {
                var placeholder = AttributedString("[\(LocalizedString.string("chat.media.revealSpoiler"))]")
                placeholder.link = Self.revealURL(index)
                visible = RichText(parts: [placeholder], emoji: [])
            } else {
                visible = segment.text
            }
            result.parts[result.parts.count - 1].append(visible.parts[0])
            result.parts.append(contentsOf: visible.parts.dropFirst())
            result.emoji.append(contentsOf: visible.emoji)
        }
        return result
    }
}

/// Spoiler delimiters cannot cross code spans, link destinations or autolinks.
/// An unmatched delimiter stays literal. Escaping follows backslash parity.
enum SpoilerParser {
    struct Span: Equatable { var text: String; var concealed: Bool }

    static func spans(_ source: String, concealUnclosed: Bool = false) -> [Span] {
        guard !source.isEmpty else { return [] }
        // Fast path: without any `||`, no spoiler delimiter can exist.
        guard source.contains("||") else { return [Span(text: source, concealed: false)] }
        let chars = Array(source)
        // Precompute backslash-escape parity in O(n) instead of O(n^2) backward walks.
        var isEscaped = [Bool](repeating: false, count: chars.count)
        var backslashes = 0
        for idx in chars.indices {
            isEscaped[idx] = (backslashes & 1) == 1
            if chars[idx] == "\\" { backslashes += 1 } else { backslashes = 0 }
        }
        @inline(__always) func matchesASCII(_ prefix: [Character], at start: Int) -> Bool {
            guard start + prefix.count <= chars.count else { return false }
            for offset in 0..<prefix.count where chars[start + offset] != prefix[offset] { return false }
            return true
        }
        let httpsPrefix: [Character] = ["h", "t", "t", "p", "s", ":", "/", "/"]
        let httpPrefix: [Character] = ["h", "t", "t", "p", ":", "/", "/"]
        var delimiters: [Int] = []
        var links: [Range<Int>] = []
        var i = 0
        while i < chars.count {
            if isEscaped[i] { i += 1; continue }
            if chars[i] == "`" {
                var end = i
                while end < chars.count && chars[end] == "`" { end += 1 }
                let count = end - i
                var cursor = end
                var close: Int?
                while cursor < chars.count {
                    if chars[cursor] == "`" {
                        var tail = cursor
                        while tail < chars.count && chars[tail] == "`" { tail += 1 }
                        if tail - cursor == count { close = tail; break }
                        cursor = tail
                    } else { cursor += 1 }
                }
                if let close { i = close; continue }
                i = end; continue
            }
            // Record whole links so a spoiler in the label conceals its destination
            // too. Destinations are syntax, never spoiler delimiter candidates.
            if chars[i] == "[" {
                var cursor = i + 1, depth = 1
                while cursor < chars.count && depth > 0 {
                    if !isEscaped[cursor] {
                        if chars[cursor] == "[" { depth += 1 }
                        if chars[cursor] == "]" { depth -= 1 }
                    }
                    cursor += 1
                }
                if depth == 0, cursor < chars.count, chars[cursor] == "(" {
                    cursor += 1; depth = 1
                    while cursor < chars.count && depth > 0 {
                        if !isEscaped[cursor] {
                            if chars[cursor] == "(" { depth += 1 }
                            if chars[cursor] == ")" { depth -= 1 }
                        }
                        cursor += 1
                    }
                    if depth == 0 { links.append(i..<cursor) }
                }
            }
            if chars[i] == "]", i + 1 < chars.count, chars[i + 1] == "(" {
                var cursor = i + 2, depth = 1
                while cursor < chars.count && depth > 0 {
                    if !isEscaped[cursor] {
                        if chars[cursor] == "(" { depth += 1 }
                        if chars[cursor] == ")" { depth -= 1 }
                    }
                    cursor += 1
                }
                if depth == 0 { i = cursor; continue }
            }
            // Bare URL bodies own their internal pipes. Trailing pipes may close
            // an enclosing spoiler and are left for the delimiter scanner.
            if chars[i] == "h", matchesASCII(httpsPrefix, at: i) || matchesASCII(httpPrefix, at: i) {
                var end = i
                while end < chars.count && !chars[end].isWhitespace && chars[end] != "<" && chars[end] != ">" { end += 1 }
                while end > i && chars[end - 1] == "|" { end -= 1 }
                i = max(i + 1, end); continue
            }
            if chars[i] == "<", let end = chars[(i + 1)...].firstIndex(of: ">") {
                i = end + 1; continue
            }
            if chars[i] == "|", i + 1 < chars.count, chars[i + 1] == "|" {
                delimiters.append(i); i += 2
            } else { i += 1 }
        }
        if concealUnclosed && delimiters.count % 2 == 1 { delimiters.append(chars.count) }
        var ranges: [Range<Int>] = []
        var removed: Set<Int> = []
        var pair = 0
        while pair + 1 < delimiters.count {
            let open = delimiters[pair], close = delimiters[pair + 1]
            if close == open + 2 { pair += 2; continue }
            removed.formUnion([open, open + 1])
            if close < chars.count { removed.formUnion([close, close + 1]) }
            var range = open..<min(chars.count, close + 2)
            for link in links where link.overlaps(range) {
                range = min(range.lowerBound, link.lowerBound)..<max(range.upperBound, link.upperBound)
            }
            if let last = ranges.last, last.overlaps(range) {
                ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else { ranges.append(range) }
            pair += 2
        }
        var spans: [Span] = [], start = 0
        for range in ranges {
            if range.lowerBound > start { spans.append(Span(text: String(chars[start..<range.lowerBound]), concealed: false)) }
            let body = range.filter { !removed.contains($0) }.map { chars[$0] }
            spans.append(Span(text: String(body), concealed: true))
            start = range.upperBound
        }
        if start < chars.count { spans.append(Span(text: String(chars[start...]), concealed: false)) }
        return spans
    }

    /// Discord does not project a source range for an auto-embed. If any source
    /// spoiler exists, keep previews behind their own explicit disclosure too.
    static func concealsPreviews(_ source: String) -> Bool {
        spans(source).contains { $0.concealed }
    }

    static func preview(_ source: String, mayBeTruncated: Bool = false) -> String {
        spans(source, concealUnclosed: mayBeTruncated).map { $0.concealed ? "[\(LocalizedString.string("composer.format.spoiler"))]" : $0.text }.joined()
    }
}

enum MessageBlock: Hashable {
    case paragraph(RichText)
    case heading(RichText, level: Int)
    case subtext(RichText)
    case quote(RichText, depth: Int)
    case code(language: String, body: String)
    case listItem(RichText, marker: String, depth: Int)
    case spoiler([MessageBlock])
    case blank(lines: Int)
}

extension [MessageBlock] {
    /// The empty lines above a block, for copying it together with the one before.
    func blankLines(above index: Int) -> String {
        guard index > 0, case .blank(let lines) = self[index - 1] else { return "" }
        return String(repeating: "\n", count: lines)
    }

    /// For each list item the longest marker beside its neighbours of the same depth, whose width all
    /// of them take. A list goes on over empty lines and deeper items.
    var listMarkers: [Int: String] {
        var markers: [Int: String] = [:]
        var open: [Int: [Int]] = [:]
        func close(from depth: Int) {
            for items in open.filter({ $0.key >= depth }).values {
                let longest = items.compactMap { markers[$0] }.max { $0.count < $1.count }
                for item in items { markers[item] = longest }
            }
            open = open.filter { $0.key < depth }
        }
        for (index, block) in enumerated() {
            switch block {
            case .listItem(_, let marker, let depth):
                close(from: depth + 1)
                markers[index] = marker
                open[depth, default: []].append(index)
            case .blank: break
            default: close(from: 0)
            }
        }
        close(from: 0)
        return markers
    }
}

/// Minimal Discord-markdown renderer. The real parser is planned in Rust (`pc-markdown`, D9);
/// this one handles code blocks, headings, `-#` subtext, quotes, inline markdown, links,
/// mentions (`<@id>`, `<@&id>`, `<#id>`), custom emoji and `<t:…>` timestamps.
/// Not main-actor bound: history pages are parsed in the background (`prewarm`) so the row
/// layout on the main thread finds the result cached. Only value types are produced; the
/// cache is guarded by `lock`.
enum MessageContentRenderer {
    /// Two generations: when the current one fills it becomes the previous one, so a full
    /// cache never drops every visible row's parse at once.
    nonisolated(unsafe) private static var cache: [CacheKey: [MessageBlock]] = [:]
    nonisolated(unsafe) private static var previousCache: [CacheKey: [MessageBlock]] = [:]
    private static let lock = NSLock()
    private static let generationLimit = 2_000
    private struct CacheKey: Hashable { let raw: String; let mentions: [MentionRef]; let emoji: [CustomEmoji]; let accent: AccentChoice; let language: String? }
    /// `NSDataDetector` is immutable after creation and safe to match from any thread.
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// Parses the bodies of a fetched page off the main thread, with the same key the row
    /// will use, so drawing the page does not parse Markdown on the main thread.
    static func prewarm(_ messages: [Message], accent: AccentChoice) {
        for message in messages where !message.usesComponentsV2 && !message.hideContent && !message.content.isEmpty
            && !hasRelativeTimestamp(message.content) && jumbo(message.content, emoji: message.customEmoji) == nil {
            _ = blocks(message.content, mentions: mentionTable(message), emoji: message.customEmoji, accent: accent)
        }
    }

    private static func cached(_ key: CacheKey) -> [MessageBlock]? {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[key] { return hit }
        guard let hit = previousCache[key] else { return nil }
        insert(key, hit)
        return hit
    }
    static let bodySize: CGFloat = 14.5

    /// Mention table for a message: resolved refs from the core plus mock `mentions` users.
    static func mentionTable(_ message: Message) -> [MentionRef] {
        var refs = message.mentionRefs
        for user in message.mentions where !refs.contains(where: { $0.kind == .user && $0.id == user.id }) {
            refs.append(MentionRef(kind: .user, id: user.id, name: user.displayName))
        }
        return refs
    }

    /// The text for a place that draws no formatting: names for the ids, no Markdown marks, and
    /// what a spoiler hides left out.
    static func plain(_ raw: String, mentions: [MentionRef], separator: String = " ") -> String {
        let hidden = "[\(LocalizedString.string("composer.format.spoiler"))]"
        func words(_ text: RichText) -> String {
            guard text.segments.isEmpty else {
                return text.segments.map { $0.concealed ? hidden : words($0.text) }.joined()
            }
            var result = ""
            for (index, part) in text.parts.enumerated() {
                result += String(part.characters)
                if index < text.emoji.count { result += ":\(text.emoji[index].name):" }
            }
            return result
        }
        func words(_ block: MessageBlock) -> String {
            switch block {
            case .paragraph(let text), .heading(let text, _), .subtext(let text), .quote(let text, _): words(text)
            case .listItem(let text, let marker, _): "\(marker) \(words(text))"
            case .code(_, let body): body
            case .spoiler: hidden
            case .blank: ""
            }
        }
        return blocks(raw, mentions: mentions, emoji: [], accent: .monochrome)
            .map(words).joined(separator: "\n")
            // The thin spaces that pad a pill.
            .replacing("\u{2009}", with: "")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: separator)
    }

    /// Maximum spoiler nesting the recursive parse will follow. Past this depth the
    /// inner text is parsed as ordinary blocks, so adversarial nesting cannot grow
    /// the call stack (or the block tree) without bound.
    static let maxSpoilerDepth = 8

    static func blocks(_ raw: String, mentions: [MentionRef], emoji: [CustomEmoji], accent: AccentChoice) -> [MessageBlock] {
        blocks(raw, mentions: mentions, emoji: emoji, accent: accent, spoilerDepth: 0)
    }

    static func blocks(_ raw: String, mentions: [MentionRef], emoji: [CustomEmoji], accent: AccentChoice, spoilerDepth: Int,
                       continues: Bool = false, goesOn: Bool = false) -> [MessageBlock] {
        let key = CacheKey(raw: raw, mentions: mentions, emoji: emoji, accent: accent, language: LocalizedString.override)
        // A relative timestamp is worded against the current time, so a cached parse would
        // keep the first rendering's wording forever. Such a body is re-parsed on each tick.
        // Depth-capped inner parses are not cached: their result depends on the depth.
        // A live body is never stored, so the lookup needs no timestamp scan first; only a
        // miss pays for it.
        if spoilerDepth == 0, let hit = cached(key) { return hit }
        let live = hasRelativeTimestamp(raw)
        let spans = SpoilerParser.spans(raw)
        if spoilerDepth < maxSpoilerDepth,
           spans.contains(where: { $0.concealed && ($0.text.contains("\n") || $0.text.contains("```")) }) {
            let result = spans.enumerated().flatMap { index, span -> [MessageBlock] in
                let inner = blocks(span.text, mentions: mentions, emoji: emoji, accent: accent, spoilerDepth: spoilerDepth + 1,
                                   continues: !span.concealed && index > 0, goesOn: !span.concealed && index < spans.count - 1)
                return span.concealed ? [.spoiler(inner)] : inner
            }
            if !live, spoilerDepth == 0 { store(key, result) }
            return result
        }
        var result: [MessageBlock] = []
        for block in MessageBlockParser.parse(raw, continues: continues, goesOn: goesOn) {
            switch block {
            case .paragraph(let text):
                result.append(.paragraph(rich(text, mentions, emoji, accent)))
            case .heading(let level, let text):
                result.append(.heading(rich(text, mentions, emoji, accent), level: level))
            case .subtext(let text):
                result.append(.subtext(rich(text, mentions, emoji, accent)))
            case .quote(let depth, let text):
                result.append(.quote(rich(text, mentions, emoji, accent), depth: depth))
            case .code(let language, let body):
                result.append(.code(language: language, body: body))
            case .listItem(let marker, let depth, let text):
                result.append(.listItem(rich(text, mentions, emoji, accent), marker: marker, depth: depth))
            case .blank(let lines):
                result.append(.blank(lines: lines))
            }
        }
        if !live, spoilerDepth == 0 { store(key, result) }
        return result
    }

    /// Drops every cached parse, for logout and memory pressure.
    static func clearCache() {
        lock.lock(); defer { lock.unlock() }
        cache = [:]
        previousCache = [:]
    }

    private static func store(_ key: CacheKey, _ blocks: [MessageBlock]) {
        lock.lock(); defer { lock.unlock() }
        insert(key, blocks)
    }

    /// Caller holds `lock`.
    private static func insert(_ key: CacheKey, _ blocks: [MessageBlock]) {
        if cache.count >= generationLimit {
            previousCache = cache
            cache = [:]
            cache.reserveCapacity(generationLimit)
        }
        cache[key] = blocks
    }

    /// True when the content carries a `<t:…:R>` token, whose text is worded against the
    /// current time. The row re-renders such a body on a timer so "in 2 hours" becomes
    /// "in 1 hour" without a reload.
    static func hasRelativeTimestamp(_ raw: String) -> Bool {
        var rest = Substring(raw)
        while let start = rest.range(of: "<t:") {
            guard let end = rest[start.upperBound...].firstIndex(of: ">") else { return false }
            let parts = rest[start.upperBound..<end].split(separator: ":", omittingEmptySubsequences: false)
            if parts.count >= 2, Int(parts[0]) != nil, parts[1] == "R" { return true }
            rest = rest[rest.index(after: end)...]
        }
        return false
    }

    private static let emojiMarker: Character = "\u{FFFC}"

    /// A literal run held out of the markdown source until the parse is done.
    private enum Substitution {
        /// An escaped character: substituted in place so it keeps the emphasis around it.
        case literal(String)
        /// A code span or mention pill: substituted wholesale, keeping only its own attributes.
        case attributed(AttributedString)
    }

    private static func sentinel(_ index: Int) -> String { "\u{E000}\(index)\u{E001}" }

    /// Discord escapes ASCII punctuation with a backslash; anything else keeps its backslash.
    /// Spelled out as ranges because Unicode classifies `` ` ``, `$`, `+`, `<`, `=`, `>`, `^`, `|`
    /// and `~` as symbols rather than punctuation.
    private static func isEscapable(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x21...0x2F, 0x3A...0x40, 0x5B...0x60, 0x7B...0x7E: return true
        default: return false
        }
    }

    /// Start of the closing run of exactly `ticks` backticks, or nil when the span is unclosed.
    private static func codeClose(_ text: Substring, ticks: Int) -> Substring.Index? {
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard text[cursor] == "`" else { cursor = text.index(after: cursor); continue }
            var end = cursor
            while end < text.endIndex, text[end] == "`" { end = text.index(after: end) }
            if text.distance(from: cursor, to: end) == ticks { return cursor }
            cursor = end
        }
        return nil
    }

    /// Inline code is literal: no markdown, token or emoji substitution applies inside it.
    /// `.code` is the inline presentation intent SwiftUI draws with a monospaced font, so the
    /// span also scales with the surrounding heading, quote or embed size.
    private static func codeSpan(_ body: Substring) -> AttributedString {
        var text = body
        if text.count >= 2, text.first == " ", text.last == " ", text.contains(where: { !$0.isWhitespace }) {
            text = text.dropFirst().dropLast()
        }
        var result = AttributedString(String(text))
        result.inlinePresentationIntent = .code
        return result
    }

    /// Inline markdown with tokens swapped for sentinels before parsing, so names containing
    /// markdown characters are never interpreted.
    static func rich(_ raw: String, _ mentions: [MentionRef], _ emojiTable: [CustomEmoji], _ accent: AccentChoice,
                     concealUnclosed: Bool = false) -> RichText {
        let spans = SpoilerParser.spans(raw, concealUnclosed: concealUnclosed)
        if spans.contains(where: \.concealed) {
            return RichText(parts: [AttributedString("")], emoji: [], segments: spans.map {
                RichTextSegment(text: richPlain($0.text, mentions, emojiTable, accent), concealed: $0.concealed)
            })
        }
        return richPlain(raw, mentions, emojiTable, accent)
    }

    /// True when `raw` could contain a link/URL that `NSDataDetector` would match:
    /// either `://` / `scheme:non-space-letter`, or `alnum.alpha` (domain/TLD).
    /// Ordinary prose periods (`"Done. Next"`) and times (`"12:30"`) return false.
    static func mightContainLink(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        let count = bytes.count
        @inline(__always) func isAlnum(_ b: UInt8) -> Bool {
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        }
        @inline(__always) func isAlpha(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        }
        for i in 0..<count {
            let b = bytes[i]
            if b == 0x2E { // '.'
                if i > 0, i + 1 < count, isAlnum(bytes[i - 1]), isAlpha(bytes[i + 1]) {
                    return true
                }
            } else if b == 0x3A { // ':'
                if i + 2 < count, bytes[i + 1] == 0x2F, bytes[i + 2] == 0x2F { // '://'
                    return true
                }
                if i > 0, i + 1 < count, isAlpha(bytes[i - 1]), isAlpha(bytes[i + 1]) { // e.g. mailto:a@b
                    return true
                }
            }
        }
        return false
    }

    /// True when `raw` has no markdown syntax, HTML entities, tokens, escapes, link candidates,
    /// or emoji/sentinel markers, so CommonMark and NSDataDetector are guaranteed no-ops.
    static func isPlainInlineText(_ raw: String) -> Bool {
        var sawDotOrColon = false
        for byte in raw.utf8 {
            switch byte {
            case 0x26, // &
                 0x2A, // *
                 0x3C, // <
                 0x3E, // >
                 0x40, // @
                 0x5B, // [
                 0x5C, // \
                 0x5D, // ]
                 0x5F, // _
                 0x60, // `
                 0x7E, // ~
                 0xEE, 0xEF: // U+E000..U+FFFF (sentinels / U+FFFC)
                return false
            case 0x2E, 0x3A:
                sawDotOrColon = true
            default:
                continue
            }
        }
        return !sawDotOrColon || !mightContainLink(raw)
    }

    private static func richPlain(_ raw: String, _ mentions: [MentionRef], _ emojiTable: [CustomEmoji], _ accent: AccentChoice, depth: Int = 0) -> RichText {
        if isPlainInlineText(raw) {
            return RichText(parts: [AttributedString(raw)], emoji: [])
        }
        var source = ""
        source.reserveCapacity(raw.utf8.count)
        var substitutions: [Substitution] = []
        var emoji: [CustomEmoji] = []
        // Discord does not emphasise inside a word, so those delimiter runs are escaped before
        // the scan and the escape path below turns them into literals.
        var rest = Substring(DiscordInlineMarkdown.escapeLiteralDelimiters(raw))
        while !rest.isEmpty {
            // Escapes and code spans never reach the markdown parser, so no emphasis, link,
            // mention or emoji rule can fire inside them.
            if rest.first == "\\", let escaped = rest.dropFirst().first, isEscapable(escaped) {
                source += sentinel(substitutions.count)
                substitutions.append(.literal(String(escaped)))
                rest = rest.dropFirst(2)
                continue
            }
            if rest.first == "`" {
                let ticks = rest.prefix { $0 == "`" }.count
                let after = rest.index(rest.startIndex, offsetBy: ticks)
                if let close = codeClose(rest[after...], ticks: ticks) {
                    source += sentinel(substitutions.count)
                    substitutions.append(.attributed(codeSpan(rest[after..<close])))
                    rest = rest[close...].dropFirst(ticks)
                    continue
                }
                // An unclosed span stays literal, backticks included.
                source += sentinel(substitutions.count)
                substitutions.append(.literal(String(repeating: "`", count: ticks)))
                rest = rest[after...]
                continue
            }
            // `~~strike~~`, `__underline__` and `___bold underline___` are intercepted before
            // the CommonMark parse, which has no strikethrough and reads `__` as bold.
            if let delimiter = rest.first, delimiter == "~" || delimiter == "_" {
                let run = rest.prefix { $0 == delimiter }.count
                if DiscordInlineMarkdown.opensDecoration(delimiter, count: run) {
                    let after = rest.index(rest.startIndex, offsetBy: run)
                    if let close = DiscordInlineMarkdown.decorationClose(rest[after...], delimiter: delimiter, count: run) {
                        let inner = String(rest[after..<close])
                        source += sentinel(substitutions.count)
                        substitutions.append(.attributed(decorated(inner, delimiter: delimiter, count: run, mentions, emojiTable, accent, depth: depth)))
                        rest = rest[close...].dropFirst(run)
                        continue
                    }
                }
            }
            if rest.first != "<" {
                // Copy a full run of ordinary characters in one slice instead of char-by-char.
                let nextSpecial = rest.dropFirst().firstIndex {
                    $0 == "\\" || $0 == "`" || $0 == "~" || $0 == "_" || $0 == "<"
                } ?? rest.endIndex
                source.append(contentsOf: rest[..<nextSpecial])
                rest = rest[nextSpecial...]
                continue
            }
            guard let close = rest.prefix(101).firstIndex(of: ">") else {
                source.append(rest.removeFirst()); continue
            }
            let inner = String(rest[rest.index(after: rest.startIndex)..<close])
            if let token = Token(inner) {
                switch token {
                case .emoji(let name, let id, let animated):
                    emoji.append(emojiTable.first { $0.id == id } ?? CustomEmoji(id: id, name: name, animated: animated, url: nil))
                    source.append(emojiMarker)
                case .timestamp(let seconds, let style):
                    source += timestampText(seconds, style)
                default:
                    source += sentinel(substitutions.count)
                    substitutions.append(.attributed(pill(token, mentions, accent)))
                }
            } else {
                source += "<" + inner + ">"
            }
            rest = rest[rest.index(after: close)...]
        }

        var attributed = (try? AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(source)
        let plain = String(attributed.characters)
        if let detector, mightContainLink(plain) {
            for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
                guard let url = match.url, let range = Range(match.range, in: plain),
                      let lower = AttributedString.Index(range.lowerBound, within: attributed),
                      let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
                // Do not overwrite a markdown destination with a detector match in its label.
                guard !attributed[lower..<upper].runs.contains(where: { $0.link != nil || ($0.inlinePresentationIntent?.contains(.code) ?? false) }) else { continue }
                attributed[lower..<upper].link = url
            }
        }
        for run in attributed.runs where run.link != nil {
            if run.link?.scheme?.lowercased() == RichText.mentionScheme {
                attributed[run.range].link = nil
            } else {
                attributed[run.range].foregroundColor = accent.color
                if accent == .monochrome {
                    attributed[run.range].underlineStyle = .single
                }
            }
        }
        if !substitutions.isEmpty {
            for (index, substitution) in substitutions.enumerated() {
                guard let range = attributed.range(of: sentinel(index)) else { continue }
                switch substitution {
                case .attributed(let replacement): attributed.replaceSubrange(range, with: replacement)
                // In place, so an escaped character keeps the emphasis around it.
                case .literal(let text): attributed.characters.replaceSubrange(range, with: text)
                }
            }
        }
        if emoji.isEmpty {
            return RichText(parts: [attributed], emoji: [])
        }
        // Split at emoji markers.
        var parts: [AttributedString] = []
        parts.reserveCapacity(emoji.count + 1)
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

    /// The body of a `~~` or `__` span, parsed as inline markdown and then decorated. The
    /// inner text is parsed recursively so emphasis, links and code inside the span still
    /// apply. Inline emoji inside the span are flattened to their `:name:` text, because the
    /// parts are joined into one run; nesting is capped so a pathological message cannot
    /// recurse deeply.
    private static func decorated(_ inner: String, delimiter: Character, count: Int, _ mentions: [MentionRef], _ emojiTable: [CustomEmoji], _ accent: AccentChoice, depth: Int) -> AttributedString {
        guard depth < 4 else { return AttributedString(inner) }
        let parsed = richPlain(inner, mentions, emojiTable, accent, depth: depth + 1)
        var result = AttributedString()
        if parsed.parts.count == parsed.emoji.count + 1 {
            // The parts are split at the emoji markers, so interleaving the names puts each
            // emoji back where it was instead of dropping it.
            for (index, part) in parsed.parts.enumerated() {
                result.append(part)
                if index < parsed.emoji.count {
                    result.append(AttributedString(":\(parsed.emoji[index].name):"))
                }
            }
        } else {
            for part in parsed.parts { result.append(part) }
        }
        if delimiter == "~" {
            result.strikethroughStyle = .single
        } else {
            result.underlineStyle = .single
            // Discord reads `___text___` as bold and underlined; `__text__` is only underlined.
            if count == 3 { result.inlinePresentationIntent = .stronglyEmphasized }
        }
        return result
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
        case .command(let name): text = "/" + name
        case .page(let page): text = page.title
        case .emoji, .timestamp: text = ""
        }
        var result = AttributedString("\u{2009}\(text)\u{2009}")
        result.foregroundColor = color
        switch token {
        case .user(let id) where id > 0: result.link = URL(string: "\(RichText.mentionScheme)://user/\(id)")
        case .channel(let id) where id > 0: result.link = URL(string: "\(RichText.mentionScheme)://channel/\(id)")
        case .page(let page) where page.opens: result.link = URL(string: "\(RichText.mentionScheme)://page/\(page.rawValue)")
        default: break
        }
        result.backgroundColor = color.opacity(0.16)
        // No explicit font: the pill follows the surrounding text, imported fonts and scale included.
        result.inlinePresentationIntent = .stronglyEmphasized
        return result
    }

    private static func timestampText(_ seconds: Int, _ style: String) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(seconds))
        switch style {
        case "t": return date.localized(date: .omitted, time: .shortened)
        case "T": return date.localized(date: .omitted, time: .standard)
        case "d": return date.localized(date: .numeric, time: .omitted)
        case "D": return date.localized(date: .long, time: .omitted)
        case "F": return date.localized(date: .complete, time: .shortened)
        case "R": return date.localizedRelative()
        default: return date.localized(date: .long, time: .shortened)
        }
    }

    enum Token {
        case user(Snowflake), role(Snowflake), channel(Snowflake), emoji(String, Snowflake, Bool), timestamp(Int, String), command(String), page(GuildPage)
        init?(_ inner: String) {
            if inner.hasPrefix("@&"), let id = Snowflake(inner.dropFirst(2)) { self = .role(id) }
            else if inner.hasPrefix("@!"), let id = Snowflake(inner.dropFirst(2)) { self = .user(id) }
            else if inner.hasPrefix("@"), let id = Snowflake(inner.dropFirst()) { self = .user(id) }
            else if inner.hasPrefix("#"), let id = Snowflake(inner.dropFirst()) { self = .channel(id) }
            else if inner.hasPrefix("/") {
                // `</name sub:id>`. The delimiters inside a word were escaped before.
                guard let colon = inner.lastIndex(of: ":"), Snowflake(inner[inner.index(after: colon)...]) != nil else { return nil }
                let name = inner[..<colon].dropFirst().replacing("\\", with: "")
                guard !name.isEmpty else { return nil }
                self = .command(String(name))
            } else if inner.hasPrefix("id:") {
                // A role can follow: `<id:linked-roles:role>`.
                let name = inner.split(separator: ":").dropFirst().first.map(String.init) ?? ""
                guard let page = name == "home" ? .guide : GuildPage(rawValue: name) else { return nil }
                self = .page(page)
            } else if inner.hasPrefix("t:") {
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
    struct Loaded {
        let image: NSImage
        let cost: Int
    }
    private struct Entry { let value: Loaded; var access: UInt64 }
    private struct Load { let id: UUID; let task: Task<Void, Never>; let order: UInt64 }
    private(set) var revision = 0
    @ObservationIgnored private var images: [String: Entry] = [:]
    @ObservationIgnored private var tasks: [String: Load] = [:]
    @ObservationIgnored private var placeholders: [CGFloat: NSImage] = [:]
    @ObservationIgnored private var bumpScheduled = false
    @ObservationIgnored private var clock: UInt64 = 0
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private let countLimit: Int
    @ObservationIgnored private let costLimit: Int
    @ObservationIgnored private let pendingLimit: Int
    @ObservationIgnored private let session: () -> UUID?
    @ObservationIgnored private let isCurrent: (UUID?) -> Bool
    @ObservationIgnored private let cached: (MediaRequest, CGFloat) -> Loaded?
    @ObservationIgnored private let loader: (MediaRequest, CGFloat) async -> Loaded?

    var cachedCount: Int { images.count }
    /// Kept in step with `images`, so eviction never re-sums the whole cache.
    @ObservationIgnored private(set) var cachedCost = 0
    var pendingCount: Int { tasks.count }

    init(countLimit: Int = 256, costLimit: Int = 8 << 20, pendingLimit: Int = 32,
         session: @escaping () -> UUID? = { MediaPipeline.shared.sessionID },
         isCurrent: @escaping (UUID?) -> Bool = { MediaPipeline.shared.isCurrent($0) },
         cached: @escaping (MediaRequest, CGFloat) -> Loaded? = { request, points in
             guard let decoded = MediaPipeline.shared.cached(request) else { return nil }
             return Loaded(image: NSImage(cgImage: decoded.first, size: NSSize(width: points, height: points)),
                           cost: decoded.first.bytesPerRow * decoded.first.height)
         },
         loader: @escaping (MediaRequest, CGFloat) async -> Loaded? = { request, points in
             guard let decoded = await MediaPipeline.shared.image(request) else { return nil }
             return Loaded(image: NSImage(cgImage: decoded.first, size: NSSize(width: points, height: points)),
                           cost: decoded.first.bytesPerRow * decoded.first.height)
         }) {
        self.countLimit = max(0, countLimit)
        self.costLimit = max(0, costLimit)
        self.pendingLimit = max(0, pendingLimit)
        self.session = session
        self.isCurrent = isCurrent
        self.cached = cached
        self.loader = loader
        owner = session()
    }

    deinit { for load in tasks.values { load.task.cancel() } }

    /// Available for lifecycle integration; also called lazily on generation changes.
    func clear() {
        tasks.values.forEach { $0.task.cancel() }
        tasks.removeAll()
        images.removeAll()
        cachedCost = 0
        placeholders.removeAll()
        owner = session()
    }

    func image(_ emoji: CustomEmoji, points: CGFloat) -> NSImage {
        if owner != session() { clear() }
        guard let url = emoji.url else { return placeholder(points) }
        let generation = owner
        // Local fixture media intentionally works without a validated account.
        let mock = url.scheme == MediaPipeline.mockScheme
        guard mock || isCurrent(generation) else { clear(); return placeholder(points) }
        let key = Self.cacheKey(url, points: points)
        clock &+= 1
        if var entry = images[key] {
            entry.access = clock
            images[key] = entry
            return entry.value.image
        }
        let request = MediaRequest(url: url, maxPixel: 96, animated: false)
        if let hit = cached(request, points), session() == generation, mock || isCurrent(generation) {
            insert(hit, key: key)
            return hit.image
        }
        if tasks[key] == nil {
            // Bound consumers too; dropping the oldest request releases its pipeline consumer.
            if tasks.count >= pendingLimit, let oldest = tasks.min(by: { $0.value.order < $1.value.order })?.key {
                tasks.removeValue(forKey: oldest)?.task.cancel()
            }
            guard pendingLimit > 0 else { return placeholder(points) }
            let id = UUID()
            let loader = loader
            let task = Task { [weak self] in
                let result = await loader(request, points)
                guard let self, self.tasks[key]?.id == id else { return }
                defer { self.tasks.removeValue(forKey: key) }
                guard !Task.isCancelled, self.session() == generation,
                      mock || self.isCurrent(generation), let result else { return }
                self.insert(result, key: key)
                self.scheduleBump()
            }
            tasks[key] = Load(id: id, task: task, order: clock)
        }
        return placeholder(points)
    }

    /// Keyed like the media pipeline: a re-signed URL is the same emoji.
    static func cacheKey(_ url: URL, points: CGFloat) -> String {
        "\(MediaPipeline.cacheIdentity(url))|\(points)"
    }

    /// Drops every loaded emoji image and pending load, for logout and memory pressure.
    func clearCache() { clear() }

    /// Halves the cache, oldest first, for an app going to the background.
    func trim() {
        let keep = images.count / 2
        let ordered = images.sorted { $0.value.access > $1.value.access }
        for (key, _) in ordered.dropFirst(keep) { remove(key) }
        placeholders.removeAll()
    }

    private func remove(_ key: String) {
        if let old = images.removeValue(forKey: key) { cachedCost -= old.value.cost }
    }

    private func insert(_ value: Loaded, key: String) {
        guard countLimit > 0, value.cost >= 0, value.cost <= costLimit else { return }
        remove(key)
        while images.count >= countLimit || cachedCost > costLimit - value.cost {
            guard let oldest = images.min(by: { $0.value.access < $1.value.access })?.key else { break }
            remove(oldest)
        }
        clock &+= 1
        images[key] = Entry(value: value, access: clock)
        cachedCost += value.cost
    }

    /// An empty image that keeps an emoji's room in a text.
    func placeholder(_ points: CGFloat) -> NSImage {
        if let image = placeholders[points] { return image }
        let image = NSImage(size: NSSize(width: points, height: points))
        if placeholders.count >= 16 { placeholders.removeAll() }
        placeholders[points] = image
        return image
    }
    /// One re-render per run-loop turn, however many emoji finished.
    private func scheduleBump() {
        guard !bumpScheduled else { return }
        bumpScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.bumpScheduled = false
            self.revision &+= 1
        }
    }
}

/// `RichText` as one SwiftUI `Text`, with custom emoji inline as images.
struct RichTextView: View {
    @Environment(\.openMentionProfile) private var openMentionProfile
    @Environment(\.openDiscordLink) private var openDiscordLink
    @Environment(\.spoilerContext) private var spoilerContext
    @State private var localRevealed: Set<Int> = []
    @Environment(\.animatesInlineEmoji) private var animatesEmoji
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the moving emoji go, by their place among the text's emoji. A `Text` can only draw
    /// stills, so they are laid over it, and the still shows until their place is known.
    @State private var movingEmoji: [Int: CGRect] = [:]
    @Environment(\.selectsAcrossMessages) private var inList

    /// In the message list the view behind the text draws the background of mentions, which can
    /// round its corners and keep to the height of the letters.
    private func drawn(_ part: AttributedString) -> Text {
        guard inList else { return Text(part) }
        var part = part
        part.swiftUI.backgroundColor = nil
        return Text(part)
    }

    private var revealed: Set<Int> {
        guard let context = spoilerContext else { return localRevealed }
        return Set(text.segments.indices.filter { context.state.revealed.contains(context.key(text, segment: $0)) })
    }
    var text: RichText
    var size: CGFloat = MessageContentRenderer.bodySize
    var weight: Font.Weight = .regular
    var suffix: Text?
    /// What stands before the text in a list, for copying.
    var marker = ""
    var lineSpacing: CGFloat = 2

    var body: some View {
        let text = text.presentation(revealed: revealed)
        let store = EmojiStore.shared
        // Only rows that draw custom emoji depend on the store; reading its revision in every
        // row would redraw the whole list each time any emoji finished loading.
        if !text.emoji.isEmpty { _ = store.revision }
        let type = Typography.shared.style
        let emojiSize = (size * 1.45 * type.scale).rounded()
        let moves = animatesEmoji && !reduceMotion && text.emoji.contains { $0.animated && $0.url != nil }
        var result = drawn(text.parts[0])
        for (index, emoji) in text.emoji.enumerated() {
            let isLaidOver = moves && movingEmoji[index] != nil
            let image = Text(Image(nsImage: isLaidOver ? store.placeholder(emojiSize) : store.image(emoji, points: emojiSize)))
                .baselineOffset(-emojiSize * 0.22)
            result = Text("\(result)\(image)\(drawn(text.parts[index + 1]))")
        }
        if let suffix { result = Text("\(result)\(suffix)") }
        return result
            .font(type.text(size: size, weight: weight))
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(Text.LayoutKey.self) { texts in
                if moves, let drawn = texts.first {
                    GeometryReader { geometry in
                        MovingEmoji(emoji: text.emoji, places: movingEmoji, still: { store.image($0, points: emojiSize) })
                            .onChange(of: drawn.layout, initial: true) {
                                movingEmoji = MovingEmoji.places(of: text, layout: drawn.layout, origin: geometry[drawn.origin])
                            }
                    }
                }
            }
            .modifier(SelectableText(source: .rich(text, marker: marker), openLink: { open($0, in: text, at: $1) },
                                     hasPills: inList && text.parts.contains { $0.runs.contains { $0.swiftUI.backgroundColor != nil } }))
            .environment(\.openURL, OpenURLAction { url in
                open(url, in: text)
                return .handled
            })
            .onChange(of: self.text) { localRevealed = [] }
    }

    /// Follows a link of the drawn text.
    private func open(_ url: URL, in text: RichText, at place: CGRect? = nil) {
        if let index = self.text.segments.indices.first(where: { RichText.revealURL($0) == url }),
           self.text.segments[index].concealed {
            if let context = spoilerContext { context.state.reveal(context.key(self.text, segment: index)) }
            else { localRevealed.insert(index) }
        } else if let id = text.mentionedUser(at: url) {
            openMentionProfile?(id, place)
        } else if let id = text.mentionedChannel(at: url) {
            openDiscordLink?(.mentionedChannel(id))
        } else if let page = text.mentionedPage(at: url) {
            openDiscordLink?(.guildPage(page))
        } else {
            ExternalURLRouter.shared.open(url, labels: text.linkLabels[url] ?? [], inApp: openDiscordLink)
        }
    }
}

/// The animated custom emoji of a text, over the places the text keeps free for them.
private struct MovingEmoji: View {
    var emoji: [CustomEmoji]
    var places: [Int: CGRect]
    /// Shown until the moving picture has loaded, or for good when it cannot.
    var still: (CustomEmoji) -> NSImage

    static func places(of text: RichText, layout: Text.Layout, origin: CGPoint) -> [Int: CGRect] {
        let content = SelectableContent(text)
        guard let geometry = TextGeometry(layout, text: content.text, origin: origin) else { return [:] }
        var places: [Int: CGRect] = [:]
        for (index, offset) in content.emoji.keys.sorted().enumerated() where text.emoji[index].animated && text.emoji[index].url != nil {
            places[index] = geometry.rect(of: offset)
        }
        return places
    }

    var body: some View {
        ForEach(places.keys.filter(emoji.indices.contains).sorted(), id: \.self) { index in
            if let place = places[index], let url = emoji[index].url {
                RemoteImage(request: MediaRequest(url: url, maxPixel: 96, animated: true), fill: false, placeholder: .clear, still: still(emoji[index]))
                    .frame(width: place.width, height: place.height)
                    .offset(x: place.minX, y: place.minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct AnimatesInlineEmojiKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Whether animated custom emoji inside a text move, which is the account's own setting.
    var animatesInlineEmoji: Bool {
        get { self[AnimatesInlineEmojiKey.self] }
        set { self[AnimatesInlineEmojiKey.self] = newValue }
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
        let listMarkers = blocks.listMarkers
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                let last = index == blocks.count - 1
                let above = blocks.blankLines(above: index)
                switch block {
                case .paragraph(let text):
                    RichTextView(text: text, size: size, suffix: last ? suffix : nil, marker: above, lineSpacing: lineSpacing)
                        .id(text)
                        .foregroundStyle(dimmed ? .secondary : .primary)
                case .heading(let text, let level):
                    RichTextView(text: text, size: [0, 22, 19, 16.5][min(level, 3)], weight: .bold, suffix: last ? suffix : nil, marker: above)
                        .id(text)
                        .padding(.top, 2)
                case .subtext(let text):
                    RichTextView(text: text, size: 12, suffix: last ? suffix : nil, marker: above).id(text).foregroundStyle(.secondary)
                case .quote(let text, let depth):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(.primary.opacity(0.25)).frame(width: 3)
                        RichTextView(text: text, size: size, suffix: last ? suffix : nil, marker: above, lineSpacing: lineSpacing).id(text)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, CGFloat(depth - 1) * 12)
                case .listItem(let text, let marker, let depth):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Digits of one width, so that the longest number is also the widest.
                        Text(listMarkers[index] ?? marker).hidden()
                            .frame(minWidth: 14)
                            .overlay(alignment: .trailing) { Text(marker).foregroundStyle(dimmed ? .secondary : .primary) }
                            .font(Typography.shared.style.text(size: size))
                            .monospacedDigit()
                        RichTextView(text: text, size: size, suffix: last ? suffix : nil,
                                     marker: above + SelectableContent.marker(marker, depth: depth), lineSpacing: lineSpacing)
                            .id(text)
                            .foregroundStyle(dimmed ? .secondary : .primary)
                    }
                    .padding(.leading, CGFloat(depth) * 14)
                    .fixedSize(horizontal: false, vertical: true)
                case .code(let language, let body):
                    CodeBlock(language: language, code: body, marker: above)
                case .blank(let lines):
                    // As tall as inside a paragraph, where the lines have their own spacing and not the stack's.
                    Text(String(repeating: "\n", count: lines - 1) + " ")
                        .font(Typography.shared.style.text(size: size))
                        .lineSpacing(lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, lineSpacing - 4)
                        .accessibilityHidden(true)
                case .spoiler(let concealed):
                    SpoilerCover(isSpoiler: true, cornerRadius: MediaMetrics.radius, identity: block) {
                        // Type erasure breaks the recursive View type.
                        AnyView(MarkdownBlocks(blocks: concealed, size: size, lineSpacing: lineSpacing,
                                               suffix: last ? suffix : nil, dimmed: dimmed))
                    }
                }
            }
        }
    }
}

struct CodeBlock: View {
    var language: String
    var code: String
    var marker = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language.uppercased())
                    .font(.system(size: 9.5, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            Text(SyntaxHighlighter.attributed(code, language: language))
                .font(Typography.shared.style.code(size: 12.5))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(SelectableText(source: .code(code, marker: marker)))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
        }
        .frame(maxWidth: 620, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Typography.shared.style.cornerRadius(10), style: .continuous)
            .fill(.primary.opacity(0.05)))
        .hairline(cornerRadius: Typography.shared.style.cornerRadius(10))
    }
}

/// One place for the chat's render caches, so lifecycle code (logout, app hide, memory
/// pressure) can drop them without knowing each one.
@MainActor
enum ChatRenderCaches {
    /// Everything account-specific or rebuildable: for logout.
    static func clearAll() {
        MessageContentRenderer.clearCache()
        MessageAnnouncement.clearCaches()
        SyntaxHighlighter.clearCache()
        EmojiStore.shared.clearCache()
        RowTimeFormat.clear()
        MessageListController.clearSavedHeights()
        SpoilerRevealState.fallback.retain(messages: [])
    }

    /// The words of the old language: dates and what VoiceOver reads. Parsed messages and row
    /// heights carry the language in their key.
    static func languageChanged() {
        MessageAnnouncement.clearCaches()
        RowTimeFormat.clear()
    }

    /// For app hide and memory pressure: the parse, highlight, announcement and height
    /// caches go; the emoji images are halved rather than dropped so return paints fast.
    static func trimForBackground() {
        MessageContentRenderer.clearCache()
        MessageAnnouncement.clearCaches()
        SyntaxHighlighter.clearCache()
        EmojiStore.shared.trim()
        RowTimeFormat.clear()
        MessageListController.clearSavedHeights()
    }

    private static var pressureSource: DispatchSourceMemoryPressure?

    /// Trims on a warning and clears on a critical memory-pressure event. Idempotent.
    static func installMemoryPressureHandler() {
        guard pressureSource == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated {
                if source.data.contains(.critical) { clearAll() } else { trimForBackground() }
            }
        }
        source.resume()
        pressureSource = source
    }
}
