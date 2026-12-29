import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// The send button takes its room from the field after the first character. The text must then
/// wrap at the narrower width; it used to run on past the visible edge before wrapping.
/// Run it with the other live ChatView tests so their field editors do not compete.
extension MessageListTests {
    @Test func composerWrapsInsideItsVisibleWidth() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        var target: Snowflake?
        for guild in try await service.guilds().flatMap(\.allGuilds) {
            await model.select(scope: .guild(guild.id))
            guard model.screeningPromptGuild == nil else { model.dismissScreeningPrompt(); continue }
            target = try await service.channels(guild: guild.id).first { $0.kind == .text }?.id
            if target != nil { break }
        }
        let channel = try #require(target)
        await model.select(channel: channel)
        model.setDraft("", for: channel) // Drafts persist between runs.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 700, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer { model.setDraft("", for: channel); window.contentView = nil; window.orderOut(nil) }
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
        let container = try #require(editor.textContainer), layout = try #require(editor.layoutManager)
        let before = field.frame.width
        for character in "a message long enough to need a second line in a field this narrow" {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            try await Task.sleep(for: .milliseconds(5))
        }
        try await pump(until: { field.frame.width < before - 30 && abs(container.size.width - field.frame.width) < 1 })
        #expect(field.frame.width < before - 30, "the send button takes room from the field")
        layout.ensureLayout(for: container)
        #expect(layout.usedRect(for: container).maxX <= field.frame.width + 1)
        // Clearing the draft gives the room back.
        editor.selectAll(nil)
        editor.insertText("", replacementRange: editor.selectedRange())
        try await pump(until: { abs(field.frame.width - before) < 1 && abs(container.size.width - before) < 1 })
        #expect(abs(container.size.width - field.frame.width) < 1)
    }
}
