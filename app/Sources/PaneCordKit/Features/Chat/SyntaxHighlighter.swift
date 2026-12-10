import AppKit
import SwiftUI

/// A small, bounded, dependency-free tokenizer for fenced code blocks. It is a lexical pass, not
/// a parser: comments, strings, numbers, keywords and a few language-specific extras. The spans it
/// returns always concatenate back to the exact input, so highlighting can never alter the text.
enum SyntaxHighlighter {
    enum Kind: Hashable, Sendable { case plain, keyword, string, comment, number, type, meta, added, removed }

    struct Span: Equatable, Sendable {
        var kind: Kind
        var text: String
    }

    /// Longer code is shown plain: a huge paste must not stall the main thread.
    static let maximumCharacters = 20_000

    static func spans(_ code: String, language: String) -> [Span] {
        guard !code.isEmpty else { return [] }
        guard code.count <= maximumCharacters, let lang = Language.named(language) else { return [Span(kind: .plain, text: code)] }
        switch lang.mode {
        case .diff: return diff(code)
        case .markup: return markup(code)
        case .code: return scan(Array(code), lang)
        }
    }

    // MARK: Languages

    struct Language {
        enum Mode { case code, diff, markup }
        var mode = Mode.code
        var keywords: Set<String> = []
        var caseInsensitive = false
        var lineComments: [String] = []
        var blockComment: (open: String, close: String)?
        var quotes: [Character] = ["\"", "'"]
        var tripleQuotes = false
        var lifetimes = false
        var capitalizedTypes = true
        var attributes = false
        var variables = false
        var dollarIdentifiers = false
        var dashIdentifiers = false
        var keys = false
        var hashColors = false

        static func named(_ raw: String) -> Language? {
            let name = raw.lowercased().split(whereSeparator: { $0 == " " || $0 == "{" }).first.map(String.init) ?? ""
            switch name {
            case "swift": return swift
            case "rust", "rs": return rust
            case "js", "javascript", "jsx", "mjs", "cjs", "ts", "typescript", "tsx": return script
            case "py", "python", "python3": return python
            case "json", "jsonc", "json5": return json
            case "sh", "bash", "zsh", "shell", "console": return shell
            case "c", "h", "cpp", "c++", "cc", "cxx", "hpp", "objc", "cs", "csharp": return cLike
            case "go", "golang": return go
            case "java": return java
            case "kt", "kotlin", "kts": return kotlin
            case "css", "scss", "less": return css
            case "html", "xml", "svg", "xhtml": return Language(mode: .markup)
            case "sql": return sql
            case "yml", "yaml": return yaml
            case "diff", "patch": return Language(mode: .diff)
            default: return nil
            }
        }

        private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }

        static let swift = Language(
            keywords: words("actor as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in indirect init inout internal is let nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias var weak where while"),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\""], tripleQuotes: true, attributes: true)
        static let rust = Language(
            keywords: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while"),
            lineComments: ["//"], blockComment: ("/*", "*/"), lifetimes: true)
        static let script = Language(
            keywords: words("abstract async await break case catch class const continue debugger default delete do else enum export extends false finally for from function get if implements import in instanceof interface let new null of private protected public readonly return set static super switch this throw true try type typeof undefined var void while with yield"),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"], dollarIdentifiers: true)
        static let python = Language(
            keywords: words("and as assert async await break class continue def del elif else except False finally for from global if import in is lambda None nonlocal not or pass raise return True try while with yield"),
            lineComments: ["#"], tripleQuotes: true, attributes: true)
        static let json = Language(keywords: words("true false null"), quotes: ["\""], capitalizedTypes: false, keys: true)
        static let shell = Language(
            keywords: words("if then else elif fi for while until do done case esac function in select return exit break continue local export readonly unset source alias echo cd set"),
            lineComments: ["#"], capitalizedTypes: false, variables: true)
        static let cLike = Language(
            keywords: words("auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for friend goto if inline int long namespace new nullptr operator override private protected public register return short signed sizeof static struct switch template this throw true try typedef typename union unsigned using virtual void volatile while string var foreach in is as base internal readonly abstract sealed"),
            lineComments: ["//"], blockComment: ("/*", "*/"))
        static let go = Language(
            keywords: words("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"),
            lineComments: ["//"], blockComment: ("/*", "*/"), quotes: ["\"", "'", "`"])
        static let java = Language(
            keywords: words("abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for goto if implements import instanceof int interface long native new null package private protected public return short static strictfp super switch synchronized this throw throws transient true try var void volatile while record sealed permits"),
            lineComments: ["//"], blockComment: ("/*", "*/"), attributes: true)
        static let kotlin = Language(
            keywords: words("as break class continue do else false for fun if in interface is null object package return super this throw true try typealias typeof val var when while by catch constructor delegate dynamic field file finally get import init param property receiver set setparam value where abstract actual annotation companion const crossinline data enum expect external final infix inline inner internal lateinit noinline open operator out override private protected public reified sealed suspend tailrec vararg"),
            lineComments: ["//"], blockComment: ("/*", "*/"), tripleQuotes: true, attributes: true)
        static let css = Language(
            keywords: words("important inherit initial unset auto none"),
            blockComment: ("/*", "*/"), capitalizedTypes: false, attributes: true, dashIdentifiers: true, keys: true, hashColors: true)
        static let sql = Language(
            keywords: words("add all alter and as asc begin between by case check column commit constraint create cross database default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references right rollback select set table then top transaction union unique update values view when where with true false"),
            caseInsensitive: true, lineComments: ["--"], blockComment: ("/*", "*/"), capitalizedTypes: false)
        static let yaml = Language(
            keywords: words("true false null yes no on off"),
            lineComments: ["#"], capitalizedTypes: false, dashIdentifiers: true, keys: true)
    }

    // MARK: Generic scanner

    private struct Builder {
        var spans: [Span] = []
        var pending = ""
        mutating func plain(_ c: Character) { pending.append(c) }
        mutating func emit(_ kind: Kind, _ text: String) {
            guard !text.isEmpty else { return }
            if kind == .plain { pending += text; return }
            flush()
            spans.append(Span(kind: kind, text: text))
        }
        mutating func flush() {
            if !pending.isEmpty { spans.append(Span(kind: .plain, text: pending)); pending = "" }
        }
        mutating func finish() -> [Span] { flush(); return spans }
    }

    private static func starts(_ c: [Character], _ i: Int, _ s: String) -> Bool {
        var j = i
        for ch in s {
            guard j < c.count, c[j] == ch else { return false }
            j += 1
        }
        return true
    }

    /// Index just past the first `close` at or after `from`, or the end when it never closes.
    private static func end(of close: String, in c: [Character], from: Int) -> Int {
        var j = from
        while j < c.count {
            if starts(c, j, close) { return j + close.count }
            j += 1
        }
        return c.count
    }

    private static func text(_ c: [Character], _ a: Int, _ b: Int) -> String { String(c[a..<min(b, c.count)]) }

    private static func nextNonSpace(_ c: [Character], from: Int) -> Character? {
        var j = from
        while j < c.count, c[j] == " " || c[j] == "\t" { j += 1 }
        return j < c.count ? c[j] : nil
    }

    private static func scan(_ c: [Character], _ lang: Language) -> [Span] {
        var out = Builder()
        var i = 0
        let n = c.count
        while i < n {
            let ch = c[i]
            if let block = lang.blockComment, starts(c, i, block.open) {
                let j = end(of: block.close, in: c, from: i + block.open.count)
                out.emit(.comment, text(c, i, j)); i = j
            } else if let marker = lang.lineComments.first(where: { starts(c, i, $0) }) {
                var j = i + marker.count
                while j < n, c[j] != "\n" { j += 1 }
                out.emit(.comment, text(c, i, j)); i = j
            } else if lang.tripleQuotes, let triple = ["\"\"\"", "'''"].first(where: { starts(c, i, $0) }) {
                let j = end(of: triple, in: c, from: i + 3)
                out.emit(.string, text(c, i, j)); i = j
            } else if lang.quotes.contains(ch) {
                if ch == "'", lang.lifetimes, !(i + 1 < n && c[i + 1] == "\\"), !(i + 2 < n && c[i + 2] == "'") {
                    out.plain(ch); i += 1   // A Rust lifetime, not a char literal.
                    continue
                }
                var j = i + 1
                while j < n {
                    if c[j] == "\\" { j += 2; continue }
                    if c[j] == ch { j += 1; break }
                    if c[j] == "\n", ch != "`" { break }
                    j += 1
                }
                j = min(j, n)
                let key = lang.keys && nextNonSpace(c, from: j) == ":"
                out.emit(key ? .meta : .string, text(c, i, j)); i = j
            } else if lang.hashColors, ch == "#", i + 1 < n, c[i + 1].isHexDigit {
                var j = i + 1
                while j < n, c[j].isHexDigit { j += 1 }
                out.emit(.number, text(c, i, j)); i = j
            } else if ch.isASCII, ch.isNumber {
                var j = i
                while j < n, c[j].isASCII, c[j].isLetter || c[j].isNumber || c[j] == "_" || (c[j] == "." && j + 1 < n && c[j + 1].isNumber) { j += 1 }
                out.emit(.number, text(c, i, j)); i = j
            } else if lang.variables, ch == "$", i + 1 < n, c[i + 1].isLetter || c[i + 1].isNumber || c[i + 1] == "_" || c[i + 1] == "{" || c[i + 1] == "(" {
                var j = i + 1
                if c[j] == "{" || c[j] == "(" {
                    let close: Character = c[j] == "{" ? "}" : ")"
                    while j < n, c[j] != close, c[j] != "\n" { j += 1 }
                    j = min(j + 1, n)
                } else {
                    while j < n, c[j].isLetter || c[j].isNumber || c[j] == "_" { j += 1 }
                }
                out.emit(.meta, text(c, i, j)); i = j
            } else if lang.attributes, ch == "@", i + 1 < n, c[i + 1].isLetter {
                var j = i + 1
                while j < n, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "-" { j += 1 }
                out.emit(.meta, text(c, i, j)); i = j
            } else if ch.isLetter || ch == "_" || (lang.dollarIdentifiers && ch == "$") {
                var j = i
                while j < n, c[j].isLetter || c[j].isNumber || c[j] == "_" || (lang.dollarIdentifiers && c[j] == "$") || (lang.dashIdentifiers && c[j] == "-") { j += 1 }
                let word = text(c, i, j)
                let probe = lang.caseInsensitive ? word.lowercased() : word
                if lang.keywords.contains(probe) {
                    out.emit(.keyword, word)
                } else if lang.keys, nextNonSpace(c, from: j) == ":" {
                    out.emit(.meta, word)
                } else if lang.capitalizedTypes, ch.isUppercase {
                    out.emit(.type, word)
                } else {
                    out.emit(.plain, word)
                }
                i = j
            } else {
                out.plain(ch); i += 1
            }
        }
        return out.finish()
    }

    // MARK: Diff

    private static func diff(_ code: String) -> [Span] {
        var out = Builder()
        let lines = code.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let text = index < lines.count - 1 ? line + "\n" : line
            let kind: Kind
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") { kind = .meta }
            else if line.hasPrefix("@@") { kind = .keyword }
            else if line.hasPrefix("+") { kind = .added }
            else if line.hasPrefix("-") { kind = .removed }
            else { kind = .plain }
            out.emit(kind, text)
        }
        return out.finish()
    }

    // MARK: Markup (HTML / XML)

    private static func markup(_ code: String) -> [Span] {
        let c = Array(code)
        var out = Builder()
        var i = 0
        let n = c.count
        while i < n {
            if starts(c, i, "<!--") {
                let j = end(of: "-->", in: c, from: i + 4)
                out.emit(.comment, text(c, i, j)); i = j
            } else if c[i] == "<", i + 1 < n, c[i + 1].isLetter || c[i + 1] == "/" || c[i + 1] == "!" || c[i + 1] == "?" {
                var j = i + 1
                while j < n, c[j] == "/" || c[j] == "!" || c[j] == "?" { j += 1 }
                while j < n, c[j].isLetter || c[j].isNumber || c[j] == "-" || c[j] == ":" || c[j] == "_" { j += 1 }
                out.emit(.keyword, text(c, i, j)); i = j
                // Attributes up to the closing `>`.
                while i < n, c[i] != ">" {
                    if c[i] == "\"" || c[i] == "'" {
                        let q = c[i]
                        var k = i + 1
                        while k < n, c[k] != q { k += 1 }
                        k = min(k + 1, n)
                        out.emit(.string, text(c, i, k)); i = k
                    } else if c[i].isLetter {
                        var k = i
                        while k < n, c[k].isLetter || c[k].isNumber || c[k] == "-" || c[k] == ":" || c[k] == "_" { k += 1 }
                        out.emit(.meta, text(c, i, k)); i = k
                    } else {
                        out.plain(c[i]); i += 1
                    }
                }
                if i < n { out.emit(.keyword, ">"); i += 1 }
            } else {
                out.plain(c[i]); i += 1
            }
        }
        return out.finish()
    }

    // MARK: Rendering

    private final class Box { let value: AttributedString; init(_ v: AttributedString) { value = v } }

    /// A compact key: the language plus a hash and length of the code, so a lookup never
    /// copies a 20 KB block into an `NSString`. The code itself is kept for the equality
    /// check only, which shares the caller's storage rather than copying it.
    private final class CacheKey: NSObject {
        let language: String
        let code: String
        let hashValueCache: Int
        init(language: String, code: String) {
            self.language = language
            self.code = code
            var hasher = Hasher()
            hasher.combine(language)
            hasher.combine(code.utf8.count)
            hasher.combine(code)
            hashValueCache = hasher.finalize()
        }
        override var hash: Int { hashValueCache }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            return hashValueCache == other.hashValueCache && language == other.language && code == other.code
        }
    }

    nonisolated(unsafe) private static let cache: NSCache<CacheKey, Box> = {
        let cache = NSCache<CacheKey, Box>()
        cache.countLimit = 160
        cache.totalCostLimit = 6 * 1024 * 1024
        return cache
    }()

    /// Drops every highlighted block, for logout and memory pressure.
    static func clearCache() { cache.removeAllObjects() }

    /// Theme-aware attributed text for a fenced block. Unknown languages come back unstyled.
    static func attributed(_ code: String, language: String) -> AttributedString {
        let key = CacheKey(language: language.lowercased(), code: code)
        if let hit = cache.object(forKey: key) { return hit.value }
        var result = AttributedString()
        for span in spans(code, language: language) {
            var piece = AttributedString(span.text)
            if let color = color(for: span.kind) { piece.foregroundColor = color }
            result.append(piece)
        }
        cache.setObject(Box(result), forKey: key, cost: code.utf8.count * 2)
        return result
    }

    static func color(for kind: Kind) -> Color? {
        switch kind {
        case .plain: nil
        case .keyword: Palette.keyword
        case .string, .removed: Palette.string
        case .comment: Palette.comment
        case .number: Palette.number
        case .type: Palette.type
        case .meta: Palette.meta
        case .added: Palette.added
        }
    }

    /// Built once: each is a dynamic color that resolves per appearance at draw time.
    private enum Palette {
        static let keyword = dynamic(light: (0.61, 0.14, 0.58), dark: (0.99, 0.37, 0.64))
        static let string = dynamic(light: (0.77, 0.10, 0.09), dark: (0.99, 0.42, 0.36))
        static let comment = dynamic(light: (0.36, 0.42, 0.47), dark: (0.50, 0.55, 0.60))
        static let number = dynamic(light: (0.11, 0.00, 0.81), dark: (0.82, 0.75, 0.41))
        static let type = dynamic(light: (0.04, 0.31, 0.47), dark: (0.36, 0.85, 1.0))
        static let meta = dynamic(light: (0.39, 0.22, 0.13), dark: (0.99, 0.56, 0.25))
        static let added = dynamic(light: (0.12, 0.48, 0.12), dark: (0.50, 0.82, 0.50))
    }

    private static func dynamic(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
    }
}
