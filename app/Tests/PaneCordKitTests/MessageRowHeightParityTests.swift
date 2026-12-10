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

    private func message(_ content: String) -> Message {
        Message(id: 10, channelID: 5, author: Self.author, content: content,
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
}
