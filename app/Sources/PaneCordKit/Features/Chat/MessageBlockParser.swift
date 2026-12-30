import Foundation

/// One block of a message before inline formatting is applied. Kept free of SwiftUI and of the
/// mention table, so the block rules can be tested on their own.
enum RawMessageBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case subtext(String)
    case quote(depth: Int, text: String)
    case code(language: String, body: String)
    case listItem(marker: String, depth: Int, text: String)
    /// Empty lines beside anything that is not a paragraph. Inside a paragraph they are part of its text.
    case blank(lines: Int)
}

/// Discord's block-level Markdown: fenced code, headings, `-#` subtext, quotes, and bullet and
/// ordered lists. Inline formatting is left to the caller, which receives the raw text of each
/// block.
///
/// The rules follow Discord rather than CommonMark: a list marker is only a marker at the start
/// of a line, nesting is two spaces per level, `>>>` quotes the rest of the message, and an
/// ordered marker keeps the number the author typed. Empty lines stay, except around the message.
enum MessageBlockParser {
    /// The deepest list or quote nesting the renderer indents for.
    static let maximumDepth = 5

    /// `continues` and `goesOn` say that another block of the same message stands before or after.
    static func parse(_ raw: String, continues: Bool = false, goesOn: Bool = false) -> [RawMessageBlock] {
        var result: [RawMessageBlock] = []
        let parts = raw.components(separatedBy: "```")
        for (index, part) in parts.enumerated() {
            if index % 2 == 1 {
                result.append(codeBlock(part))
            } else {
                result.append(contentsOf: textBlocks(part, afterBlock: index > 0 || continues, beforeBlock: index < parts.count - 1 || goesOn))
            }
        }
        if !continues, case .blank = result.first { result.removeFirst() }
        if !goesOn, case .blank = result.last { result.removeLast() }
        return result
    }

    /// A fence's first line names the language; the rest is the body, verbatim.
    private static func codeBlock(_ part: String) -> RawMessageBlock {
        var lines = part.components(separatedBy: "\n")
        let language = lines.count > 1 ? lines.removeFirst().trimmingCharacters(in: .whitespaces) : ""
        return .code(language: language, body: lines.joined(separator: "\n").trimmingCharacters(in: .newlines))
    }

    private static func textBlocks(_ part: String, afterBlock: Bool, beforeBlock: Bool) -> [RawMessageBlock] {
        var lines = part.components(separatedBy: "\n")
        // Beside a fence this is the rest of its own line, not an empty one.
        if afterBlock, lines.first?.isEmpty == true { lines.removeFirst() }
        if beforeBlock, lines.last?.isEmpty == true { lines.removeLast() }
        var result: [RawMessageBlock] = []
        var paragraph: [String] = []
        var quote: [String] = []
        var quoteDepth = 0
        var quoteRest = false

        func keepBlank(_ lines: some Sequence<String>) {
            let count = lines.prefix { $0.isEmpty }.reduce(0) { count, _ in count + 1 }
            if count > 0 { result.append(.blank(lines: count)) }
        }
        func flushParagraph() {
            let text = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
            keepBlank(paragraph)
            if !text.isEmpty {
                result.append(.paragraph(text))
                keepBlank(paragraph.reversed())
            }
            paragraph = []
        }
        func flushQuote() {
            if !quote.isEmpty { result.append(.quote(depth: quoteDepth, text: quote.joined(separator: "\n"))) }
            quote = []
            quoteDepth = 0
        }

        for line in lines {
            if quoteRest {
                quote.append(line)
                continue
            }
            // `>>>` quotes everything that follows, so it ends the paragraph and any quote.
            if line == ">>>" || line.hasPrefix(">>> ") {
                flushParagraph(); flushQuote()
                quoteRest = true
                quoteDepth = 1
                quote.append(String(line.dropFirst(min(4, line.count))))
                continue
            }
            if let (depth, text) = quoteLine(line) {
                flushParagraph()
                if !quote.isEmpty && depth != quoteDepth { flushQuote() }
                quoteDepth = depth
                quote.append(text)
                continue
            }
            flushQuote()
            if let (level, text) = heading(line) {
                flushParagraph()
                result.append(level == 0 ? .subtext(text) : .heading(level: level, text: text))
                continue
            }
            if let item = listItem(line) {
                flushParagraph()
                result.append(item)
                continue
            }
            paragraph.append(line)
        }
        flushParagraph(); flushQuote()
        return result
    }

    /// `>`, `> text`, `> > text` and `>>text` all quote; the depth is how many markers the line
    /// carries, capped at `maximumDepth`.
    private static func quoteLine(_ line: String) -> (Int, String)? {
        var depth = 0
        var rest = Substring(line)
        while rest.hasPrefix(">") {
            depth += 1
            rest = rest.dropFirst()
            if rest.hasPrefix(" ") { rest = rest.dropFirst() }
        }
        guard depth > 0 else { return nil }
        return (min(depth, maximumDepth), String(rest))
    }

    private static func heading(_ line: String) -> (Int, String)? {
        for (prefix, level) in [("### ", 3), ("## ", 2), ("# ", 1), ("-# ", 0)] where line.hasPrefix(prefix) {
            return (level, String(line.dropFirst(prefix.count)))
        }
        return nil
    }

    /// A bullet or an ordered marker at the start of a line, after indentation. An ordered
    /// marker is one to three digits, a period and a space, and keeps the number typed.
    private static func listItem(_ line: String) -> RawMessageBlock? {
        let indent = line.prefix { $0 == " " }.count
        let body = line.dropFirst(indent)
        let depth = min(indent / 2, maximumDepth)
        if body.hasPrefix("- ") || body.hasPrefix("* ") || body.hasPrefix("+ ") {
            return .listItem(marker: "•", depth: depth, text: String(body.dropFirst(2)))
        }
        let digits = body.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count) else { return nil }
        let rest = body.dropFirst(digits.count)
        guard rest.hasPrefix(". ") else { return nil }
        return .listItem(marker: String(digits) + ".", depth: depth, text: String(rest.dropFirst(2)))
    }
}
