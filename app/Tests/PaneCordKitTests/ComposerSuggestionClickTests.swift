import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Composer suggestions float over the message `NSTableView`. A click on a suggestion row must
/// reach the row, not the table drawn underneath it. This lives in the serialized
/// `MessageListTests` suite: its live table would otherwise bump the global `PerformanceTrace`
/// counts while those tests read them.
extension MessageListTests {
    private func pumpWindow(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    private func allViews(in root: NSView) -> [NSView] { [root] + root.subviews.flatMap { allViews(in: $0) } }
    private func hitsTable(_ view: NSView?) -> Bool {
        var current = view
        while let v = current { if v is NSTableView { return true }; current = v.superview }
        return false
    }

    private func click(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        window.sendEvent(event)
    }

    @Test func clickingASuggestionOverTheMessagesAcceptsIt() async throws {
        let service = MockDiscordClient()
        let model = AppModel(service: service, persistsAppearance: false, persistsDrafts: false)
        await model.bootstrap()
        let guild = try #require(try await service.guilds().first?.allGuilds.first?.id)
        await model.select(scope: .guild(guild))
        let channel = try #require(try await service.channels(guild: guild).first { $0.kind == .text && $0.name == "general" }?.id)
        await model.select(channel: channel)
        await model.loadApplicationCommands(channel: channel, guild: guild)
        // An off-screen window: nothing is shown and focus stays with the user.
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 760), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        window.orderBack(nil)
        defer { window.contentView = nil; window.orderOut(nil) }
        pumpWindow(1.5)
        let field = try #require(allViews(in: host).compactMap { $0 as? NSTextField }.first { $0.placeholderString?.hasPrefix("Message") == true })
        let table = try #require(allViews(in: host).first { $0 is NSTableView })
        let tableFrame = table.enclosingScrollView.map { $0.convert($0.bounds, to: nil) } ?? table.convert(table.bounds, to: nil)
        // `hitTest` takes a point in the receiver's superview, which for the content view is window space.
        let frameView = try #require(host.superview)
        func hit(_ point: NSPoint) -> NSView? { frameView.hitTest(frameView.convert(point, from: nil)) }
        // The strip of the message list right above the floating composer's bottom inset:
        // suggestions open over it (above the composer + typing indicator).
        let fieldFrame = field.convert(field.bounds, to: nil)
        let aboveComposer = max(tableFrame.minY + 2, fieldFrame.maxY + 56)
        let band = stride(from: aboveComposer, through: aboveComposer + 56, by: 4).map { NSPoint(x: tableFrame.minX + 60, y: $0) }
        #expect(band.allSatisfy { hitsTable(hit($0)) })

        window.makeFirstResponder(field)
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            window.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, characters: "/",
                                              charactersIgnoringModifiers: "/", isARepeat: false, keyCode: 44)!)
        }
        pumpWindow(1.0)
        // The suggestions hang above the composer, so their top row (`/poll`) overlaps the list.
        let row = try #require(band.first { !hitsTable(hit($0)) })
        let target = try #require(hit(row))
        try #require(!hitsTable(target) && !(target is NSTextField) && !(target is NSTextView))
        click(.leftMouseDown, at: row, in: window)
        click(.leftMouseUp, at: row, in: window)
        pumpWindow(0.5)
        #expect(model.draft(for: channel).hasPrefix("/poll"))
    }
}
