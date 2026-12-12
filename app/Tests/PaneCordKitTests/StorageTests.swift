import Foundation
import Testing
@testable import PaneCordKit

@Test func theMediaCacheLimitDefaultsAndPersists() {
    let name = "PaneCordTests.storage.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(MediaCacheLimit.current(defaults) == .standard)
    defaults.set(1024, forKey: MediaCacheLimit.key)
    #expect(MediaCacheLimit.current(defaults).bytes == 1 << 30)
    defaults.set(7, forKey: MediaCacheLimit.key)
    #expect(MediaCacheLimit.current(defaults) == .standard)
}

private func write(_ count: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: count).write(to: url)
}

@Test func usageSeparatesMediaFromMessages() throws {
    let caches = FileManager.default.temporaryDirectory.appending(path: "PaneCordTests.usage.\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: caches) }
    try write(1_000, to: caches.appending(path: "app.panecord.PaneCord/Media-v2/session/a"))
    try write(200, to: caches.appending(path: "app.panecord.PaneCord/Cache.db"))
    try write(30, to: caches.appending(path: "PaneCord/Sounds/ping.mp3"))
    try write(5_000, to: caches.appending(path: "app.panecord.PaneCord/Core-v1/cache.sqlite3"))
    try write(9, to: caches.appending(path: "someone.else/file"))
    #expect(StorageUsage.measure(in: caches) == StorageUsage(media: 1_230, messages: 5_000))
}

@Test func clearingTheMediaCacheRemovesEveryFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "PaneCordTests.clear.\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try write(10, to: root.appending(path: "left-behind/file"))
    let pipeline = MediaPipeline(cacheRoot: root)
    pipeline.beginAccount()
    await pipeline.clearCache()
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    #expect(pipeline.sessionID != nil, "the session keeps running")
}

@Test func diagnosticsNameTheBuildAndNothingPersonal() {
    let report = Diagnostics(build: "Version 1.2.0", client: "desktop", system: "26.0.0 (arm64)", language: "pl",
                             signedIn: true, gateway: "connected", proxy: .socks5,
                             usage: StorageUsage(media: 5 << 20, messages: 1 << 20)).report
    #expect(report.split(separator: "\n").map(String.init) == [
        "PaneCord: Version 1.2.0", "Client identity: desktop", "macOS: 26.0.0 (arm64)", "Language: pl",
        "Signed in: yes", "Gateway: connected", "Proxy: socks5", "Media cache: 5 MB", "Message cache: 1 MB",
    ])
}

@Test func diagnosticsPreviewOnlyRendersKnownCategories() {
    let line = #"{"rel_ms":3,"phase":"voice","transport":"chromium","close":"","outcome":"join_queued","queue_len":2,"token":"never-export","message":"private"}"#
    let unknown = line.replacingOccurrences(of: "join_queued", with: "https://private.invalid")
    #expect(Diagnostics.eventLines("[\(line),\(unknown)]") == ["+3ms voice chromium join_queued queue=2"])
    for event in ["start_queued", "watch_queued", "start_filtered", "socket_written", "socket_write_failed", "media_ready"] {
        let stream = line.replacingOccurrences(of: "voice", with: "go_live").replacingOccurrences(of: "join_queued", with: event)
        #expect(Diagnostics.eventLines("[\(stream)]") == ["+3ms go_live chromium \(event) queue=2"])
    }
    #expect(Diagnostics.eventLines("not json").isEmpty)
    #expect(Diagnostics.eventLines("[" + Array(repeating: line, count: 250).joined(separator: ",") + "]").count == 200)
}

@Test func logoutSeparatesCacheAndRemoteFailures() {
    #expect(Diagnostics.logoutWarnings(#"[{"phase":"logout","outcome":"confirmed"}]"#).isEmpty)
    #expect(Diagnostics.logoutWarnings(#"[{"phase":"cache","outcome":"clear_failed"},{"phase":"logout","outcome":"rejected"}]"#)
        == ["session.clearFailed", "session.logoutUnknown"])
    #expect(Diagnostics.logoutWarnings("[]") == ["session.logoutUnknown"])
}
