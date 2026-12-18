import Foundation
import Testing
@testable import PaneCordKit

/// A plugin that records what the host does to it.
@MainActor
final class RecordingPlugin: PaneCordPlugin {
    let manifest: PluginManifest
    var starts = 0
    var stops = 0
    var outcome: PluginHookOutcome = .proceed
    var suffix = ""

    init(id: String = "recorder", warning: PluginConfirmation? = nil) {
        manifest = PluginManifest(
            id: id, name: "Recorder", summary: "", author: "", version: "1",
            settings: [
                PluginSetting(key: "flag", title: "Flag", kind: .bool, defaultValue: .bool(false)),
                PluginSetting(key: "count", title: "Count", kind: .int(range: 1...5), defaultValue: .int(2)),
                PluginSetting(key: "mode", title: "Mode", kind: .choice([.init(value: .string("a"), label: "A"),
                                                                       .init(value: .string("b"), label: "B")]),
                              defaultValue: .string("a")),
            ],
            enableWarning: warning, isBuiltIn: true)
    }

    func start(runtime: PluginRuntime) { starts += 1 }
    func stop() { stops += 1 }
    func willSend(_ message: inout OutgoingMessage, in channel: PluginChannelContext) async -> PluginHookOutcome {
        message.content += suffix
        return outcome
    }
}

@MainActor
func makeDefaults() -> UserDefaults {
    let name = "plugin-tests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

func makeTemporaryDirectory() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("plugins-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@MainActor @Suite struct PluginHostTests {
    let context = PluginChannelContext(channelID: 1, guildID: 2, premiumType: 0, permissions: .all)

    @Test func pluginsStartDisabledAndEnabledStatePersists() {
        let defaults = makeDefaults()
        let plugin = RecordingPlugin()
        let host = PluginHost(defaults: defaults, directory: nil, builtIns: { [plugin] })
        #expect(!host.isEnabled("recorder"))
        #expect(plugin.starts == 0)
        host.setEnabled("recorder", true)
        #expect(plugin.starts == 1)
        let revision = host.displayRevision

        let second = RecordingPlugin()
        let reopened = PluginHost(defaults: defaults, directory: nil, builtIns: { [second] })
        #expect(reopened.isEnabled("recorder"))
        #expect(second.starts == 1)

        host.setEnabled("recorder", false)
        #expect(plugin.stops == 1)
        #expect(host.displayRevision > revision)
        #expect(!PluginHost(defaults: defaults, directory: nil, builtIns: { [RecordingPlugin()] }).isEnabled("recorder"))
    }

    @Test func settingsFallBackToDefaultsValidateAndPersist() {
        let defaults = makeDefaults()
        let host = PluginHost(defaults: defaults, directory: nil, builtIns: { [RecordingPlugin()] })
        #expect(host.settingValue(pluginID: "recorder", key: "count") == .int(2))
        host.setSetting(pluginID: "recorder", key: "count", value: .int(99))
        #expect(host.settingValue(pluginID: "recorder", key: "count") == .int(5))
        host.setSetting(pluginID: "recorder", key: "mode", value: .string("zzz"))
        #expect(host.settingValue(pluginID: "recorder", key: "mode") == .string("a"))
        host.setSetting(pluginID: "recorder", key: "flag", value: .int(1))
        #expect(host.settingValue(pluginID: "recorder", key: "flag") == .bool(false))
        host.setSetting(pluginID: "recorder", key: "flag", value: .bool(true))
        host.setSetting(pluginID: "recorder", key: "unknown", value: .bool(true))

        let reopened = PluginHost(defaults: defaults, directory: nil, builtIns: { [RecordingPlugin()] })
        #expect(reopened.settingValue(pluginID: "recorder", key: "flag") == .bool(true))
        #expect(reopened.settingValue(pluginID: "recorder", key: "count") == .int(5))
        reopened.resetSettings(pluginID: "recorder")
        #expect(reopened.settingValue(pluginID: "recorder", key: "count") == .int(2))
    }

    @Test func enableWarningIsShownOnceAndCanBeDeclined() async {
        let defaults = makeDefaults()
        let warning = PluginConfirmation(title: "Risky", message: "ToS", confirmTitle: "Continue")
        let host = PluginHost(defaults: defaults, directory: nil, builtIns: { [RecordingPlugin(warning: warning)] })
        final class PromptState: @unchecked Sendable {
            var asked = 0
            var answer = false
        }
        let state = PromptState()
        host.confirm = { confirmation in
            #expect(confirmation == warning)
            state.asked += 1
            return (state.answer, false)
        }
        #expect(await host.requestEnable("recorder") == false)
        #expect(!host.isEnabled("recorder"))
        state.answer = true
        #expect(await host.requestEnable("recorder"))
        #expect(host.isEnabled("recorder"))
        host.setEnabled("recorder", false)
        state.answer = false
        #expect(await host.requestEnable("recorder"))
        #expect(state.asked == 2)
    }

    @Test func sendPipelineRewritesCancelsAndConfirms() async {
        let plugin = RecordingPlugin()
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [plugin] })
        let message = OutgoingMessage(content: "hi")
        // Disabled plugins never run.
        #expect(await host.prepareSend(message, context: context) == message)
        host.setEnabled("recorder", true)
        plugin.suffix = "!"
        #expect(await host.prepareSend(message, context: context)?.content == "hi!")

        var notified: [String] = []
        host.notify = { _, text in notified.append(text) }
        plugin.outcome = .cancel(reason: "nope")
        #expect(await host.prepareSend(message, context: context) == nil)
        #expect(notified == ["nope"])

        plugin.outcome = .confirm(PluginConfirmation(title: "Sure?", message: "", confirmTitle: "Go", suppressionSetting: "flag"))
        host.confirm = { _ in (false, false) }
        #expect(await host.prepareSend(message, context: context) == nil)
        host.confirm = { _ in (true, true) }
        #expect(await host.prepareSend(message, context: context)?.content == "hi!")
        #expect(host.settingValue(pluginID: "recorder", key: "flag") == .bool(true))
    }

    @Test func repeatedFailuresSwitchThePluginOff() {
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [RecordingPlugin()] })
        host.setEnabled("recorder", true)
        host.reportFailure(pluginID: "recorder", message: "boom")
        host.reportSuccess(pluginID: "recorder")
        host.reportFailure(pluginID: "recorder", message: "boom")
        host.reportFailure(pluginID: "recorder", message: "boom")
        #expect(host.isEnabled("recorder"))
        host.reportFailure(pluginID: "recorder", message: "boom")
        #expect(!host.isEnabled("recorder"))
        #expect(host.entries.first?.error?.contains("boom") == true)
        host.setEnabled("recorder", true)
        #expect(host.entries.first?.error == nil)
        host.reportFailure(pluginID: "recorder", message: "hang", fatal: true)
        #expect(!host.isEnabled("recorder"))
    }

    @Test func clearingAccountDataForgetsMediaAndDisplayState() {
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [RecordingPlugin()] })
        host.media.record(guild: 2, emojis: [CustomEmoji(id: 10, name: "wave", animated: false, url: nil)])
        host.media.record(guild: 2, stickers: [Sticker(id: 11, name: "hype", format: .png, url: nil)])
        host.displayTransformLanded(messageID: 5)
        let revision = host.displayRevision

        host.clearAccountData()

        #expect(host.media.emoji.isEmpty)
        #expect(host.media.stickers.isEmpty)
        #expect(host.landedDisplayMessageIDs.isEmpty)
        #expect(host.displayRevision > revision, "cached transforms are invalidated with the media")
    }

    @Test func builtInsShipDisabled() {
        let host = PluginHost(defaults: makeDefaults(), directory: nil)
        #expect(host.entries.map(\.id) == ["fakeNitro", "fakeProfileThemes"])
        #expect(host.enabledIDs.isEmpty)
        #expect(!host.isStreamQualityUnlocked)
        #expect(host.manifest("fakeNitro")?.enableWarning != nil)
    }
}

/// A Swift plugin that answers `/ping`.
@MainActor
private final class PingPlugin: PaneCordPlugin {
    let manifest = PluginManifest(id: "ping", name: "Ping", summary: "", author: "", version: "1")
    let commands = [PluginCommand(name: "ping", summary: "Pong")]
    func runCommand(_ name: String, arguments: String, in channel: PluginChannelContext) async -> PluginCommandResult {
        arguments.isEmpty ? .handled(notice: "Pong") : .send("pong \(arguments)")
    }
}

@MainActor @Suite struct PluginCommandTests {
    let context = PluginChannelContext(channelID: 1, guildID: 2, premiumType: 0, permissions: .all)

    @Test func nativePluginCommandsReplaceOrSwallowTheMessage() async {
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [PingPlugin()] }, scansDirectory: false)
        var notices: [String] = []
        host.notify = { _, text in notices.append(text) }
        #expect(await host.prepareSend(OutgoingMessage(content: "/ping"), context: context)?.content == "/ping")
        host.setEnabled("ping", true)
        #expect(await host.prepareSend(OutgoingMessage(content: "/ping"), context: context) == nil)
        #expect(notices == ["Pong"])
        #expect(await host.prepareSend(OutgoingMessage(content: "/PING a b"), context: context)?.content == "pong a b")
        // A message with an attachment is never a command.
        let upload = MessageUpload(filename: "a.txt", data: Data())
        #expect(await host.prepareSend(OutgoingMessage(content: "/ping", attachments: [upload]), context: context)?.content == "/ping")
    }
}
