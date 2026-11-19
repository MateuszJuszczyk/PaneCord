import Foundation

/// The parts of Discord's inline markdown that CommonMark gets wrong, as pure string work so
/// they can be tested without a view.
///
/// Three rules differ from CommonMark:
///
/// - `~~text~~` is strikethrough. CommonMark has no strikethrough at all, so the delimiters
///   are dropped and the text renders undecorated.
/// - `__text__` is underline. CommonMark reads it as strong emphasis, so it renders bold.
/// - `*` and `_` do not emphasise inside a word. CommonMark allows it, so `un*frigging*believable`
///   italicises where Discord leaves the asterisks visible.
///
/// The first two are handled by `MessageContentRenderer`, which intercepts the delimiters
/// before the CommonMark parse. The third is handled here by escaping the delimiter runs that
/// sit inside a word, which the renderer's existing escape path then turns into literals.
enum DiscordInlineMarkdown {
    /// A character Discord treats as part of a word for the intra-word emphasis rule.
    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Backslash-escapes the delimiter runs that Discord renders literally but CommonMark
    /// would interpret, so the renderer's escape path turns them into plain characters:
    ///
    /// - a `*` or `_` run with a word character on both sides, which Discord does not
    ///   emphasise inside a word;
    /// - a single `~`, which Discord has no form for but CommonMark reads as strikethrough.
    ///
    /// An already-escaped delimiter is left alone, and a backslash that is not itself an
    /// escape is copied through.
    static func escapeLiteralDelimiters(_ source: String) -> String {
        guard source.contains("*") || source.contains("_") || source.contains("~") else { return source }
        var result = ""
        result.reserveCapacity(source.count)
        var index = source.startIndex
        while index < source.endIndex {
            let character = source[index]
            // A backslash consumes the next character, so an escaped delimiter is never
            // re-escaped and never opens a run.
            if character == "\\" {
                result.append(character)
                let next = source.index(after: index)
                if next < source.endIndex {
                    result.append(source[next])
                    index = source.index(after: next)
                } else {
                    index = next
                }
                continue
            }
            guard character == "*" || character == "_" || character == "~" else {
                result.append(character)
                index = source.index(after: index)
                continue
            }
            var end = index
            while end < source.endIndex, source[end] == character { end = source.index(after: end) }
            let count = source.distance(from: index, to: end)
            let before = index > source.startIndex ? source[source.index(before: index)] : nil
            let after = end < source.endIndex ? source[end] : nil
            let intraWord = before.map(isWordCharacter) == true && after.map(isWordCharacter) == true
            let literal = character == "~" ? count == 1 : intraWord
            if literal {
                // One backslash per delimiter character, so a run of two stays a run of two.
                for _ in 0..<count {
                    result.append("\\")
                    result.append(character)
                }
            } else {
                result.append(contentsOf: source[index..<end])
            }
            index = end
        }
        return result
    }

    /// Start of the closing run of exactly `count` `delimiter` characters, or nil when the span
    /// is unclosed. A run of a different length does not close it, so `~~~` does not close a
    /// `~~` span, and an escaped delimiter is skipped, so `\~~` cannot close one.
    static func decorationClose(_ text: Substring, delimiter: Character, count: Int) -> Substring.Index? {
        var cursor = text.startIndex
        while cursor < text.endIndex {
            let character = text[cursor]
            if character == "\\" {
                cursor = text.index(after: cursor)
                if cursor < text.endIndex { cursor = text.index(after: cursor) }
                continue
            }
            guard character == delimiter else {
                cursor = text.index(after: cursor)
                continue
            }
            var end = cursor
            while end < text.endIndex, text[end] == delimiter { end = text.index(after: end) }
            if text.distance(from: cursor, to: end) == count { return cursor }
            cursor = end
        }
        return nil
    }

    /// Whether a run of `count` `delimiter` characters opens a decoration span. `~~` is
    /// strikethrough, `__` is underline and `___` is bold and underline; a single `~` is
    /// literal and a single `_` is italic, which CommonMark already handles.
    static func opensDecoration(_ delimiter: Character, count: Int) -> Bool {
        switch delimiter {
        case "~": count == 2
        case "_": count == 2 || count == 3
        default: false
        }
    }
}
