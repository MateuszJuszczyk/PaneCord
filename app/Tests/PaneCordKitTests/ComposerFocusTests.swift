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
        // A DM: the mock server gates sending behind its rules screening.
        await model.select(scope: .home)
        let channel = try #require(model.privateChannels.first { !$0.isGroup }?.id)
        await model.select(channel: channel)
        model.setDraft("", for: channel) // Drafts persist between runs.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.orderOut(nil) }
        func pump(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func allViews(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(allViews) }
        func key(_ characters: String, _ code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: characters,
                                                  charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            }
        }
        pump(1.5)
        let field = try #require(allViews(host).compactMap { $0 as? NSTextField }.first { $0.placeholderString?.hasPrefix("Message") == true })
        // Focus it the way a person does, so SwiftUI's focus state (which routes Return) follows.
        let center = field.convert(NSPoint(x: field.bounds.midX, y: field.bounds.midY), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        pump(0.3)
        for (character, code) in [("h", UInt16(4)), ("i", UInt16(34))] { key(character, code) }
        pump(0.3)
        #expect(model.draft(for: channel) == "hi")
        key("\r", 36) // Starts a send, which marks the composer busy until it is enqueued.
        pump(1.0)
        // The field editor (an NSTextView) belongs to the composer while it has focus.
        let responder = window.firstResponder as? NSText
        #expect(responder?.delegate as? NSTextField === field)
    }
}
