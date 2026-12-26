import Testing
@testable import PaneCordKit

@MainActor
struct ShutdownTimeoutTests {
    @Test func slowShutdownStopsWaitingAtDeadline() async {
        let retiring = Task { try? await Task.sleep(for: .seconds(3)); return }
        defer { retiring.cancel() }
        let elapsed = await ContinuousClock().measure {
            await AppSession.waitForShutdown(retiring, timeout: .seconds(1.5))
        }
        #expect(elapsed >= .seconds(1.5))
        #expect(elapsed < .seconds(2.5))
        #expect(!retiring.isCancelled)
    }

    @Test func quickShutdownFinishesBeforeReturn() async {
        var leftVoice = false
        let retiring = Task {
            try? await Task.sleep(for: .milliseconds(50))
            leftVoice = true
        }
        let elapsed = await ContinuousClock().measure {
            await AppSession.waitForShutdown(retiring, timeout: .seconds(1.5))
        }
        #expect(leftVoice)
        #expect(elapsed < .seconds(1))
    }
}
