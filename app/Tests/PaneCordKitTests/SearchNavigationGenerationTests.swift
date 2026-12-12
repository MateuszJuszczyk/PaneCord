import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PaneCordKit

private actor HeldSearchNavigationService: DiscordClientService {
    var continuation: CheckedContinuation<Void, Never>?
    var waiting = false
    var jumps: [Snowflake] = []
    func activate(channel: Snowflake?) async {
        guard channel == 3 else { return }
        waiting = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
    func currentUser() async throws -> User { User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0) }
    func guilds() async throws -> [GuildNode] { [] }
    func privateChannels() async throws -> [PrivateChannel] { [PrivateChannel(id: 3, recipients: [])] }
    func channels(guild: Snowflake) async throws -> [Channel] { [] }
    func members(guild: Snowflake) async throws -> [Member] { [] }
    func messages(channel: Snowflake, before: Snowflake?, limit: Int) async throws -> [Message] { [] }
    func messagesAround(channel: Snowflake, message: Snowflake, limit: Int) async throws -> [Message] {
        jumps.append(message)
        return [Message(id: message, channelID: channel, author: try await currentUser(), content: "fixture", timestamp: Date())]
    }
    func sendMessage(channel: Snowflake, draft: MessageDraft) async throws -> Message { throw DiscordServiceError.unknownChannel }
}

@Test func newerSearchResultWinsWhilePriorNavigationIsHeld() async {
    await #expect(processExitsWith: .success) {
        try await exerciseResultMenu()
    }
}

/// Keep AppKit's sheet lifecycle but prohibit application activation and
/// prevent the test windows from ordering themselves over the user's work.
private final class ResultTestWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        if place == .out { super.order(place, relativeTo: otherWin) }
    }
    static func hidden() -> ResultTestWindow {
        let window = ResultTestWindow(contentRect: NSRect(x: -4000, y: -4000, width: 640, height: 480),
                                      styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        return window
    }
}

@MainActor private func exerciseResultMenu() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let service = HeldSearchNavigationService()
    let model = AppModel(service: service, persistsAppearance: false)
    await model.bootstrap()
    let user = User(id: 1, username: "fixture", displayName: "Fixture", avatarHue: 0)
    let first = Message(id: 10, channelID: 3, author: user, content: "first", timestamp: Date())
    let second = Message(id: 11, channelID: 3, author: user, content: "second", timestamp: Date())
    let older = Task { await model.openSearchResult(first) }
    for _ in 0..<1000 { if await service.waiting { break }; await Task.yield() }
    try #require(await service.waiting)
    await model.openSearchResult(second)
    await service.release()
    await older.value
    try #require(await service.jumps == [11])
    try #require(model.selectedTimeline?.contextTarget == 11)

    // Keep the responder chain off screen. Invoke keyDown directly without
    // posting events to the system or starting a menu tracking loop.
    let timeline = try #require(model.selectedTimeline)
    let target = try #require(timeline.focus)
    let window = ResultTestWindow.hidden()
    let list = MessageListController()
    defer { list.dismantle(); window.contentView = nil; window.close() }
    let container = try #require(window.contentView)
    list.scrollView.frame = container.bounds
    container.addSubview(list.scrollView)
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
    container.addSubview(editor)
    let context = RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
    list.update(channelID: 3, items: timeline.items, revision: 1, change: .reload,
                rowContext: context, topInset: 0, bottomInset: 0)
    try #require(window.makeFirstResponder(editor))
    list.focusMessage(target, source: timeline)
    await drainResultFocus()
    try #require(window.firstResponder === list.tableView)
    try #require(!timeline.takeKeyboardTarget(target.token))
    let edit = EditComposerState()
    edit.switchChannel(3)
    list.actions.edit = { [weak window, weak editor] message in
        edit.select(message, channelID: 3)
        window?.makeFirstResponder(editor)
    }
    func performMenuAction(_ key: String) throws {
        let show = try #require(list.tableView.onShowActions)
        defer { list.tableView.onShowActions = show }
        var invocations = 0
        var selected: MessageRowQuickActions?
        list.tableView.onShowActions = {
            invocations += 1
            selected = list.selectedActions()
        }
        let f10 = String(UnicodeScalar(NSEvent.SpecialKey.f10.rawValue)!)
        for repeated in [false, true] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [.shift, .function], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: f10, charactersIgnoringModifiers: f10, isARepeat: repeated, keyCode: 109))
            list.tableView.keyDown(with: event)
        }
        try #require(invocations == 1)
        let actions = try #require(selected)
        try #require(actions.message.id == 11)
        let menu = NSHostingMenu(rootView: actions)
        menu.update()
        let title = LocalizedString.string(key)
        let index = try #require(menu.items.firstIndex { $0.title == title && $0.isEnabled })
        menu.performActionForItem(at: index)
    }
    try performMenuAction("chat.row.edit")
    try #require(edit.message?.id == 11)
    try #require(window.firstResponder === editor)
    try #require(list.selectedActions() == nil)
    try #require(list.tableView.selectionHighlightStyle == .none)
    var changed = second
    changed.content = "edited"
    list.update(channelID: 3, items: Timeline.build([first, changed]), revision: 2, change: .reload,
                rowContext: context, topInset: 0, bottomInset: 0)
    list.actions.finishKeyboardAction(.reactions)
    try #require(window.firstResponder === editor)
    edit.cancel()
    list.actions.finishKeyboardAction(.edit)
    await drainResultFocus()
    try #require(window.firstResponder === list.tableView)
    try #require(list.selectedActions()?.message.id == 11)
    try #require(list.selectedActions()?.message.content == "edited")

    let sheet = ResultTestWindow.hidden()
    defer { sheet.close() }
    var dismissed = false
    list.actions.chooseReaction = { [weak window, weak list] _ in
        guard let window else { return }
        window.beginSheet(sheet) { _ in
            list?.actions.finishKeyboardAction(.reactions)
            dismissed = true
        }
    }
    try performMenuAction("chat.row.moreReactions")
    try #require(window.attachedSheet === sheet)
    try #require(!window.isKeyWindow && !sheet.isKeyWindow)
    window.makeFirstResponder(editor)
    window.endSheet(sheet)
    let deadline = ContinuousClock.now + .seconds(5)
    while !dismissed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
    try #require(dismissed && window.attachedSheet == nil)
    await drainResultFocus()
    try #require(window.firstResponder === list.tableView)
    let updated = try #require(list.selectedActions())
    try #require(window.makeFirstResponder(editor))
    list.actions.finishKeyboardAction(.reactions)
    await drainResultFocus()
    try #require(window.firstResponder === editor)
    list.focusMessage(nil)
    list.focusMessage(target, source: timeline)
    await drainResultFocus()
    try #require(window.firstResponder === editor)

    // A previous menu cannot take focus once its message is gone.
    updated.beginKeyboardAction?(.edit)
    list.update(channelID: 3, items: Timeline.build([first]), revision: 3, change: .reload,
                rowContext: context, topInset: 0, bottomInset: 0)
    list.actions.finishKeyboardAction(.edit)
    await drainResultFocus()
    try #require(window.firstResponder === editor)
    try #require(!window.isVisible)
}

@MainActor private func drainResultFocus() async {
    await withCheckedContinuation { resumed in DispatchQueue.main.async { resumed.resume() } }
}

@Test func closingChatReleasesTheRowsAndAccount() async {
    await #expect(processExitsWith: .success) {
        try await exerciseChatLifetime()
    }
}

@MainActor private func exerciseChatLifetime() async throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    func table(in view: NSView) -> MessageTable? {
        if let result = view as? MessageTable { return result }
        for child in view.subviews {
            if let result = table(in: child) { return result }
        }
        return nil
    }
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    weak var owner: AppModel?
    weak var handlers: RowActions?
    weak var list: MessageTable?
    do {
        let model = AppModel(service: DeepLinkFixture(), persistsAppearance: false,
                             persistsDrafts: false, localStateDefaults: defaults)
        owner = model
        await model.bootstrap()
        let window = ResultTestWindow.hidden()
        let host = NSHostingView(rootView: ChatView().environment(model))
        window.contentView = host
        defer { window.contentView = nil; window.close(); model.retireWindow() }
        for id in [DeepLinkFixture.general, DeepLinkFixture.random] {
            handlers = nil
            await model.select(channel: id)
            let deadline = ContinuousClock.now + .seconds(5)
            repeat {
                host.layoutSubtreeIfNeeded()
                await drainResultFocus()
                list = table(in: host)
                if let controller = list?.delegate as? MessageListController,
                   controller.actions.tagSource === model,
                   controller.items.contains(where: { $0.message?.channelID == id }) {
                    handlers = controller.actions
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            } while ContinuousClock.now < deadline
            try #require(handlers != nil && !window.isVisible)
        }
        let message = try #require(model.selectedTimeline?.messages.first)
        await model.openSearchResult(message)
        let focusDeadline = ContinuousClock.now + .seconds(5)
        while window.firstResponder !== list, ContinuousClock.now < focusDeadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let controller = try #require(list?.delegate as? MessageListController)
        try #require(window.firstResponder === list)
        try #require(controller.selectedActions()?.message.id == message.id)
        try #require(!window.isVisible)
    }
    let deadline = ContinuousClock.now + .seconds(5)
    while (owner != nil || handlers != nil || list != nil), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(list == nil)
    try #require(handlers == nil)
    try #require(owner == nil)
}
