import Foundation
import JavaScriptCore
import Testing
@testable import PaneCordKit

/// Regression tests for the plugin hardening: manifest cap, symlink folders,
/// log rate limiting, the memory watchdog budget, re-enable cycles and the
/// media index bound.
@MainActor
@Suite("Review findings: plugin hardening")
struct PluginReviewTests {
    private func writePluginFolder(root: URL, name: String, manifest: String, script: String = "module.exports = {};") -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? manifest.write(to: folder.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try? script.write(to: folder.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)
        return folder
    }

    @Test func oversizedManifestIsRefused() {
        let root = makeTemporaryDirectory()
        let padding = String(repeating: "x", count: JavaScriptPlugin.manifestSizeLimit)
        let manifest = "{\"id\":\"big\",\"name\":\"Big\",\"description\":\"\(padding)\"}"
        let folder = writePluginFolder(root: root, name: "big", manifest: manifest)
        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.first?.error != nil)
        #expect(throws: JavaScriptPluginError.manifestTooLarge) {
            try JavaScriptPlugin.load(folder: folder, host: host)
        }
    }

    @Test func symlinkedPluginFolderIsSkipped() {
        let root = makeTemporaryDirectory()
        let manifest = #"{"id":"sample","name":"Sample","version":"1"}"#
        let real = writePluginFolder(root: root, name: "realplug", manifest: manifest)
        let link = root.appendingPathComponent("linkedplug", isDirectory: true)
        try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        let host = PluginHost(defaults: makeDefaults(), directory: root, builtIns: { [] })
        #expect(host.entries.map(\.id) == ["sample"])
    }

    @Test func pluginLogsAreRateLimited() {
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [] })
        for _ in 0..<(PluginHost.logRateLimit + 10) {
            host.log(pluginID: "noisy", "line")
        }
        #expect(host.pluginLogDroppedCount == 10)
    }

    @Test func scriptHeapIsReadPerVirtualMachine() throws {
        let context = try #require(JSContext())
        let before = try #require(ProcessFootprint.scriptHeapBytes(context))
        context.evaluateScript("globalThis.keep = []; for (let i = 0; i < 300000; i++) keep.push({ i, s: 'x' + i });")
        let after = try #require(ProcessFootprint.scriptHeapBytes(context))
        #expect(after > before + 1_000_000)
        // Another VM does not see this one's heap.
        let other = try #require(JSContext())
        #expect(try #require(ProcessFootprint.scriptHeapBytes(other)) < after)
    }

    @Test func memoryWatchdogBudgetComparesFootprintGrowth() {
        let budget = JavaScriptPlugin.memoryBudget
        #expect(ProcessFootprint.exceedsBudget(before: 100, after: 100 + budget + 1, budget: budget))
        #expect(!ProcessFootprint.exceedsBudget(before: 100, after: 100 + budget, budget: budget))
        #expect(!ProcessFootprint.exceedsBudget(before: 200, after: 100, budget: budget))
        #expect(ProcessFootprint.currentBytes() > 0)
    }

    @Test func heapBytesGuardsInvalidAndOversizedReadings() {
        #expect(ProcessFootprint.heapBytes(from: -1) == nil)
        #expect(ProcessFootprint.heapBytes(from: .nan) == nil)
        #expect(ProcessFootprint.heapBytes(from: .infinity) == nil)
        #expect(ProcessFootprint.heapBytes(from: 0x1p64) == UInt64.max)
        #expect(ProcessFootprint.heapBytes(from: 0x1p70) == UInt64.max)
        #expect(ProcessFootprint.heapBytes(from: 0) == 0)
        #expect(ProcessFootprint.heapBytes(from: 4096) == 4096)
    }

    @Test func reEnableAfterAutomaticDisablesIsCapped() {
        let plugin = RecordingPlugin(id: "cyclical")
        let host = PluginHost(defaults: makeDefaults(), directory: nil, builtIns: { [plugin] })
        // Switching by hand never counts.
        for _ in 0..<(PluginHost.maxEnableCycles + 2) {
            host.setEnabled("cyclical", true)
            host.setEnabled("cyclical", false)
        }
        for _ in 0..<PluginHost.maxEnableCycles {
            host.setEnabled("cyclical", true)
            #expect(host.isEnabled("cyclical"))
            host.reportFailure(pluginID: "cyclical", message: "boom", fatal: true)
            #expect(!host.isEnabled("cyclical"))
        }
        host.setEnabled("cyclical", true)
        #expect(!host.isEnabled("cyclical"))
        #expect(host.entries.first?.error?.contains("too many times") == true)
    }

    @Test func mediaIndexIsBoundedAndDropsLeftGuilds() {
        let media = PluginMediaIndex()
        let emojis = (1...Snowflake(PluginMediaIndex.cap + 1)).map {
            CustomEmoji(id: $0, name: "e\($0)", animated: false, url: nil)
        }
        media.record(guild: 10, emojis: emojis)
        #expect(media.emoji.count == PluginMediaIndex.cap)
        #expect(media.emoji[1] == nil, "the least recently used emoji is evicted")
        #expect(media.emoji[emojis.last!.id] != nil)

        media.record(guild: 10, stickers: [Sticker(id: 100, name: "ten", format: .png, url: nil)])
        media.record(guild: nil, stickers: [Sticker(id: 101, name: "pack", format: .png, url: nil)])
        media.record(guild: 20, stickers: [Sticker(id: 102, name: "gone", format: .png, url: nil)])
        media.retainGuilds([10])
        #expect(media.stickers[100] != nil)
        #expect(media.stickers[101] != nil, "standard pack stickers belong to no guild and stay")
        #expect(media.stickers[102] == nil, "a guild the user left is dropped")
    }
}
