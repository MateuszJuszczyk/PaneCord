import Testing
@testable import PaneCordKit

@MainActor @Suite struct AuditLogColourTests {
    @Test func anAuditLogColourIsShownAsPeopleWriteIt() {
        #expect(AuditLogView.shown("3447003", key: "color") == "#3498DB")
        #expect(AuditLogView.shown("0", key: "color") == nil)
        #expect(AuditLogView.shown("3447003", key: "position") == "3447003")
    }
}
