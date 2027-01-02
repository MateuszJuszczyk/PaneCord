import Foundation

/// A draft the way its field shows it. The draft keeps Discord's own form of a mention (`<@id>`,
/// `<@&id>`, `<#id>`), because that is what is saved and sent; the field shows the name, like the
/// chat does. An edit of the shown text is put back into the draft, where a name is one piece: it
/// is deleted whole and the caret never stops inside it. Pure, working on UTF-16 offsets like
/// `ComposerInput`, so it is testable without a text field.
struct ComposerMentionText: Equatable {
    struct Mention: Equatable {
        let ref: MentionRef
        let draft: Range<Int>
        let shown: Range<Int>
    }

    struct Edit: Equatable {
        let draft: String
        /// Where the change ends in the draft.
        let caret: Int
    }

    let draft: String
    let shown: String
    let mentions: [Mention]

    /// A mention `resolve` has no name for stays as it was typed.
    init(_ draft: String, resolve: (MentionRef.Kind, Snowflake) -> MentionRef?) {
        self.draft = draft
        guard draft.utf8.contains(UInt8(ascii: "<")) else { shown = draft; mentions = []; return }
        let units = Array(draft.utf16)
        var text: [UInt16] = [], found: [Mention] = [], index = 0
        while index < units.count {
            if units[index] == 0x3C, let end = units[index...].prefix(Self.longestToken).firstIndex(of: 0x3E),
               let (kind, id) = Self.target(String(decoding: units[(index + 1)..<end], as: UTF16.self)),
               let ref = resolve(kind, id), !ref.name.isEmpty {
                let start = text.count
                text.append(kind == .channel ? 0x23 : 0x40)
                text.append(contentsOf: ref.name.utf16)
                found.append(Mention(ref: ref, draft: index..<(end + 1), shown: start..<text.count))
                index = end + 1
            } else {
                text.append(units[index])
                index += 1
            }
        }
        mentions = found
        shown = found.isEmpty ? draft : String(decoding: text, as: UTF16.self)
    }

    /// `<@&` and `>` around the longest id.
    private static let longestToken = 24

    private static func target(_ inner: String) -> (MentionRef.Kind, Snowflake)? {
        switch MessageContentRenderer.Token(inner) {
        case .user(let id): (.user, id)
        case .role(let id): (.role, id)
        case .channel(let id): (.channel, id)
        default: nil
        }
    }

    /// What each name in the text stands for, so that a copy of it is a mention again. Two people
    /// can have the same name.
    typealias Names = [String: Set<String>]

    var names: Names {
        Dictionary(mentions.map { (Self.slice(shown, $0.shown), [Self.slice(draft, $0.draft)]) }) { $0.union($1) }
    }

    // MARK: Selection

    func shownRange(_ range: Range<Int>) -> Range<Int> {
        func offset(_ offset: Int) -> Int {
            guard let mention = mentions.last(where: { $0.draft.lowerBound < offset }) else { return offset }
            return mention.shown.upperBound + max(0, offset - mention.draft.upperBound)
        }
        return offset(range.lowerBound)..<offset(range.upperBound)
    }

    /// What the field's selection means in the draft. A caret that would stop inside a name goes on
    /// in the direction it came from, or to the nearer end when it was put there with the pointer.
    /// A selection takes in all of a name it touches, or leaves it when it gets smaller.
    func draftRange(_ range: Range<Int>, from previous: Range<Int>?, pointing: Bool) -> Range<Int> {
        let first = mention(around: range.lowerBound), last = mention(around: range.upperBound)
        let lower = draftOffset(range.lowerBound), upper = draftOffset(range.upperBound)
        if range.isEmpty {
            guard let first else { return lower..<lower }
            let onward: Bool
            if !pointing, let previous, previous.upperBound <= first.draft.lowerBound {
                onward = true
            } else if !pointing, let previous, previous.lowerBound >= first.draft.upperBound {
                onward = false
            } else {
                onward = range.lowerBound - first.shown.lowerBound > first.shown.upperBound - range.lowerBound
            }
            let caret = onward ? first.draft.upperBound : first.draft.lowerBound
            return caret..<caret
        }
        // A drag comes back to the same place from its own start, so it has no direction of its own.
        let previous = pointing ? nil : previous
        let leavesFirst = previous.map { $0.upperBound == upper && $0.lowerBound <= first?.draft.lowerBound ?? -1 } ?? false
        let leavesLast = previous.map { $0.lowerBound == lower && $0.upperBound >= last?.draft.upperBound ?? .max } ?? false
        let start = first.map { leavesFirst ? $0.draft.upperBound : $0.draft.lowerBound } ?? lower
        let end = last.map { leavesLast ? $0.draft.lowerBound : $0.draft.upperBound } ?? upper
        return min(start, end)..<max(start, end)
    }

    private func mention(around offset: Int) -> Mention? {
        mentions.first { $0.shown.lowerBound < offset && offset < $0.shown.upperBound }
    }

    /// The draft offset of a position that is not inside a name.
    private func draftOffset(_ offset: Int) -> Int {
        guard let mention = mentions.last(where: { $0.shown.upperBound <= offset }) else { return offset }
        return mention.draft.upperBound + offset - mention.shown.upperBound
    }

    // MARK: Editing

    /// The draft after the field's text became `value`. `selection` (in the draft) is what was
    /// selected before, and `caret` (in `value`) is where the field left its caret. `names` are
    /// earlier names of this draft: pasted back or brought back by Undo, they are mentions again.
    func edited(to value: String, replacing selection: Range<Int>?, caret: Int?, names earlier: Names = [:]) -> Edit {
        let old = Array(shown.utf16), new = Array(value.utf16)
        let change = Self.change(from: old, to: new, selection: selection.map(shownRange), caret: caret)
        guard !mentions.isEmpty || !earlier.isEmpty else { return Edit(draft: value, caret: change.inserted.upperBound) }
        var removed = change.removed
        var inserted = Array(new[change.inserted])
        for mention in mentions where mention.shown.lowerBound < change.removed.upperBound && change.removed.lowerBound < mention.shown.upperBound {
            // A name that was typed into is not that name any more, so it becomes ordinary text.
            if !inserted.isEmpty {
                inserted.insert(contentsOf: old[mention.shown.lowerBound..<max(mention.shown.lowerBound, removed.lowerBound)], at: 0)
                inserted += old[min(mention.shown.upperBound, removed.upperBound)..<mention.shown.upperBound]
            }
            removed = min(removed.lowerBound, mention.shown.lowerBound)..<max(removed.upperBound, mention.shown.upperBound)
        }
        let text = Array(Self.linked(String(decoding: inserted, as: UTF16.self), names: earlier.merging(names) { $0.union($1) }).utf16)
        let lower = draftOffset(removed.lowerBound), upper = draftOffset(removed.upperBound)
        var units = Array(draft.utf16)
        units.replaceSubrange(lower..<upper, with: text)
        return Edit(draft: String(decoding: units, as: UTF16.self), caret: lower + text.count)
    }

    /// Which part of `old` became which part of `new`. The texts alone often allow several answers
    /// (`aa` to `a`), so what was selected comes first and then the caret, which ends the change.
    private static func change(from old: [UInt16], to new: [UInt16], selection: Range<Int>?,
                               caret: Int?) -> (removed: Range<Int>, inserted: Range<Int>) {
        let shortest = min(old.count, new.count)
        func change(start: Int, kept: Int) -> (removed: Range<Int>, inserted: Range<Int>)? {
            guard start >= 0, kept >= 0, start + kept <= shortest,
                  old.prefix(start) == new.prefix(start), old.suffix(kept) == new.suffix(kept) else { return nil }
            // Two emoji often share half of their code, and half of one is not a character.
            let start = start > 0 && UTF16.isLeadSurrogate(new[start - 1]) ? start - 1 : start
            let kept = kept > 0 && UTF16.isTrailSurrogate(new[new.count - kept]) ? kept - 1 : kept
            return (start..<(old.count - kept), start..<(new.count - kept))
        }
        if let selection, !selection.isEmpty,
           let known = change(start: selection.lowerBound, kept: old.count - selection.upperBound) { return known }
        let same = zip(old, new).prefix { $0 == $1 }.count
        if let caret {
            let kept = new.count - caret
            if let known = change(start: min(same, caret, old.count - kept), kept: kept) { return known }
        }
        let kept = min(shortest - same, zip(old.reversed(), new.reversed()).prefix { $0 == $1 }.count)
        return change(start: same, kept: kept) ?? (0..<old.count, 0..<new.count)
    }

    /// Puts ids back for the names in a pasted text. A name only counts as a word of its own, so a
    /// link like `example.com/#general` stays whole, and not at all when two people have it.
    private static func linked(_ text: String, names: Names) -> String {
        guard !names.isEmpty, text.contains(where: { $0 == "@" || $0 == "#" }) else { return text }
        // The longer of `@Ana` and `@Ana Novak` comes first.
        let known = names.sorted { $0.key.utf16.count > $1.key.utf16.count }
        var result = "", rest = text[...], opens = true
        while let first = rest.first {
            if opens, let (name, tokens) = known.first(where: { rest.hasPrefix($0.key) }), tokens.count == 1,
               rest.dropFirst(name.count).first.map({ !$0.isLetter && !$0.isNumber && !"-_".contains($0) }) ?? true {
                result += tokens.joined()
                rest = rest.dropFirst(name.count)
            } else {
                result.append(first)
                rest = rest.dropFirst()
                opens = first.isWhitespace || "([{\"'*_~|>".contains(first)
            }
        }
        return result
    }

    private static func slice(_ text: String, _ range: Range<Int>) -> String {
        String(decoding: Array(text.utf16)[range], as: UTF16.self)
    }
}
