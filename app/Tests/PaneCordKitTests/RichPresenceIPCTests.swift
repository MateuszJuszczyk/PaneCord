import Foundation
import Testing
@testable import PaneCordKit

/// The Rich Presence IPC toggle: on by default per account, remembered per account,
/// and driving the core server start/stop through the service.
@MainActor @Suite struct RichPresenceIPCTests {
    private func suite() -> UserDefaults {
        UserDefaults(suiteName: "RichPresenceIPCTests-\(UUID().uuidString)")!
    }

    @Test func aNewAccountStartsTheServerByDefault() async {
        var calls: [Bool] = []
        let ipc = RichPresenceIPC(defaults: suite()) { enabled in
            calls.append(enabled)
            return enabled ? "/tmp/discord-ipc-0" : nil
        }
        await ipc.configure(account: 42)
        #expect(ipc.enabled)
        #expect(ipc.socketPath == "/tmp/discord-ipc-0")
        #expect(ipc.errorMessage == nil)
        #expect(calls == [true])
    }

    @Test func turningItOffPersistsAndStops() async {
        let defaults = suite()
        var calls: [Bool] = []
        let ipc = RichPresenceIPC(defaults: defaults) { enabled in
            calls.append(enabled)
            return enabled ? "/tmp/discord-ipc-0" : nil
        }
        await ipc.configure(account: 42)
        await ipc.setEnabled(false)
        #expect(!ipc.enabled)
        #expect(ipc.socketPath == nil)
        #expect(defaults.bool(forKey: "richPresenceIPC.42") == false)
        #expect(calls == [true, false])

        // A fresh store for the account reads the remembered choice and stays stopped.
        let again = RichPresenceIPC(defaults: defaults) { enabled in
            calls.append(enabled)
            return enabled ? "/tmp/discord-ipc-0" : nil
        }
        await again.configure(account: 42)
        #expect(!again.enabled)
        #expect(again.socketPath == nil)
        #expect(calls == [true, false])
    }

    @Test func accountRefreshAndSignOutDuringSwitchCannotRestartTheListener() async throws {
        var calls: [Bool] = []
        var resume: CheckedContinuation<Void, Never>?
        let ipc = RichPresenceIPC(defaults: nil) { enabled in
            calls.append(enabled)
            if calls == [true, false] { await withCheckedContinuation { resume = $0 } }
            return enabled ? "fixture" : nil
        }
        await ipc.configure(account: 1)
        await ipc.configure(account: 1)
        #expect(calls == [true])
        let switching = Task { await ipc.configure(account: 2) }
        let deadline = ContinuousClock.now + .seconds(2)
        while resume == nil && ContinuousClock.now < deadline { await Task.yield() }
        let release = try #require(resume)
        await ipc.configure(account: nil)
        release.resume()
        await switching.value
        #expect(!ipc.enabled)
        #expect(ipc.socketPath == nil)
        #expect(calls == [true, false, false])
    }

    @Test func signingOutStopsTheServer() async {
        var calls: [Bool] = []
        let ipc = RichPresenceIPC(defaults: suite()) { enabled in
            calls.append(enabled)
            return enabled ? "/tmp/discord-ipc-0" : nil
        }
        await ipc.configure(account: 42)
        await ipc.configure(account: nil)
        #expect(ipc.socketPath == nil)
        #expect(calls.last == false)
    }

    @Test func aStartFailureIsReportedNotHidden() async {
        let ipc = RichPresenceIPC(defaults: suite()) { enabled in
            if enabled { throw DiscordServiceError.sendFailed("no free IPC socket") }
            return nil
        }
        await ipc.configure(account: 42)
        #expect(ipc.enabled)
        #expect(ipc.socketPath == nil)
        #expect(ipc.errorMessage != nil)
    }

    @Test func theMockRecordsIPCRequests() async throws {
        let mock = MockDiscordClient()
        #expect(try await mock.setRichPresenceIPC(enabled: true) == "/tmp/discord-ipc-0")
        #expect(try await mock.setRichPresenceIPC(enabled: false) == nil)
        #expect(await mock.richPresenceIPCRequests == [true, false])
    }

    @Test func theModelWiresTheControllerToTheService() async {
        let mock = MockDiscordClient()
        let model = AppModel(service: mock, persistsAppearance: false)
        await model.bootstrap()
        // The controller is configured from an unstructured task on account changes,
        // so wait briefly for the mock to see the start.
        var attempts = 0
        while attempts < 50, await mock.richPresenceIPCRequests.isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
            attempts += 1
        }
        #expect(model.richPresenceIPC?.enabled == true)
        #expect(await mock.richPresenceIPCRequests.contains(true))
    }
}
