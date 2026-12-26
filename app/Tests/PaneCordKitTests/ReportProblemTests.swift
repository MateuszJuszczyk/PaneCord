import Foundation
import Testing
@testable import PaneCordKit

struct ReportProblemTests {
    @Test func privateDataStaysOutOfDiagnostics() {
        let events = Diagnostics.eventLines("""
        [{"rel_ms":1,"phase":"gateway","transport":"external","close":"","queue_len":0,
          "outcome":"started","token":"secret-token","username":"private-account",
          "user_id":"123456789012345678","channel_id":"987654321098765432",
          "content":"private message","path":"/Users/private-home","proxy":"https://proxy.invalid"},
         {"rel_ms":2,"phase":"gateway","transport":"external","close":"","queue_len":0,
          "outcome":"secret-token"}]
        """)
        let preview = Diagnostics(build: "1.2", client: "desktop", system: "26", language: "pl",
                                 signedIn: true, gateway: "connected", proxy: .http, usage: nil)
            .preview(events: events)
        #expect(preview == """
        PaneCord: 1.2
        Client identity: desktop
        macOS: 26
        Language: pl
        Signed in: yes
        Gateway: connected
        Proxy: http
        +1ms gateway external started
        """)
    }

    @MainActor @Test func formContainsOnlyTheTemplate() {
        let form = ReportProblemView.form
        #expect(URLOpenPolicy.decide(form) == .open(form))
        #expect(form.absoluteString == "https://github.com/MateuszJuszczyk/PaneCord/issues/new?template=bug.md")
    }
}
