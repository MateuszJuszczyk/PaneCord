import AppKit
import SwiftUI

/// What the composer remembers of its field between two changes. Nothing is drawn from it.
///
/// The field reports the caret of an edit before the text of that edit.
@MainActor final class ComposerFieldMemory {
    /// The selection in the draft as last drawn, which is what the next edit replaces.
    var selection: Range<Int>?
    /// The field's latest report. Its position counts in the field's own text.
    var reported: TextSelection?
    /// A report that came ahead of its text, and the draft from before. The field reads it back at
    /// once and must find it unchanged, or it moves the caret of the edit it is still making.
    var early: (draft: String, selection: TextSelection?)?
    /// Names mentioned in this draft so far.
    var names: ComposerMentionText.Names = [:]
    fileprivate(set) weak var field: NSTextField?

    private struct Key: Hashable { let scope: SidebarScope; let kind: MentionRef.Kind; let id: Snowflake }
    private var refs: [Key: (revision: Int, ref: MentionRef)] = [:]

    /// The name of one mention. Every keystroke asks for it several times and a server can have
    /// thousands of members, so a person is only looked up again once the members changed. A name
    /// that cannot be found for the moment, like a role while the roles load again, stays.
    func ref(_ kind: MentionRef.Kind, _ id: Snowflake, in model: AppModel, orFrom message: Message?) -> MentionRef? {
        let key = Key(scope: model.scope, kind: kind, id: id), revision = model.membersRevision
        if kind == .user, let known = refs[key], known.revision == revision { return known.ref }
        let found = model.mentionRef(kind, id) ?? message.flatMap { message in
            MessageContentRenderer.mentionTable(message).first { $0.kind == kind && $0.id == id }
        }
        if let found { refs[key] = (revision, found) }
        return found ?? refs[key]?.ref
    }

    /// Whether the field holds an edit that has not been reported yet.
    func isAhead(of text: String) -> Bool {
        guard let editor = field?.currentEditor() else { return false }
        return !editor.string.utf16.elementsEqual(text.utf16)
    }
}

/// Draws the names in the composer like the chat draws a mention: colored, on a rounded background.
/// It sits behind the field and only colors what the field draws, so neither the text nor its
/// layout changes.
struct ComposerMentionHighlight: NSViewRepresentable {
    struct Mark: Equatable {
        let range: Range<Int>
        let color: NSColor
    }

    /// How far the background goes past the name on each side, into the space next to it.
    static let overhang: CGFloat = 1.5

    var text: String
    var marks: [Mark]
    /// The text is drawn by the window's editor while the field has focus, and by the field otherwise.
    var focused: Bool
    var memory: ComposerFieldMemory

    func makeNSView(context: Context) -> HighlightView { HighlightView(memory: memory) }

    func updateNSView(_ view: HighlightView, context: Context) {
        view.text = text
        view.marks = marks
        // The field gets its new text in the same update, so color it once all of that is done.
        view.needsLayout = true
        view.needsDisplay = true
    }

    final class HighlightView: NSView {
        var text = ""
        var marks: [Mark] = []
        private(set) var backgrounds: [(rect: NSRect, color: NSColor)] = []
        private let memory: ComposerFieldMemory
        private var moves: [any NSObjectProtocol] = []
        private var colored = false
        /// What `backgrounds` belongs to, for when the editor is gone that they were measured in.
        private var measured: (text: String, size: NSSize)?

        init(memory: ComposerFieldMemory) {
            self.memory = memory
            super.init(frame: .zero)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { follow(nil, nil) }
        }

        override func layout() {
            super.layout()
            if let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor,
               let edited = editor.delegate as? NSTextField, edited.sits(on: self) {
                memory.field = edited
                follow(edited, editor.superview)
            }
            guard let field = memory.field, colored || !marks.isEmpty else { return }
            if let editor = field.currentEditor() as? NSTextView { color(editor) } else { color(field) }
            colored = !marks.isEmpty
        }

        /// The names move without a new text when the field gets narrower or its lines scroll.
        private func follow(_ views: NSView?...) {
            moves.forEach(NotificationCenter.default.removeObserver)
            moves = views.compactMap { $0 }.flatMap { view in
                [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification].map {
                    NotificationCenter.default.addObserver(forName: $0, object: view, queue: nil) { [weak self] _ in
                        MainActor.assumeIsolated { self?.needsDisplay = true }
                    }
                }
            }
        }

        /// Rendering attributes are not part of the text, so what is typed next does not take them on.
        private func color(_ editor: NSTextView) {
            guard editor.string == text, let layout = editor.textLayoutManager, let content = layout.textContentManager else { return }
            layout.removeRenderingAttribute(.foregroundColor, for: content.documentRange)
            for mark in marks {
                guard let range = content.range(mark.range) else { continue }
                layout.addRenderingAttribute(.foregroundColor, value: mark.color, for: range)
            }
            editor.needsDisplay = true
        }

        private func color(_ field: NSTextField) {
            guard field.stringValue == text, field.attributedStringValue.length == text.utf16.count else { return }
            let colors = NSMutableAttributedString(attributedString: field.attributedStringValue)
            for mark in marks { colors.addAttribute(.foregroundColor, value: mark.color, range: NSRange(mark.range)) }
            if !colors.isEqual(to: field.attributedStringValue) { field.attributedStringValue = colors }
        }

        /// By now everything has its size and place, whatever the order it was laid out in.
        override func draw(_ dirtyRect: NSRect) {
            measure()
            for background in backgrounds {
                background.color.withAlphaComponent(background.color.alphaComponent * 0.16).setFill()
                NSBezierPath(roundedRect: background.rect, xRadius: 5, yRadius: 5).fill()
            }
        }

        private func measure() {
            guard !marks.isEmpty, let field = memory.field else { backgrounds = []; return }
            guard let editor = field.currentEditor() as? NSTextView else {
                // The field draws its text where its editor did, unless that was scrolled.
                if measured?.text != text || measured?.size != bounds.size { backgrounds = [] }
                return
            }
            backgrounds = []
            guard editor.string == text, let layout = editor.textLayoutManager, let content = layout.textContentManager else { return }
            let origin = editor.textContainerOrigin, visible = field.convert(field.bounds, to: self)
            layout.ensureLayout(for: content.documentRange)
            for mark in marks {
                guard let range = content.range(mark.range) else { continue }
                layout.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
                    let rect = editor.convert(frame.offsetBy(dx: origin.x, dy: origin.y), to: self)
                        .insetBy(dx: -ComposerMentionHighlight.overhang, dy: 0.5)
                    if frame.width > 0, visible.intersects(rect) { backgrounds.append((rect, mark.color)) }
                    return true
                }
            }
            measured = editor.visibleRect.minY > 0 ? nil : (text, bounds.size)
        }
    }
}

private extension NSTextContentManager {
    func range(_ offsets: Range<Int>) -> NSTextRange? {
        guard let start = location(documentRange.location, offsetBy: offsets.lowerBound),
              let end = location(start, offsetBy: offsets.count) else { return nil }
        return NSTextRange(location: start, end: end)
    }
}
