import AppKit
import SwiftUI

struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    var prompt: String
    var submit: () -> Void
    var escape: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> FocusField {
        let field = FocusField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = context.coordinator
        field.placeholderString = prompt
        return field
    }
    func updateNSView(_ field: FocusField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = prompt
        field.wantsFocus = focused
        field.requestFocus()
    }
    final class FocusField: NSTextField {
        var wantsFocus = false
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); requestFocus() }
        func requestFocus() {
            guard wantsFocus, let window, currentEditor() == nil else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.wantsFocus, self.currentEditor() == nil else { return }
                window.makeFirstResponder(self)
            }
        }
    }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: ToolbarSearchField
        init(_ parent: ToolbarSearchField) { self.parent = parent }
        func controlTextDidBeginEditing(_ notification: Notification) { parent.focused = true }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { parent.text = field.stringValue }
        }
        func controlTextDidEndEditing(_ notification: Notification) { parent.focused = false }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) { parent.submit(); return true }
            if selector == #selector(NSResponder.cancelOperation(_:)) { parent.escape(); return true }
            return false
        }
    }
}
