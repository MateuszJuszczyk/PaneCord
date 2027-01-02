import AppKit
import SwiftUI

/// Keeps the text being typed wrapping at the composer's visible width.
///
/// The send button takes its room from the field after the first character. AppKit resizes the
/// shared field editor with the field, but not the editor's text container, which goes on wrapping
/// at the width the field had when it was focused, so the end of a line runs out of sight. This
/// view sits behind the field to find it, and then follows the field's own size.
///
/// It also passes on what Undo and Redo leave in the field: SwiftUI takes their caret from the
/// editor but not their text, so Return would send the text from before.
struct ComposerTextWidth: NSViewRepresentable {
    /// The channel or message being written. Undo does not reach back into another one.
    var session: String
    var undone: (String) -> Void

    func makeNSView(context: Context) -> WidthView { WidthView() }

    func updateNSView(_ view: WidthView, context: Context) {
        view.undone = undone
        view.sync()
        if view.session != session { view.begin(session) }
    }

    final class WidthView: NSView {
        private weak var field: NSTextField?
        private var observers: [any NSObjectProtocol] = []
        private(set) var session: String?
        var undone: (String) -> Void = { _ in }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            sync()
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { follow(nil) }
        }

        func sync() {
            guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
                  let edited = editor.delegate as? NSTextField, isBehind(edited) else { return }
            if edited !== field { follow(edited) }
            fit()
        }

        /// The field is resized after this view, so its own notification is what counts.
        private func follow(_ field: NSTextField?) {
            observers.forEach(NotificationCenter.default.removeObserver)
            self.field = field
            guard let field else { observers = []; return }
            func observe(_ name: Notification.Name, _ object: Any?, _ change: @escaping @MainActor (WidthView, AnyObject?) -> Void) -> any NSObjectProtocol {
                NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] note in
                    nonisolated(unsafe) let sender = note.object as AnyObject?
                    MainActor.assumeIsolated { if let self { change(self, sender) } }
                }
            }
            observers = [observe(NSView.frameDidChangeNotification, field) { view, _ in view.fit() }]
                + [.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map { observe($0, nil) { $0.pass(from: $1) } }
        }

        func begin(_ session: String) {
            let isFirst = self.session == nil
            self.session = session
            guard !isFirst else { return }
            // The field takes on the text of the new session first, which can be undone as well.
            DispatchQueue.main.async { [weak self] in self?.field?.currentEditor()?.undoManager?.removeAllActions() }
        }

        private func pass(from manager: AnyObject?) {
            guard let editor = field?.currentEditor(), editor.undoManager === manager else { return }
            undone(editor.string)
        }

        private func fit() {
            guard let field, field.bounds.width > 0, let editor = field.currentEditor() as? NSTextView,
                  let container = editor.textContainer, !container.widthTracksTextView,
                  abs(container.size.width - field.bounds.width) > 0.5 else { return }
            container.size.width = field.bounds.width
        }

        /// Every field in the window is edited by the same editor, so match on position. AppKit's
        /// field is a few points larger than the space SwiftUI gives it.
        private func isBehind(_ field: NSTextField) -> Bool {
            guard field.window === window else { return false }
            let other = field.convert(field.bounds, to: nil), own = convert(bounds, to: nil)
            return abs(other.minX - own.minX) < 6 && other.intersects(own)
        }
    }
}
