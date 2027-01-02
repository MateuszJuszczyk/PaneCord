import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// ⌘Z changed what the composer shows but not the draft, so Return sent the text from before.
/// Run it with the other live ChatView tests so their field editors do not compete.
extension MessageListTests {
    @Test func undoInTheComposerChangesTheDraftAsWell() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
        await model.select(scope: .guild(guild))
        let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text && $0.name == "general" }?.id)
        await model.select(channel: channel)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.orderOut(nil) }
        func pump(until condition: () -> Bool, timeout: Double = 3) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }
        func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
        func composer() -> NSTextField? {
            allViews(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString?.hasPrefix("Message") == true }
        }
        try await pump(until: { composer() != nil })
        let field = try #require(composer())
        window.makeFirstResponder(field)
        try await pump(until: { (window.firstResponder as? NSText)?.delegate as? NSTextField === field })
        let editor = try #require(window.firstResponder as? NSTextView)
        func expect(_ text: String, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await pump(until: { editor.string == text && model.draft(for: channel) == text })
            #expect(editor.string == text, comment, sourceLocation: sourceLocation)
            #expect(model.draft(for: channel) == text, comment, sourceLocation: sourceLocation)
        }
        editor.insertText("good morning", replacementRange: editor.selectedRange())
        try await expect("good morning", "typed")
        editor.selectAll(nil)
        try await Task.sleep(for: .milliseconds(60))
        editor.deleteBackward(nil)
        try await expect("", "deleted")
        NSApp.sendAction(Selector(("undo:")), to: window, from: nil)
        try await expect("good morning", "⌘Z")
        NSApp.sendAction(Selector(("redo:")), to: window, from: nil)
        try await expect("", "⇧⌘Z")

        // Undo stays in its channel, or it would bring the text of one into another.
        editor.insertText("only for here", replacementRange: editor.selectedRange())
        try await expect("only for here", "typed again")
        let other = try #require(try await service.channels(guild: guild).first { $0.kind == .text && $0.id != channel }?.id)
        await model.select(channel: other)
        try await pump(until: { composer()?.stringValue == "" })
        try await Task.sleep(for: .milliseconds(200))
        let next = try #require(composer())
        // Focus stays in the composer when the channel changes, and with it what can be undone.
        if (window.firstResponder as? NSText)?.delegate as? NSTextField !== next { window.makeFirstResponder(next) }
        NSApp.sendAction(Selector(("undo:")), to: window, from: nil)
        try await Task.sleep(for: .milliseconds(200))
        #expect(composer()?.stringValue == "")
        #expect(model.draft(for: other) == "")
        #expect(model.draft(for: channel) == "only for here")
    }
}
