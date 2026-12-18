import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct JavaScriptPluginTests {
    let context = PluginChannelContext(channelID: 10, guildID: 20, premiumType: 0, permissions: .all)

    /// Writes one plugin folder and returns a host that loaded it, with the plugin enabled.
    private func install(_ script: String, id: String = "sample", settings: String = "[]") -> PluginHost {
        let root = makeTemporaryDirectory()
        let folder = root.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = #"{"id":"\#(id)","name":"Sample","description":"d","author":"me","version":"1.0","settings":\#(settings)}"#
        try? manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? script.write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        host.setEnabled(id, true)
        return host
    }

    @Test func stopDuringQueuedStartupDiscardsOldHooks() async throws {
        let host = install("let n = 0; module.exports.onSend = () => String(++n);")
        let starts = host.starts(for: "sample")
        starts.queue.suspend()
        let switching = Task { @MainActor in
            host.clearAccountData()
            host.resumeAccountScripts()
            starts.queue.resume()
        }
        let first = await host.prepareSend(OutgoingMessage(content: "old"), context: context)
        await switching.value
        #expect(first == nil)
        async let a = host.prepareSend(OutgoingMessage(content: "a"), context: context)
        async let b = host.prepareSend(OutgoingMessage(content: "b"), context: context)
        let values = await [a?.content, b?.content]
        #expect(Set(values.compactMap { $0 }) == ["1", "2"])
    }

    @Test func timedOutStartupKeepsItsSlotUntilTheQueueReturns() async throws {
        let url = makeTemporaryDirectory().appendingPathComponent("main.js")
        try "PaneCord.log('wait')".write(to: url, atomically: true, encoding: .utf8)
        let starts = EngineStarts()
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        do {
            _ = try await starts.make(url: url, onSet: { _, _ in }, onLog: { _ in
                _ = gate.wait(timeout: .now() + 8)
            })
            Issue.record("Startup should time out")
        } catch { #expect(error as? JavaScriptPluginError == .timedOut) }
        try "module.exports.onEdit = () => 'ok'".write(to: url, atomically: true, encoding: .utf8)
        let replacement = try await starts.make(url: url, onSet: { _, _ in }, onLog: { _ in })
        do {
            _ = try await starts.make(url: url, onSet: { _, _ in }, onLog: { _ in })
            Issue.record("A third live engine should be refused")
        } catch { #expect(error as? JavaScriptPluginError == .timedOut) }
        #expect(replacement.hooks.contains("onEdit"))
    }

    @Test func burstBoundsPendingContentAndRetriesEvictedRows() async throws {
        let host = install("module.exports.renderContent = text => text + '!';")
        _ = await host.prepareEdit("wait", context: context)
        let plugin = try #require(host.script("sample"))
        let content = String(repeating: "x", count: 512)
        func row(_ id: Snowflake) -> Message {
            Message(id: id, channelID: 10, author: User(id: 3, username: "u", displayName: "u", avatarHue: 0),
                    content: content, timestamp: Date())
        }
        let before = ProcessFootprint.currentBytes()
        for id in 1...2_000 { _ = host.displayMessage(row(Snowflake(id))) }
        let pending = plugin.displayInFlight
        let bytes = plugin.queuedContentBytes
        let after = ProcessFootprint.currentBytes()
        #expect(pending == JavaScriptPlugin.displayLimit)
        #expect(bytes == JavaScriptPlugin.displayLimit * 512)
        let start = ContinuousClock.now
        for _ in 0..<500 where plugin.displayInFlight > 0 { try await Task.sleep(for: .milliseconds(5)) }
        print("Plugin burst: 2000 draws, pending", pending, "UTF-8 bytes", bytes,
              "process footprint before/after", before, after, "drain", start.duration(to: .now))
        #expect(plugin.displayInFlight == 0)
        #expect(host.landedDisplayMessageIDs.contains(2_000))
        #expect(!host.landedDisplayMessageIDs.contains(2))
        #expect(host.displayMessage(row(2)).content == content)
        for _ in 0..<100 where plugin.displayInFlight > 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(host.displayMessage(row(2)).content == content + "!")
        _ = host.displayMessage(row(3))
        host.clearAccountData()
        #expect(plugin.displayInFlight == 0)
        #expect(host.landedDisplayMessageIDs.isEmpty)
    }

    @Test func switchingAccountsRecreatesScriptGlobals() async {
        let host = install("""
        let previous = "fresh";
        module.exports.onSend = function (message) {
            const result = previous;
            previous = message.content;
            return result;
        };
        """)
        #expect(await host.prepareSend(OutgoingMessage(content: "A"), context: context)?.content == "fresh")
        #expect(await host.prepareSend(OutgoingMessage(content: "B"), context: context)?.content == "A")
        host.clearAccountData()
        host.setEnabled("sample", false)
        host.setEnabled("sample", true)
        #expect(await host.prepareSend(OutgoingMessage(content: "between"), context: context)?.content == "between")
        host.clearAccountData()
        host.resumeAccountScripts()
        #expect(await host.prepareSend(OutgoingMessage(content: "C"), context: context)?.content == "fresh")
    }

    @Test func sendAndEditHooksRewriteContentWithSettings() async {
        let host = install("""
        module.exports.onSend = function (message, context) {
            return message.content + PaneCord.settings.get("suffix") + (context.guildId === "20" ? "#" : "?");
        };
        module.exports.onEdit = function (message) { return { content: message.content.toUpperCase() }; };
        """, settings: #"[{"key":"suffix","type":"string","title":"Suffix","default":"!"}]"#)
        #expect(host.entries.first?.error == nil)
        #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi!#")
        #expect(await host.prepareEdit("loud", context: context) == "LOUD")
        host.setSetting(pluginID: "sample", key: "suffix", value: .string("?!"))
        #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi?!#")
    }

    @Test func scriptCanCancelAndStoreSettings() async {
        let host = install("""
        module.exports.onSend = function (message) {
            PaneCord.settings.set("count", PaneCord.settings.get("count") + 1);
            PaneCord.log("sending");
            if (message.content === "stop") { return { cancel: "Stopped" }; }
        };
        """, settings: #"[{"key":"count","type":"int","default":0,"min":0,"max":100}]"#)
        var notified: [String] = []
        host.notify = { _, text in notified.append(text) }
        #expect(await host.prepareSend(OutgoingMessage(content: "stop"), context: context) == nil)
        #expect(notified == ["Stopped"])
        #expect(await host.prepareSend(OutgoingMessage(content: "ok"), context: context)?.content == "ok")
        for _ in 0..<20 where host.settingValue(pluginID: "sample", key: "count") != .int(2) { await Task.yield() }
        #expect(host.settingValue(pluginID: "sample", key: "count") == .int(2))
    }

    @Test func sandboxHasNoNetworkFileOrTimerAPIs() async {
        let host = install("""
        module.exports.onSend = function () {
            return [typeof fetch, typeof XMLHttpRequest, typeof require, typeof process,
                    typeof setTimeout, typeof WebSocket, typeof importScripts].join(",");
        };
        """)
        let result = await host.prepareSend(OutgoingMessage(content: ""), context: context)?.content
        #expect(result == Array(repeating: "undefined", count: 7).joined(separator: ","))
    }

    @Test func exceptionsLeaveTheMessageAloneAndDisableAfterRepeats() async {
        let host = install("module.exports.onSend = function () { throw new Error('kaboom'); };")
        for _ in 0..<(PluginHost.failureLimit - 1) {
            #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi")
        }
        #expect(host.isEnabled("sample"))
        #expect(host.entries.first?.error?.contains("kaboom") == true)
        #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi")
        #expect(!host.isEnabled("sample"))
    }

    @Test func runawayScriptIsStoppedAndDisabled() async {
        let host = install("module.exports.onSend = function () { const end = Date.now() + 750; while (Date.now() < end) {} throw Error('late'); };")
        let started = Date()
        #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi")
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(!host.isEnabled("sample"))
        #expect(host.entries.first?.error != nil)
    }

    @Test func timedOutEngineIsReplacedOnReenable() async {
        let host = install("module.exports.onSend = function (message) { if (message.content === 'hang') { const end = Date.now() + 750; while (Date.now() < end) {} throw Error('late'); } return message.content + '!'; };")
        // The hang times out (VM limit interrupt) and switches the plugin off, wedging
        // its engine: every later call on that engine would fail at once.
        #expect(await host.prepareSend(OutgoingMessage(content: "hang"), context: context)?.content == "hang")
        #expect(!host.isEnabled("sample"))
        // Re-enabling replaces the wedged VM with a fresh one, so the plugin works again.
        host.setEnabled("sample", true)
        #expect(host.isEnabled("sample"))
        #expect(await host.prepareSend(OutgoingMessage(content: "ok"), context: context)?.content == "ok!")
        #expect(host.isEnabled("sample"))
    }

    @Test func runawayTopLevelScriptIsNotEvaluatedUntilEnabled() async {
        let root = makeTemporaryDirectory()
        let folder = root.appendingPathComponent("sample", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? #"{"id":"sample","name":"Sample"}"#.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "const end = Date.now() + 750; while (Date.now() < end) {} throw Error('late');".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        // Loading only parses the manifest: the busy loop has not run yet.
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.first?.manifest != nil)
        #expect(host.entries.first?.error == nil)
        // Enabling evaluates the script, which times out and switches the plugin off.
        host.setEnabled("sample", true)
        _ = await host.prepareEdit("wait", context: context)
        #expect(!host.isEnabled("sample"))
        #expect(host.entries.first?.error != nil)
    }

    @Test func disabledPluginScriptIsNeverEvaluated() async throws {
        let root = makeTemporaryDirectory()
        let folder = root.appendingPathComponent("sample", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manifest = #"{"id":"sample","name":"Sample","settings":[{"key":"count","type":"int","default":0,"min":0,"max":100}]}"#
        try? manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        // Top-level side effects: a log line and a settings write.
        try? """
        PaneCord.log("evaluated");
        PaneCord.settings.set("count", 5);
        module.exports.onSend = function (message) { return message.content + "!"; };
        """.write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.first?.manifest != nil)
        #expect(!host.isEnabled("sample"))
        // Give any (wrongly) eager evaluation ample time to land its settings write.
        try await Task.sleep(for: .milliseconds(200))
        #expect(host.settingValue(pluginID: "sample", key: "count") == .int(0))
        // Enabling evaluates the script exactly then.
        host.setEnabled("sample", true)
        for _ in 0..<50 where host.settingValue(pluginID: "sample", key: "count") != .int(5) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.settingValue(pluginID: "sample", key: "count") == .int(5))
        #expect(await host.prepareSend(OutgoingMessage(content: "hi"), context: context)?.content == "hi!")
    }

    @Test func renderHookRewritesOnlyTheDrawnCopy() async throws {
        let host = install("module.exports.renderContent = function (content) { return content.replace('cat', '🐈'); };")
        let message = Message(id: 1, channelID: 10, author: User(id: 3, username: "u", displayName: "u", avatarHue: 0),
                              content: "a cat", timestamp: Date())
        // The transform runs off-main: the first draw shows the stored content.
        #expect(host.displayMessage(message).content == "a cat")
        for _ in 0..<100 where host.displayMessage(message).content == "a cat" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(host.displayMessage(message).content == "a 🐈")
        #expect(message.content == "a cat")
        // The landing is recorded so the list view reloads and re-measures this row.
        #expect(host.landedDisplayMessageIDs.contains(message.id))
    }

    @Test func slowRenderHookDoesNotBlockTheCaller() async throws {
        // ~70 ms of work per call — under the 100 ms display limit, far over a frame.
        let host = install("""
        module.exports.renderContent = function (content) {
            var end = Date.now() + 70;
            while (Date.now() < end) {}
            return content.replace('cat', '🐈');
        };
        """)
        let message = Message(id: 7, channelID: 10, author: User(id: 3, username: "u", displayName: "u", avatarHue: 0),
                              content: "a cat", timestamp: Date())
        let started = Date()
        let firstDraw = host.displayMessage(message)
        let elapsed = Date().timeIntervalSince(started)
        #expect(firstDraw.content == "a cat")
        #expect(elapsed < 0.045, "displayMessage must not wait for the JS transform (took \(elapsed)s)")
        for _ in 0..<200 where host.displayMessage(message).content == "a cat" {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(host.displayMessage(message).content == "a 🐈")
    }

    @Test func brokenFoldersAreListedWithAnError() async {
        let root = makeTemporaryDirectory()
        let bad = root.appendingPathComponent("bad", isDirectory: true)
        try? FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
        try? "{ not json".write(to: bad.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        let reserved = root.appendingPathComponent("reserved", isDirectory: true)
        try? FileManager.default.createDirectory(at: reserved, withIntermediateDirectories: true)
        try? #"{"id":"fakeNitro","name":"Mine"}"#.write(to: reserved.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "".write(to: reserved.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        let syntax = root.appendingPathComponent("syntax", isDirectory: true)
        try? FileManager.default.createDirectory(at: syntax, withIntermediateDirectories: true)
        try? #"{"id":"syntax","name":"Syntax"}"#.write(to: syntax.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? "function (".write(to: syntax.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)

        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [FakeNitroPlugin()] })
        let failed = host.entries.filter { $0.manifest == nil }
        #expect(failed.count == 2)
        #expect(failed.allSatisfy { $0.error?.isEmpty == false })
        // A syntax error is only found when the script is evaluated, which a disabled
        // plugin never reaches: it lists with its manifest and no error until enabled.
        let syntaxEntry = host.entries.first { $0.id == "syntax" }
        #expect(syntaxEntry?.manifest != nil)
        #expect(syntaxEntry?.error == nil)
        host.setEnabled("syntax", true)
        _ = await host.prepareEdit("wait", context: context)
        #expect(!host.isEnabled("syntax"))
        #expect(host.entries.first { $0.id == "syntax" }?.error?.isEmpty == false)
    }

    @Test func exampleShippedInDocsLoads() async throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/examples/plugins/shout", isDirectory: true)
        let root = makeTemporaryDirectory()
        try FileManager.default.copyItem(at: docs, to: root.appendingPathComponent("shout"))
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.first?.error == nil)
        host.setEnabled("shout", true)
        #expect(await host.prepareSend(OutgoingMessage(content: "!shout hello"), context: context)?.content == "HELLO!")
        #expect(await host.prepareSend(OutgoingMessage(content: "hello"), context: context)?.content == "hello")
        #expect(host.enabledCommands.map(\.name) == ["shout"])
        #expect(await host.prepareSend(OutgoingMessage(content: "/shout hey you"), context: context)?.content == "HEY YOU!")
        var notices: [String] = []
        host.notify = { _, text in notices.append(text) }
        #expect(await host.prepareSend(OutgoingMessage(content: "/shout"), context: context) == nil)
        #expect(notices == ["Usage: /shout your text"])
    }

    @Test func commandsAreValidatedAndOnlyRunWhileEnabled() async {
        let root = makeTemporaryDirectory()
        func write(_ id: String, commands: String) {
            let folder = root.appendingPathComponent(id, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? #"{"id":"\#(id)","name":"N","commands":\#(commands)}"#.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
            try? "module.exports.onCommand = function (n, a) { return n + ':' + a; };".write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        }
        write("good", commands: #"[{"name":"echo"}]"#)
        write("bad", commands: #"[{"name":"Not Valid"}]"#)
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.first { $0.id == "good" }?.manifest != nil)
        #expect(host.entries.first { $0.id == "bad#error" }?.error != nil)
        #expect(await host.prepareSend(OutgoingMessage(content: "/echo hi"), context: context)?.content == "/echo hi")
        host.setEnabled("good", true)
        #expect(await host.prepareSend(OutgoingMessage(content: "/echo hi  there "), context: context)?.content == "echo:hi  there")
        #expect(await host.prepareSend(OutgoingMessage(content: "/other x"), context: context)?.content == "/other x")
    }

    @Test func settingsSetRejectsUndeclaredKeysAndClampsValuesBeforeStorage() async {
        let host = install("""
        module.exports.onSend = function () {
            PaneCord.settings.set("undeclared", "x".repeat(10000));
            PaneCord.settings.set("count", 9999);
            return JSON.stringify({
                undeclared: PaneCord.settings.get("undeclared") ?? null,
                count: PaneCord.settings.get("count") ?? null
            });
        };
        """, settings: #"[{"key":"count","type":"int","title":"Count","default":1,"min":0,"max":100}]"#)
        let reply = await host.prepareSend(OutgoingMessage(content: "go"), context: context)?.content
        #expect(reply == #"{"undeclared":null,"count":100}"#)
        #expect(host.settingValues(pluginID: "sample")["undeclared"] == nil)
        #expect(host.settingValues(pluginID: "sample")["count"] == .int(100))
    }
}
