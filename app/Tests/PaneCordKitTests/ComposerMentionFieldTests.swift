import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// A mention in the real composer: its field shows the name, and the draft keeps the id.
/// Run it with the other live ChatView tests so their field editors do not compete.
extension MessageListTests {
    @Test func theComposerShowsAMentionAsAName() async throws {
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
        try await pump(until: { composer() != nil && !model.currentMembers.isEmpty })
        let field = try #require(composer())
        window.makeFirstResponder(field)
        try await pump(until: { (window.firstResponder as? NSText)?.delegate as? NSTextField === field })
        let editor = try #require(window.firstResponder as? NSTextView)
        var draft: String { model.draft(for: channel) }
        func type(_ text: String) async throws {
            for character in text {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        /// Long enough for a selection to be drawn, which the next edit then replaces.
        func settle() async throws { try await Task.sleep(for: .milliseconds(200)) }
        func key(_ characters: String, _ code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: characters,
                                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
        }
        func expect(_ shown: String, _ caret: Int, draft expected: String, _ comment: Comment,
                    sourceLocation: SourceLocation = #_sourceLocation) async throws {
            try await pump(until: { editor.string == shown && draft == expected && editor.selectedRange() == NSRange(location: caret, length: 0) })
            #expect(editor.string == shown, comment, sourceLocation: sourceLocation)
            #expect(draft == expected, comment, sourceLocation: sourceLocation)
            #expect(editor.selectedRange() == NSRange(location: caret, length: 0), comment, sourceLocation: sourceLocation)
        }
        func marked() -> [NSRange] {
            guard let layout = editor.textLayoutManager, let content = layout.textContentManager else { return [] }
            var found: [NSRange] = []
            layout.enumerateRenderingAttributes(from: content.documentRange.location, reverse: false) { _, attributes, range in
                if attributes[.foregroundColor] != nil {
                    found.append(NSRange(location: content.offset(from: content.documentRange.location, to: range.location),
                                         length: content.offset(from: range.location, to: range.endLocation)))
                }
                return true
            }
            return found
        }
        let member = try #require(model.currentMembers.first { $0.id != model.currentUser?.id })
        let name = "@" + member.displayName, token = "<@\(member.id)>", length = name.utf16.count

        try await type("yo ")
        model.mention(member.id)
        try await expect("yo \(name) ", 4 + length, draft: "yo \(token) ", "a mention from the profile menu")
        try await pump(until: { marked() == [NSRange(location: 3, length: length)] })
        #expect(marked() == [NSRange(location: 3, length: length)])
        #expect(field.frame.width > 100)

        try await type("hi")
        try await expect("yo \(name) hi", 6 + length, draft: "yo \(token) hi", "typing after it")
        #expect(marked() == [NSRange(location: 3, length: length)], "what is typed next is not colored")
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await type("oh")
        try await expect("ohyo \(name) hi", 2, draft: "ohyo \(token) hi", "typing before it")
        try await pump(until: { marked() == [NSRange(location: 5, length: length)] })
        #expect(marked() == [NSRange(location: 5, length: length)])

        for _ in 0..<4 { editor.moveRight(nil); try await Task.sleep(for: .milliseconds(30)) }
        try await expect("ohyo \(name) hi", 5 + length, draft: "ohyo \(token) hi", "→ steps over the name")
        editor.moveLeft(nil)
        try await expect("ohyo \(name) hi", 5, draft: "ohyo \(token) hi", "← steps over it as well")
        editor.moveRight(nil)
        try await expect("ohyo \(name) hi", 5 + length, draft: "ohyo \(token) hi", "and → again")
        key("\u{7F}", 51)
        try await expect("ohyo  hi", 5, draft: "ohyo  hi", "⌫ takes the whole name")
        #expect(marked().isEmpty)
        editor.insertText(name, replacementRange: editor.selectedRange())
        try await expect("ohyo \(name) hi", 5 + length, draft: "ohyo \(token) hi", "and pasted back it is a mention again")
        try await settle()
        // The same without the key, as a menu or another tool would.
        editor.deleteBackward(nil)
        try await expect("ohyo  hi", 5, draft: "ohyo  hi", "deleting into the name takes all of it")

        editor.insertText("\(name), \(token)", replacementRange: editor.selectedRange())
        try await expect("ohyo \(name), \(name) hi", 7 + 2 * length, draft: "ohyo \(token), \(token) hi", "pasted as a name and as an id")
        editor.setSelectedRange(NSRange(location: 7 + length, length: length))
        try await settle()
        try await type("@")
        try await expect("ohyo \(name), @ hi", 8 + length, draft: "ohyo \(token), @ hi", "typing over the selected name")

        // A letter put together from several keys stays open until it is done.
        editor.setMarkedText("´", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(150))
        #expect(editor.hasMarkedText())
        editor.insertText("é", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await expect("ohyo \(name), @é hi", 9 + length, draft: "ohyo \(token), @é hi", "a dead key next to a name")
        try await settle()
        editor.deleteBackward(nil)
        try await expect("ohyo \(name), @ hi", 8 + length, draft: "ohyo \(token), @ hi", "and deleted again")

        // The list of names follows the caret, not the end of the text.
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try await settle()
        try await type("@" + member.user.username.prefix(4))
        key("\t", 48)
        try await expect("\(name) ohyo \(name), @ hi", length + 1, draft: "\(token) ohyo \(token), @ hi", "a name accepted in front of other text")
    }
}
