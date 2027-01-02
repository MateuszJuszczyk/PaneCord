import SwiftUI

/// Selection belongs to an exact buffer revision and editing session. Never reuse String.Index
/// values after native typing, programmatic replacement, or switching the active buffer.
struct ComposerInput {
    private var text = ""
    private var context = ""
    private var storedOffsets: Range<Int>?

    func selection(in text: String, context: String) -> TextSelection? {
        selection(in: text, context: context, shown: text) { $0 }
    }

    /// The selection for a field that shows `shown` instead of `text`.
    func selection(in text: String, context: String, shown: String, map: (Range<Int>) -> Range<Int>) -> TextSelection? {
        offsets(in: text, context: context).map { TextSelection(range: range(map($0), in: shown)) }
    }

    func caretOffset(in text: String, context: String) -> Int? {
        offsets(in: text, context: context)?.lowerBound
    }

    mutating func select(_ selection: TextSelection?, in text: String, context: String) {
        select(Self.offsets(of: selection, in: text), in: text, context: context)
    }

    mutating func select(_ offsets: Range<Int>?, in text: String, context: String) {
        self.text = text
        self.context = context
        storedOffsets = offsets
    }

    /// The UTF-16 offsets a native selection means in `text`, or nil when it is not one of `text`.
    static func offsets(of selection: TextSelection?, in text: String) -> Range<Int>? {
        guard let selection, case let .selection(range) = selection.indices,
              let lower = utf16Offset(of: range.lowerBound, in: text),
              let upper = utf16Offset(of: range.upperBound, in: text), lower <= upper else { return nil }
        return lower..<upper
    }

    /// The UTF-16 offset of an index the native field reported, or nil when it lies outside `text`.
    ///
    /// The field can report a caret for text the draft does not have yet. Its index counts UTF-16
    /// units while the draft's own count UTF-8 bytes, so next to accented letters or emoji such an
    /// index can compare as inside the draft, and converting it there ends the process. Padding
    /// the text to as many units as it has bytes makes every index that compares as inside valid.
    private static func utf16Offset(of index: String.Index, in text: String) -> Int? {
        var padded = text
        padded.makeContiguousUTF8()
        guard index >= padded.startIndex, index <= padded.endIndex else { return nil }
        let count = padded.utf16.count
        padded += String(repeating: " ", count: padded.utf8.count - count)
        guard let position = index.samePosition(in: padded.utf16) else { return nil }
        let offset = padded.utf16.distance(from: padded.utf16.startIndex, to: position)
        return offset <= count ? offset : nil
    }

    /// The selection as UTF-16 offsets, or the end of the buffer when the stored one is stale.
    func selectedOffsets(in text: String, context: String) -> Range<Int> { selectionOffsets(in: text, context: context) }

    mutating func reset() { storedOffsets = nil }

    private func offsets(in text: String, context: String) -> Range<Int>? {
        guard storedOffsets != nil, self.context == context, self.text.utf16.elementsEqual(text.utf16) else { return nil }
        return storedOffsets
    }

    private func range(_ offsets: Range<Int>, in text: String) -> Range<String.Index> {
        String.Index(utf16Offset: offsets.lowerBound, in: text)..<String.Index(utf16Offset: offsets.upperBound, in: text)
    }

    static func canSubmit(_ text: String, saving: Bool) -> Bool {
        !saving && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    enum ReturnAction { case native, newline, submit }

    static func returnAction(modifiers: EventModifiers, hasMarkedText: Bool, saving: Bool) -> ReturnAction {
        // Let the native field finish IME composition; Return must not send a candidate.
        guard !hasMarkedText, !saving else { return .native }
        return modifiers.contains(.shift) || modifiers.contains(.option) ? .newline : .submit
    }

    mutating func insertNewline(compose: inout String, edit: inout String, editing: Bool, context: String) {
        var active = editing ? edit : compose
        let offsets = selectionOffsets(in: active, context: context)
        active.replaceSubrange(range(offsets, in: active), with: "\n")
        // Inserting LF after CR merges into CRLF, so keep a UTF-16 position.
        let offset = offsets.lowerBound
        let caret = String.Index(utf16Offset: offset + 1, in: active)
        if editing { edit = active } else { compose = active }
        select(TextSelection(insertionPoint: caret), in: active, context: context)
    }

    /// Discord rejects messages over 2 000 characters, so a picker insertion that would
    /// exceed the limit is refused instead of creating an unsendable draft.
    static let limit = 2_000

    /// Insert a token at the caret, replacing any selection. Returns false when the result
    /// would exceed `limit`.
    @discardableResult
    mutating func insert(_ token: String, compose: inout String, edit: inout String, editing: Bool, context: String) -> Bool {
        let active = editing ? edit : compose
        return replace(selectionOffsets(in: active, context: context), with: token,
                       compose: &compose, edit: &edit, editing: editing, context: context)
    }

    /// Replace an explicit UTF-16 range and place the caret after the replacement. Autocomplete
    /// uses this because its token range comes from the text, not from the stored selection.
    @discardableResult
    mutating func replace(_ range: Range<Int>, with token: String, compose: inout String, edit: inout String, editing: Bool, context: String) -> Bool {
        var active = editing ? edit : compose
        guard range.lowerBound >= 0, range.lowerBound <= range.upperBound, range.upperBound <= active.utf16.count else { return false }
        let lower = String.Index(utf16Offset: range.lowerBound, in: active)
        let upper = String.Index(utf16Offset: range.upperBound, in: active)
        let replaced = active.replacingCharacters(in: lower..<upper, with: token)
        guard replaced.count <= Self.limit else { return false }
        active = replaced
        let caret = String.Index(utf16Offset: range.lowerBound + token.utf16.count, in: active)
        if editing { edit = active } else { compose = active }
        select(TextSelection(insertionPoint: caret), in: active, context: context)
        return true
    }

    /// The stored selection as UTF-16 offsets, or the end of the buffer when it is stale.
    private func selectionOffsets(in text: String, context: String) -> Range<Int> {
        let end = text.utf16.count
        return offsets(in: text, context: context) ?? end..<end
    }
}
