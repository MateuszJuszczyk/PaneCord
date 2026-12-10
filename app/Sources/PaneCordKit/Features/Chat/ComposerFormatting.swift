import Foundation

/// Discord markdown applied to the composer selection: ⌘B bold, ⌘I italic and so on. Pure,
/// working on UTF-16 offsets like `ComposerInput`, so it is testable without a text field.
public enum ComposerFormatStyle: String, CaseIterable, Identifiable, Sendable {
    case bold, italic, underline, strikethrough, code, codeBlock, spoiler, quote

    public var id: String { rawValue }

    /// The markers placed before and after the selection. A quote is line-based instead.
    var markers: (prefix: String, suffix: String)? {
        switch self {
        case .bold: ("**", "**")
        case .italic: ("*", "*")
        case .underline: ("__", "__")
        case .strikethrough: ("~~", "~~")
        case .code: ("`", "`")
        case .codeBlock: ("```\n", "\n```")
        case .spoiler: ("||", "||")
        case .quote: nil
        }
    }

    public var titleKey: String { "composer.format.\(rawValue)" }

    public var symbol: String {
        switch self {
        case .bold: "bold"
        case .italic: "italic"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .codeBlock: "curlybraces"
        case .spoiler: "eye.slash"
        case .quote: "text.quote"
        }
    }
}

struct ComposerFormatResult: Equatable {
    var text: String
    /// The selection to restore, as UTF-16 offsets into `text`.
    var selection: Range<Int>
}

enum ComposerFormatting {
    static let quotePrefix = "> "

    /// Wraps the selection in the style's markers, or removes them when the selection is already
    /// wrapped (markers inside it, or just outside it). An empty selection inserts an empty
    /// pair with the caret between. Returns nil when the result would pass Discord's limit.
    static func apply(_ style: ComposerFormatStyle, to text: String, selection: Range<Int>,
                      limit: Int = ComposerInput.limit) -> ComposerFormatResult? {
        let units = Array(text.utf16)
        let lower = min(max(selection.lowerBound, 0), units.count)
        let upper = min(max(selection.upperBound, lower), units.count)
        let result: ComposerFormatResult
        if let markers = style.markers {
            result = wrap(units, lower..<upper, prefix: Array(markers.prefix.utf16), suffix: Array(markers.suffix.utf16))
        } else {
            result = quote(units, lower..<upper)
        }
        return result.text.count <= limit ? result : nil
    }

    private static func string(_ units: [UInt16]) -> String { String(decoding: units, as: UTF16.self) }

    private static func wrap(_ units: [UInt16], _ range: Range<Int>, prefix: [UInt16], suffix: [UInt16]) -> ComposerFormatResult {
        let selected = Array(units[range])
        // Toggle off: the markers are part of the selection.
        if selected.count >= prefix.count + suffix.count,
           selected.starts(with: prefix), Array(selected.suffix(suffix.count)) == suffix {
            let inner = Array(selected[prefix.count..<(selected.count - suffix.count)])
            let text = Array(units[..<range.lowerBound]) + inner + Array(units[range.upperBound...])
            return .init(text: string(text), selection: range.lowerBound..<(range.lowerBound + inner.count))
        }
        // Toggle off: the markers sit right around the selection.
        if range.lowerBound >= prefix.count, units.count - range.upperBound >= suffix.count,
           Array(units[(range.lowerBound - prefix.count)..<range.lowerBound]) == prefix,
           Array(units[range.upperBound..<(range.upperBound + suffix.count)]) == suffix {
            let start = range.lowerBound - prefix.count
            let text = Array(units[..<start]) + selected + Array(units[(range.upperBound + suffix.count)...])
            return .init(text: string(text), selection: start..<(start + selected.count))
        }
        let text = Array(units[..<range.lowerBound]) + prefix + selected + suffix + Array(units[range.upperBound...])
        let start = range.lowerBound + prefix.count
        return .init(text: string(text), selection: start..<(start + selected.count))
    }

    /// Quotes every line the selection touches, or unquotes them when all are quoted already.
    private static func quote(_ units: [UInt16], _ range: Range<Int>) -> ComposerFormatResult {
        let newline: UInt16 = 0x0A
        var start = range.lowerBound
        while start > 0, units[start - 1] != newline { start -= 1 }
        var end = range.upperBound
        while end < units.count, units[end] != newline { end += 1 }
        let prefix = Array(quotePrefix.utf16)
        let lines = units[start..<end].split(separator: newline, omittingEmptySubsequences: false).map(Array.init)
        let allQuoted = lines.allSatisfy { $0.starts(with: prefix) }
        let edited = lines.map { allQuoted ? Array($0.dropFirst(prefix.count)) : prefix + $0 }
        var block: [UInt16] = []
        for (index, line) in edited.enumerated() {
            if index > 0 { block.append(newline) }
            block += line
        }
        let text = Array(units[..<start]) + block + Array(units[end...])
        let delta = block.count - (end - start)
        let firstShift = allQuoted ? -min(prefix.count, lines.first?.count ?? 0) : prefix.count
        let lowerBound = max(start, range.lowerBound + firstShift)
        let upperBound = max(lowerBound, range.upperBound + delta)
        return .init(text: string(text), selection: lowerBound..<upperBound)
    }
}
