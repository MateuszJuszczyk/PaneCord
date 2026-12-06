import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Sending with Return must leave the composer focused, so the next message needs no click.
/// Lives in the serialized `MessageListTests` suite because its live table bumps the global
/// `PerformanceTrace` counts those tests read.
extension MessageListTests {
    @Test func returnSendsAndKeepsTheComposerFocused() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false)
        await model.bootstrap()
        // A server without rules screening, so the send is accepted.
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
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.orderOut(nil) }
        // Yield the main actor instead of nesting the run loop: a nested run loop runs other
        // suites' main-actor work inside this frame and starves the timing-sensitive ones.
        func pump(until condition: () -> Bool, timeout: Double = 2) async throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        }
        func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
        func key(_ characters: String, _ code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: characters,
                                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
        }
        try await pump(until: { allViews(host).contains { ($0 as? NSTextField)?.placeholderString?.hasPrefix("Message") == true } })
        let field = try #require(allViews(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString?.hasPrefix("Message") == true })
        // Focus it the way a person does, so SwiftUI's focus state (which routes Return) follows.
        let center = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        try await pump(until: { (window.firstResponder as? NSText)?.delegate as? NSTextField === field })
        for (character, code) in [("h", UInt16(4)), ("i", UInt16(34))] { key(character, code) }
        try await pump(until: { model.draft(for: channel) == "hi" })
        #expect(model.draft(for: channel) == "hi")
        key("\r", 36) // Starts a send, which marks the composer busy until it is enqueued.
        // Long enough for the send to start and the composer to settle again.
        let settle = Date().addingTimeInterval(0.4)
        try await pump(until: { Date() >= settle })
        // The field editor (an NSTextView) belongs to the composer while it has focus.
        let responder = window.firstResponder as? NSText
        #expect(responder?.delegate as? NSTextField === field)
    }
}
