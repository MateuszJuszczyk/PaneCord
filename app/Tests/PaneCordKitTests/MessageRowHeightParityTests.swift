import AppKit
import SwiftUI
import Testing
@testable import PaneCordKit

/// The list sizes each row with an offscreen measuring host. Whatever the drawn row shows must
/// be in that measurement too, or the row's content overflows its table row and is clipped at
/// the top and bottom (the hosting view centres it).
@Suite(.serialized) @MainActor struct MessageRowHeightParityTests {
    private static let author = User(id: 1, username: "alice", displayName: "Alice Smith", avatarHue: 0)

    /// A server-rules message: heading, numbered sub-headings, subtext and an invite link.
    private static let rules = """
        # Regulamin
        ### 1. Po prostu zachowuj się jak człowiek.
          Szanuj innych, nie spamuj i nie obrażaj nikogo.
        -# Dotyczy to też wiadomości prywatnych.
        ### 2. Bez treści NSFW.
          Nie publikuj treści dla dorosłych w żadnym kanale.
        -# Administracja może usunąć wiadomość bez ostrzeżenia.
        https://discord.gg/panecord
        """

    private func message(_ content: String, id: Snowflake = 10) -> Message {
        Message(id: id, channelID: 5, author: Self.author, content: content,
                timestamp: Date(timeIntervalSince1970: 1_685_260_800))
    }

    /// Height the drawn (non-measuring) row needs at `width`.
    private func drawnHeight(_ item: TimelineItem, context: RowContext, actions: RowActions, width: CGFloat) -> CGFloat {
        let host = NSHostingController(rootView: MessageRowView(item: item, context: context, actions: actions))
        return ceil(host.sizeThatFits(in: NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    @Test(arguments: [Density.cozy, .compact])
    func headingRulesWithInviteMeasureWhatTheRowDraws(density: Density) {
        let controller = MessageListController()
        controller.actions.invitePreview = { _ in nil }
        let context = RowContext(density: density, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        for groupStart in [true, false] {
            let item = TimelineItem.message(message(Self.rules), groupStart: groupStart)
            #expect(controller.fastHeight(item, context: context, width: 800) == nil)
            let measured = controller.swiftUIHeight(item, context: context, width: 800)
            let drawn = drawnHeight(item, context: context, actions: controller.actions, width: 800)
            #expect(abs(measured - drawn) <= 1, "\(density) g=\(groupStart): measured=\(measured) drawn=\(drawn)")
        }
    }

    @Test func threadCardIsMeasured() {
        let controller = MessageListController()
        controller.actions.threadCard = { _ in ThreadCardInfo(id: 77, name: "Discussion", messageCount: 4, lastActivity: nil, archived: false) }
        let context = RowContext(density: .cozy, accent: .monochrome, meID: nil, roleColors: [:], displayNames: [:])
        let item = TimelineItem.message(message("Started a thread"), groupStart: true)
        let measured = controller.swiftUIHeight(item, context: context, width: 800)
        let drawn = drawnHeight(item, context: context, actions: controller.actions, width: 800)
        #expect(abs(measured - drawn) <= 1, "measured=\(measured) drawn=\(drawn)")
    }

    private var poll: TimelineItem {
        var asked = message("Vote please")
        let answers = ["Design", "Development"].enumerated().map { index, text in
            Poll.Answer(answerID: UInt64(index + 1), media: Poll.Media(text: text, emoji: nil))
        }
        asked.poll = Poll(question: Poll.Media(text: "What next?", emoji: nil), answers: answers, expiry: nil,
                          allowMultiselect: false, layoutType: 1, results: nil)
        return .message(asked, groupStart: true)
    }

    /// The buttons under a poll come from the actions, which the measuring row once went without.
    @Test func pollButtonsAreMeasured() {
        let controller = MessageListController()
        controller.actions.pollVote = { _, _ in }
        controller.actions.pollEnd = { _ in }
        let context = RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
        let item = poll
        let measured = controller.swiftUIHeight(item, context: context, width: 800)
        let drawn = drawnHeight(item, context: context, actions: controller.actions, width: 800)
        #expect(abs(measured - drawn) <= 1, "measured=\(measured) drawn=\(drawn)")
    }

    /// Discord sends the end of a poll as an ISO 8601 string, which is not for reading.
    @Test func pollEndReadsAsADate() {
        let text = PollView.expiryText("2026-12-29T18:30:00.123+00:00")
        #expect(!text.contains("T18") && text.contains("2026"), "\(text)")
        #expect(PollView.expiryText("later") == "later")
    }

    /// A new chat sets its actions only after the list measured the rows it opened with.
    @Test func rowsGrowWhenTheirActionsArrive() async throws {
        let controller = MessageListController()
        let actions = RowActions()
        controller.actions = actions
        let context = RowContext(density: .cozy, accent: .monochrome, meID: 1, roleColors: [:], displayNames: [:])
        let invite = message("Join https://discord.gg/panecord", id: 11)
        let items = [poll, TimelineItem.message(invite, groupStart: false)]
        controller.update(channelID: 5, items: items, revision: 1, change: .reload, rowContext: context, topInset: 0, bottomInset: 0)
        func heights() -> [CGFloat] { items.indices.map { controller.tableView(controller.tableView, heightOfRow: $0) } }
        let before = heights()

        actions.pollVote = { _, _ in }
        actions.invitePreview = { _ in nil }
        for _ in 0..<500 where heights() == before { try await Task.sleep(for: .milliseconds(10)) }
        for (index, height) in heights().enumerated() {
            #expect(height > before[index], "row \(index)")
            #expect(height == controller.swiftUIHeight(items[index], context: context, width: 700), "row \(index)")
        }
    }
}
