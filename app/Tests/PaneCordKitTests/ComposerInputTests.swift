import SwiftUI
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ComposerInputTests {
    @Test func staleNativeSelectionOutsideTheReplacementBufferIsIgnored() {
        var input = ComposerInput()
        let old = "This was the previous draft 🫶"
        input.select(TextSelection(insertionPoint: old.endIndex), in: "x", context: "compose")
        #expect(input.caretOffset(in: "x", context: "compose") == nil)
        #expect(input.selection(in: "x", context: "compose") == nil)
    }

    @Test func canonicallyEqualDraftsKeepTheirOwnUTF16Coordinates() {
        let composed = "é"
        let decomposed = "é"
        var input = ComposerInput()
        input.select(TextSelection(insertionPoint: decomposed.endIndex), in: decomposed, context: "compose")
        #expect(input.caretOffset(in: decomposed, context: "compose") == 2)
        #expect(input.caretOffset(in: composed, context: "compose") == nil)
    }

    @Test func newlineReplacesSelectionInActiveBuffer() throws {
        for editing in [false, true] {
            for (original, lower, upper, expected, caret) in [
                ("abcd", 0, 0, "\nabcd", 1),
                ("abcd", 2, 2, "ab\ncd", 3),
                ("abcd", 4, 4, "abcd\n", 5),
                ("abcd", 1, 3, "a\nd", 2),
                ("👨‍👩‍👧‍👦e\u{301}🇵🇱Z", 1, 3, "👨‍👩‍👧‍👦\nZ", 2),
                ("", 0, 0, "\n", 1),
                ("\r", 1, 1, "\r\n", 1)
            ] {
                var input = ComposerInput()
                var compose = editing ? "untouched compose" : original
                var edit = editing ? original : "untouched edit"
                let start = original.index(original.startIndex, offsetBy: lower)
                let end = original.index(original.startIndex, offsetBy: upper)
                input.select(TextSelection(range: start..<end), in: original, context: "session")
                input.insertNewline(compose: &compose, edit: &edit, editing: editing, context: "session")
                #expect((editing ? edit : compose) == expected)
                #expect((editing ? compose : edit) == (editing ? "untouched compose" : "untouched edit"))
                let selection = try #require(input.selection(in: expected, context: "session"))
                guard case let .selection(range) = selection.indices else { Issue.record("Expected caret"); continue }
                #expect(range.isEmpty)
                #expect(expected.distance(from: expected.startIndex, to: range.lowerBound) == caret)
                // Repeated Return follows the restored caret, rather than the end.
                input.insertNewline(compose: &compose, edit: &edit, editing: editing, context: "session")
                var twice = expected
                twice.insert("\n", at: twice.index(twice.startIndex, offsetBy: caret))
                #expect((editing ? edit : compose) == twice)
            }
        }
    }

    @Test func staleSelectionAfterReplacementSessionChangeOrResetIsNotReused() {
        for change in ["text", "channel", "edit", "reset"] {
            var input = ComposerInput()
            let old = "long old draft"
            input.select(TextSelection(insertionPoint: old.startIndex), in: old, context: "channel:compose:0")
            var compose = change == "text" ? "x" : old
            var edit = "edit"
            let context = change == "channel" ? "other:compose:0" : change == "edit" ? "channel:message:1" : "channel:compose:0"
            if change == "reset" { input.reset() }
            let before = compose
            input.insertNewline(compose: &compose, edit: &edit, editing: false, context: context)
            #expect(compose == before + "\n")
            #expect(edit == "edit")
        }
    }

    @Test func submissionRejectsBlankAndSavingButPreservesMultilineContent() {
        for text in ["", " ", "\n\t "] { #expect(!ComposerInput.canSubmit(text, saving: false)) }
        for text in ["hello", "first\nsecond", " 👨‍👩‍👧‍👦 "] {
            #expect(ComposerInput.canSubmit(text, saving: false))
            #expect(!ComposerInput.canSubmit(text, saving: true))
        }
    }

    @Test func returnPoliciesPreserveSubmissionAndNativeComposition() {
        #expect(ComposerInput.returnAction(modifiers: [], hasMarkedText: false, saving: false) == .submit)
        for modifiers: EventModifiers in [.shift, .option, [.shift, .option]] {
            #expect(ComposerInput.returnAction(modifiers: modifiers, hasMarkedText: false, saving: false) == .newline)
        }
        for modifiers: EventModifiers in [[], .shift, .option] {
            #expect(ComposerInput.returnAction(modifiers: modifiers, hasMarkedText: true, saving: false) == .native)
            #expect(ComposerInput.returnAction(modifiers: modifiers, hasMarkedText: false, saving: true) == .native)
        }
    }

    @Test func emojiInsertionReplacesSelectionAndRestoresTheCaret() throws {
        for editing in [false, true] {
            for (original, lower, upper, expected, caret) in [
                ("abcd", 0, 0, "<:blob:1>abcd", 9),
                ("abcd", 2, 2, "ab<:blob:1>cd", 11),
                ("abcd", 1, 3, "a<:blob:1>d", 10),
                ("", 0, 0, "<:blob:1>", 9)
            ] {
                var input = ComposerInput()
                var compose = editing ? "untouched compose" : original
                var edit = editing ? original : "untouched edit"
                let start = original.index(original.startIndex, offsetBy: lower)
                let end = original.index(original.startIndex, offsetBy: upper)
                input.select(TextSelection(range: start..<end), in: original, context: "session")
                #expect(input.insert("<:blob:1>", compose: &compose, edit: &edit, editing: editing, context: "session"))
                #expect((editing ? edit : compose) == expected)
                #expect((editing ? compose : edit) == (editing ? "untouched compose" : "untouched edit"))
                let selection = try #require(input.selection(in: expected, context: "session"))
                guard case let .selection(range) = selection.indices else { Issue.record("Expected caret"); continue }
                #expect(range.isEmpty)
                #expect(expected.distance(from: expected.startIndex, to: range.lowerBound) == caret)
            }
        }
    }

    @Test func emojiInsertionRefusesToExceedTheMessageLimit() {
        var input = ComposerInput()
        var compose = String(repeating: "a", count: ComposerInput.limit - 9)
        var edit = ""
        #expect(input.insert("<:blob:1>", compose: &compose, edit: &edit, editing: false, context: "session"))
        #expect(compose.count == ComposerInput.limit)
        #expect(!input.insert("<:blob:1>", compose: &compose, edit: &edit, editing: false, context: "session"))
        #expect(compose.count == ComposerInput.limit, "a refused insertion leaves the draft untouched")
    }

    @Test func emojiInsertionIgnoresAStaleSelection() {
        var input = ComposerInput()
        let old = "old draft"
        input.select(TextSelection(insertionPoint: old.startIndex), in: old, context: "channel:compose:0")
        var compose = "new draft"
        var edit = ""
        #expect(input.insert("<:blob:1>", compose: &compose, edit: &edit, editing: false, context: "channel:compose:0"))
        #expect(compose == "new draft<:blob:1>", "a stale caret appends instead of using an old offset")
    }
}
