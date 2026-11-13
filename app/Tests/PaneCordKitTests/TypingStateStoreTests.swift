import Foundation
import Testing
@testable import PaneCordKit

@MainActor struct TypingStateStoreTests {
    @Test func pulsesExpireAndClearIndependently() {
        let store = TypingStateStore()
        store.pulse([1, 2, 2, 3], excluding: 1)
        #expect(store.ids == [2, 3])
        store.remove(2)
        #expect(store.ids == [3])
        store.expire(at: ContinuousClock().now.advanced(by: .seconds(10)))
        #expect(store.ids.isEmpty)
        store.pulse([4], excluding: nil)
        store.reset()
        #expect(store.ids.isEmpty)
    }
}
