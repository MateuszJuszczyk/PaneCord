import Foundation
import Testing
@testable import PaneCordKit

@Suite @MainActor struct MessageDeletionTests {
    @Test func shiftDeletesWithoutAsking() {
        let actions = RowActions()
        var asked = 0, deleted = 0
        actions.delete = { _ in asked += 1 }
        let message = Message(id: 1, channelID: 9, author: User(id: 1, username: "me", displayName: "Me", avatarHue: 0), content: "text", timestamp: .now)
        // A view that cannot delete at once still asks.
        actions.clickedDelete(message, shift: true)
        #expect(asked == 1)
        actions.deleteAtOnce = { _ in deleted += 1 }
        actions.clickedDelete(message, shift: false)
        #expect(asked == 2 && deleted == 0)
        actions.clickedDelete(message, shift: true)
        #expect(asked == 2 && deleted == 1)
    }
}
