import Testing
@testable import PaneCordKit

@MainActor
struct ShutdownTimeoutTests {
    // The full suite can keep the main actor busy for seconds, so the upper bounds sit far
    // from both the deadline and the task that must not be waited for.
    @Test func slowShutdownStopsWaitingAtDeadline() async {
        let retiring = Task { try? await Task.sleep(for: .seconds(120)); return }
        defer { retiring.cancel() }
        let elapsed = await ContinuousClock().measure {
            await AppSession.waitForShutdown(retiring, timeout: .seconds(1.5))
        }
        #expect(elapsed >= .seconds(1.5))
        #expect(elapsed < .seconds(60))
        #expect(!retiring.isCancelled)
    }

    @Test func quickShutdownFinishesBeforeReturn() async {
        var leftVoice = false
        let retiring = Task {
            try? await Task.sleep(for: .milliseconds(50))
            leftVoice = true
        }
        let elapsed = await ContinuousClock().measure {
            await AppSession.waitForShutdown(retiring, timeout: .seconds(120))
        }
        #expect(leftVoice)
        #expect(elapsed < .seconds(60))
    }
}
