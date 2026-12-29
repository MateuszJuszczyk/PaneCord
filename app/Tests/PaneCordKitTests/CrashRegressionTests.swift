import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// Each of these ended the process before its fix; crash reports of 0.2.0-beta.1 showed all three.
@MainActor @Suite(.serialized) struct CrashRegressionTests {
    /// Characters outside ASCII take more bytes than UTF-16 units, so a caret beyond the draft
    /// could still compare as inside it.
    @Test func aCaretAheadOfADraftWithAccentsIsIgnored() {
        let draft = "ščž", typed = ("ščž še" as NSString) as String
        for offset in 0...6 {
            var input = ComposerInput()
            let caret = String.Index(utf16Offset: offset, in: typed)
            input.select(TextSelection(insertionPoint: caret), in: draft, context: "compose")
            #expect(input.caretOffset(in: draft, context: "compose") == (offset <= 3 ? offset : nil))
        }
    }

    /// The keyboard ring stood on a row the next channel does not have.
    @Test func openingAShorterChannelDropsTheKeyboardRing() {
        func items(_ count: Int, channel: Snowflake) -> [TimelineItem] {
            let author = User(id: 1, username: "synthetic", displayName: "Synthetic", avatarHue: 0)
            return Timeline.build((1...count).map {
                Message(id: Snowflake($0), channelID: channel, author: author, content: "row", timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 60))
            })
        }
        let controller = MessageListController()
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        controller.scrollView.tile()
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        controller.update(channelID: 9, items: items(60, channel: 9), revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        let table = controller.tableView
        table.onFocusChange?(true)
        table.onNavigate?(.end)
        #expect(table.selectedRow > 40)
        controller.update(channelID: 10, items: items(3, channel: 10), revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        #expect(table.selectedRow == -1)
        #expect(table.numberOfRows < 10)
    }

    @Observable final class Account { var model: AppModel? }
    struct Root: View {
        let account: Account
        var body: some View { SettingsView.root(model: account.model) }
    }

    /// The settings window is built ahead of time, so signing out reaches it even when closed.
    @Test func signingOutWithSettingsPreparedKeepsRunning() async throws {
        let account = Account()
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        account.model = model
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 780, height: 540), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Root(account: account))
        window.orderBack(nil)
        defer { window.contentView = nil; window.orderOut(nil) }
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(300))
            account.model = nil
            try await Task.sleep(for: .milliseconds(300))
            account.model = model
        }
    }
}
