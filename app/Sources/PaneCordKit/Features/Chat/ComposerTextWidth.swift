import AppKit
import SwiftUI

/// Keeps the text being typed wrapping at the composer's visible width.
///
/// The send button takes its room from the field after the first character. AppKit resizes the
/// shared field editor with the field, but not the editor's text container, which goes on wrapping
/// at the width the field had when it was focused, so the end of a line runs out of sight. This
/// view sits behind the field to find it, and then follows the field's own size.
struct ComposerTextWidth: NSViewRepresentable {
    func makeNSView(context: Context) -> WidthView { WidthView() }
    func updateNSView(_ view: WidthView, context: Context) { view.sync() }

    final class WidthView: NSView {
        private weak var field: NSTextField?
        private var resizes: (any NSObjectProtocol)?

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
                  let edited = editor.delegate as? NSTextField, edited.sits(on: self) else { return }
            if edited !== field { follow(edited) }
            fit()
        }

        /// The field is resized after this view, so its own notification is what counts.
        private func follow(_ field: NSTextField?) {
            if let resizes { NotificationCenter.default.removeObserver(resizes) }
            self.field = field
            resizes = field.map { field in
                NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: field, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fit() }
                }
            }
        }

        private func fit() {
            guard let field, field.bounds.width > 0, let editor = field.currentEditor() as? NSTextView,
                  let container = editor.textContainer, !container.widthTracksTextView,
                  abs(container.size.width - field.bounds.width) > 0.5 else { return }
            container.size.width = field.bounds.width
        }
    }
}

extension NSTextField {
    /// Every field in a window is edited by the same editor, so a view behind one finds it by
    /// position. AppKit's field is a few points larger than the space SwiftUI gives it.
    func sits(on view: NSView) -> Bool {
        guard let window, window === view.window else { return false }
        let own = convert(bounds, to: nil), other = view.convert(view.bounds, to: nil)
        return abs(own.minX - other.minX) < 6 && own.intersects(other)
    }
}
