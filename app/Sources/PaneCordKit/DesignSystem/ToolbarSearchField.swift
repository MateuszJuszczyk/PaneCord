import AppKit
import SwiftUI

struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    var focused: Binding<Bool>?
    var prompt: String
    var controlSize: NSControl.ControlSize
    var submit: (() -> Void)?
    var escape: (() -> Void)?

    init(
        text: Binding<String>,
        focused: Binding<Bool>,
        prompt: String,
        controlSize: NSControl.ControlSize = .regular,
        submit: @escaping () -> Void,
        escape: @escaping () -> Void
    ) {
        self._text = text
        self.focused = focused
        self.prompt = prompt
        self.controlSize = controlSize
        self.submit = submit
        self.escape = escape
    }

    init(
        text: Binding<String>,
        prompt: String,
        controlSize: NSControl.ControlSize = .regular,
        submit: (() -> Void)? = nil,
        escape: (() -> Void)? = nil
    ) {
        self._text = text
        self.focused = nil
        self.prompt = prompt
        self.controlSize = controlSize
        self.submit = submit
        self.escape = escape
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusSearchField {
        let field = FocusSearchField()
        field.focusRingType = .default
        field.controlSize = controlSize
        field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        field.placeholderString = prompt
        field.sendsWholeSearchString = true
        field.sendsSearchStringImmediately = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.searchAction(_:))
        return field
    }

    func updateNSView(_ field: FocusSearchField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
            field.moveCaretToEndOnFocus = true
            if let editor = field.currentEditor() {
                editor.selectedRange = NSRange(location: (text as NSString).length, length: 0)
                field.moveCaretToEndOnFocus = false
            }
        }
        if field.placeholderString != prompt {
            field.placeholderString = prompt
        }
        if field.controlSize != controlSize {
            field.controlSize = controlSize
            field.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        }
        if let wantsFocus = focused?.wrappedValue {
            field.wantsFocus = wantsFocus
            field.requestFocus()
        }
    }

    final class FocusSearchField: NSSearchField {
        var wantsFocus = false
        var moveCaretToEndOnFocus = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            requestFocus()
        }

        func requestFocus() {
            guard wantsFocus, let window, currentEditor() == nil else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.wantsFocus, self.currentEditor() == nil else { return }
                if window.makeFirstResponder(self), self.moveCaretToEndOnFocus, let editor = self.currentEditor() {
                    editor.selectedRange = NSRange(location: (self.stringValue as NSString).length, length: 0)
                    self.moveCaretToEndOnFocus = false
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ToolbarSearchField
        init(_ parent: ToolbarSearchField) { self.parent = parent }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focused?.wrappedValue = true
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField {
                parent.text = field.stringValue
            }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.focused?.wrappedValue = false
        }

        func searchFieldDidEndSearching(_ sender: NSSearchField) {
            if parent.text != sender.stringValue {
                parent.text = sender.stringValue
            }
        }

        @objc func searchAction(_ sender: NSSearchField) {
            if parent.text != sender.stringValue {
                parent.text = sender.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)), let submit = parent.submit {
                submit()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)), let escape = parent.escape {
                escape()
                return true
            }
            return false
        }
    }
}
