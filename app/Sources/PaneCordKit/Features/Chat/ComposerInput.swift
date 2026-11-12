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
}
