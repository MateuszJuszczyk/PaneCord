import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// The wheel of message actions around the pointer, driven through its own steps: no events are
/// made, and it opens over an off-screen window.
@Suite(.serialized) @MainActor struct MessageActionWheelTests {
    /// The wheel belongs to the window in use, which a window of a test never is.
    private final class ActiveWindow: NSWindow { override var isKeyWindow: Bool { true } }

    @MainActor private final class Hosted {
        let wheel = MessageActionWheel()
        let window = ActiveWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 400, height: 400), styleMask: .borderless, backing: .buffered, defer: false)
        var performed: [String] = []
        lazy var pointer = middle
        var middle: NSPoint { window.convertPoint(toScreen: NSPoint(x: 200, y: 200)) }
        var time: TimeInterval = 100

        init(_ ids: [String] = ["top", "right", "bottom", "left"]) {
            window.isReleasedWhenClosed = false
            wheel.view = window.contentView
            wheel.pointer = { [weak self] in self?.pointer ?? .zero }
            wheel.now = { [weak self] in self?.time ?? 0 }
            wheel.isMouseDown = { false }
            wheel.actions = { [weak self] _ in
                ids.map { id in MessageQuickAction(id: id, symbol: "circle") { self?.performed.append(id) } }
            }
        }
        func close() { wheel.uninstall(); window.close() }
        func holdShift() async throws {
            wheel.shift(true, at: NSPoint(x: 200, y: 200))
            try await Task.sleep(for: MessageActionWheel.windUp + .milliseconds(150))
        }
        /// Moves the pointer from the middle, with y going up like on the screen.
        func move(_ x: CGFloat, _ y: CGFloat) {
            pointer = NSPoint(x: middle.x + x, y: middle.y + y)
            wheel.track()
        }
    }

    @Test func directionsChooseTheActionDrawnThere() {
        for count in 1...10 {
            let geometry = WheelGeometry(count: count)
            for index in 0..<count {
                #expect(geometry.index(at: geometry.position(index)) == index)
                // A little outside the wheel still counts, and far away nothing does.
                let far = geometry.position(index)
                #expect(geometry.index(at: CGSize(width: far.width * 1.7, height: far.height * 1.7)) == index)
                #expect(geometry.index(at: CGSize(width: far.width * 4, height: far.height * 4)) == nil)
            }
            #expect(geometry.index(at: CGSize(width: 5, height: -5)) == nil)
        }
        #expect(WheelGeometry(count: 0).index(at: CGSize(width: 90, height: 0)) == nil)
        #expect(WheelGeometry(count: 4).position(0).height < 0)
    }

    @Test func lettingGoOfShiftPerformsTheChosenAction() {
        let hosted = Hosted()
        defer { hosted.close() }
        #expect(hosted.wheel.open(at: NSPoint(x: 200, y: 200)))
        #expect(hosted.window.childWindows?.count == 1)
        hosted.move(0, 80)
        #expect(hosted.wheel.model?.chosen == 0)
        hosted.move(80, 0)
        #expect(hosted.wheel.model?.chosen == 1)
        hosted.wheel.shift(false, at: .zero)
        #expect(hosted.performed == ["right"])
        #expect(!hosted.wheel.isOpen && hosted.window.childWindows?.isEmpty != false)
        hosted.wheel.shift(false, at: .zero)
        #expect(hosted.performed == ["right"])
    }

    @Test func theMiddleAndEscapeDoNothing() {
        let hosted = Hosted()
        defer { hosted.close() }
        hosted.wheel.open(at: NSPoint(x: 200, y: 200))
        hosted.move(0, 80)
        hosted.move(3, 3)
        hosted.wheel.finish()
        #expect(hosted.performed.isEmpty && !hosted.wheel.isOpen)
        hosted.wheel.open(at: NSPoint(x: 200, y: 200))
        hosted.move(-80, 0)
        #expect(hosted.wheel.key(isEscape: true))
        #expect(hosted.performed.isEmpty && !hosted.wheel.isOpen)
        #expect(!hosted.wheel.key(isEscape: true))
    }

    @Test func shiftHasToBeHeldUntilTheRingIsFull() async throws {
        let hosted = Hosted()
        defer { hosted.close() }
        hosted.wheel.shift(true, at: NSPoint(x: 200, y: 200))
        #expect(hosted.wheel.isWindingUp && !hosted.wheel.isOpen)
        // Nothing can be chosen yet, so letting go early does nothing.
        hosted.move(80, 0)
        hosted.wheel.shift(false, at: .zero)
        #expect(!hosted.wheel.isWindingUp && hosted.performed.isEmpty)
        try await Task.sleep(for: MessageActionWheel.windUp + .milliseconds(150))
        #expect(!hosted.wheel.isOpen)
        hosted.move(0, 0)
        try await hosted.holdShift()
        #expect(hosted.wheel.isOpen)
        #expect(hosted.window.childWindows?.count == 1)
    }

    @Test func whoeverIsTypingKeepsShift() async throws {
        let hosted = Hosted()
        defer { hosted.close() }
        // A capital letter soon after another key.
        #expect(!hosted.wheel.key(isEscape: false))
        hosted.time += 1
        hosted.wheel.shift(true, at: NSPoint(x: 200, y: 200))
        #expect(!hosted.wheel.isWindingUp)
        hosted.wheel.shift(false, at: .zero)
        // The first letter after a pause ends the ring and still reaches the composer.
        hosted.time += 5
        hosted.wheel.shift(true, at: NSPoint(x: 200, y: 200))
        #expect(hosted.wheel.isWindingUp)
        #expect(!hosted.wheel.key(isEscape: false))
        #expect(!hosted.wheel.isWindingUp)
        try await Task.sleep(for: MessageActionWheel.windUp + .milliseconds(150))
        #expect(!hosted.wheel.isOpen)
        // And while Shift is the key to talk, it does nothing else.
        hosted.time += 5
        hosted.wheel.isSuspended = { true }
        hosted.wheel.shift(true, at: NSPoint(x: 200, y: 200))
        #expect(!hosted.wheel.isWindingUp)
    }

    @Test func aClickElsewhereOnlyClosesIt() {
        let hosted = Hosted()
        defer { hosted.close() }
        hosted.wheel.open(at: NSPoint(x: 200, y: 200))
        hosted.move(WheelGeometry.outer + 10, 0)
        #expect(!hosted.wheel.click())
        #expect(!hosted.wheel.isOpen && hosted.performed.isEmpty)
        hosted.wheel.open(at: NSPoint(x: 200, y: 200))
        // The last tick may be older than where the pointer is by now.
        hosted.pointer = NSPoint(x: hosted.middle.x, y: hosted.middle.y - 80)
        #expect(hosted.wheel.click())
        #expect(hosted.performed == ["bottom"])
    }

    @Test func nothingOpensWithoutActions() {
        let hosted = Hosted([])
        defer { hosted.close() }
        #expect(!hosted.wheel.open(at: NSPoint(x: 200, y: 200)))
        #expect(!hosted.wheel.isOpen)
    }

    @Test func shiftCountsOnlyAlone() {
        #expect(MessageActionWheel.isShiftAlone(.shift))
        #expect(MessageActionWheel.isShiftAlone([.shift, .capsLock]))
        #expect(!MessageActionWheel.isShiftAlone([.shift, .command]))
        #expect(!MessageActionWheel.isShiftAlone([]))
    }

    /// The bar and the wheel offer the same things, and only what is possible for the message.
    @Test func actionsFollowTheMessageAndThePermissions() {
        let me = User(id: 1, username: "me", displayName: "Me", avatarHue: 0), other = User(id: 2, username: "other", displayName: "Other", avatarHue: 0)
        let context = RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
        func ids(_ author: User) -> [String] {
            MessageQuickAction.available(for: Message(id: 1, channelID: 9, author: author, content: "text", timestamp: .now), context: context, actions: RowActions())
                .map(\.id)
        }
        #expect(ids(me).contains("chat.row.edit") && ids(me).last == "chat.common.deleteMessage")
        #expect(ids(other).contains("chat.row.reply"))
        #expect(!ids(other).contains("chat.row.edit") && !ids(other).contains("chat.common.deleteMessage"))
    }
}
