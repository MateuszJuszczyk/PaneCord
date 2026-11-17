import SwiftUI

/// Selection belongs to an exact buffer revision and editing session. Never reuse String.Index
/// values after native typing, programmatic replacement, or switching the active buffer.
struct ComposerInput {
    private var text = ""
    private var context = ""
    private var storedSelection: TextSelection?

    func selection(in text: String, context: String) -> TextSelection? {
        self.text == text && self.context == context ? storedSelection : nil
    }

    mutating func select(_ selection: TextSelection?, in text: String, context: String) {
        self.text = text
        self.context = context
        storedSelection = selection
    }

    mutating func reset() { storedSelection = nil }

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
        let range: Range<String.Index>
        if let selection = selection(in: active, context: context), case let .selection(selected) = selection.indices {
            range = selected
        } else {
            range = active.endIndex..<active.endIndex
        }
        // Preserve a UTF-16 offset: inserting LF after CR merges two Characters into CRLF.
        // Character-count offsets could otherwise advance past the end of the new buffer.
        let offset = range.lowerBound.utf16Offset(in: active)
        active.replaceSubrange(range, with: "\n")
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
        guard let selection = selection(in: text, context: context), case let .selection(range) = selection.indices else {
            let end = text.utf16.count
            return end..<end
        }
        return range.lowerBound.utf16Offset(in: text)..<range.upperBound.utf16Offset(in: text)
    }
}
