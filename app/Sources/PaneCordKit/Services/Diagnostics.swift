import Foundation
import PaneCordCore

/// The text behind "Copy Diagnostics". It is made to be pasted into a bug report, so it
/// takes only facts that identify the build and the machine: no account, no token, no
/// address of a server or proxy.
struct Diagnostics: Equatable {
    var build: String
    var client: String
    var system: String
    var language: String
    var signedIn: Bool
    var gateway: String
    var proxy: ProxySettings.Mode
    var usage: StorageUsage?
    /// This launch's presentation counters (see `activityCounters()` in the core). Nil
    /// in contexts that never connected, where the line is simply left out.
    var activity: ActivityCountersView? = nil

    var report: String {
        var lines = [
            "PaneCord: \(build)",
            "Client identity: \(client)",
            "macOS: \(system)",
            "Language: \(language)",
            "Signed in: \(signedIn ? "yes" : "no")",
            "Gateway: \(gateway)",
            "Proxy: \(proxy.rawValue)",
        ]
        if let usage {
            lines.append("Media cache: \(usage.media / 1_048_576) MB")
            lines.append("Message cache: \(usage.messages / 1_048_576) MB")
        }
        if let activity {
            lines.append("Activity this launch: \(activity.gatewayConnects) connections, \(activity.voiceStateUpdates) voice updates, \(activity.streamStarts) stream starts, \(activity.streamStops) stream stops, \(activity.typingSignals) typing signals, \(activity.restRequests) REST requests")
        }
        return lines.joined(separator: "\n")
    }

    static var systemDescription: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion) (\(architecture))"
    }
}

extension Diagnostics {
    static func logoutWarnings(_ json: String) -> [String] {
        struct Result: Decodable { let phase: String; let outcome: String }
        guard json.utf8.count <= 128 * 1024,
              let events = try? JSONDecoder().decode([Result].self, from: Data(json.utf8)) else {
            return ["session.logoutUnknown"]
        }
        var keys: [String] = []
        if events.contains(where: { $0.phase == "cache" && $0.outcome == "clear_failed" }) {
            keys.append("session.clearFailed")
        }
        if events.last(where: { $0.phase == "logout" })?.outcome != "confirmed" {
            keys.append("session.logoutUnknown")
        }
        return keys
    }

    /// Do not forward arbitrary JSON from the bridge to the clipboard. Unknown
    /// fields are ignored and new categories require an explicit review.
    static func eventLines(_ json: String) -> [String] {
        struct Event: Decodable {
            let rel_ms: UInt64
            let phase: String
            let transport: String
            let attempt: UInt8?
            let status: UInt16?
            let close: String
            let queue_len: UInt32
            let outcome: String
        }
        guard json.utf8.count <= 128 * 1024,
              let events = try? JSONDecoder().decode([Event].self, from: Data(json.utf8)) else { return [] }
        let phases: Set<String> = ["start", "gateway", "voice", "go_live", "cache", "shutdown", "logout"]
        let transports: Set<String> = ["external", "external_fallback", "chromium"]
        let reasons: Set<String> = ["", "auth_invalid", "invalid_session", "configuration", "protocol", "rate_limited"]
        let outcomes: Set<String> = [
            "started", "ready_announced", "projection_ok", "projection_failed", "decode_failed",
            "rate_limited", "stopped", "join_queued", "start_queued", "watch_queued", "start_rejected",
            "start_filtered", "socket_written", "socket_write_failed", "media_ready", "stopped_locally",
            "owner_change_failed", "clear_failed", "flush_failed", "confirmed", "rejected", "unknown", "done",
        ]
        return events.suffix(200).compactMap { event in
            guard phases.contains(event.phase), transports.contains(event.transport),
                  reasons.contains(event.close), outcomes.contains(event.outcome) else { return nil }
            var parts = ["+\(event.rel_ms)ms", event.phase, event.transport, event.outcome]
            if !event.close.isEmpty { parts.append(event.close) }
            if let attempt = event.attempt { parts.append("attempt=\(attempt)") }
            if let status = event.status, (100...599).contains(status) { parts.append("HTTP \(status)") }
            if event.queue_len > 0 { parts.append("queue=\(event.queue_len)") }
            return parts.joined(separator: " ")
        }
    }
}

extension Diagnostics {
    @MainActor
    static func preview(session: AppSession?) async -> String? {
        let attempt = session?.navigationAttempt
        let usage: StorageUsage? = if let root = StorageUsage.cacheRoot {
            await Task.detached(priority: .utility) { StorageUsage.measure(in: root) }.value
        } else {
            nil
        }
        guard !Task.isCancelled, attempt == session?.navigationAttempt else { return nil }
        let diagnostics = Diagnostics(
            build: BuildInfo(bundle: .main).displayString,
            client: ClientIdentity(clientIdentity()).machineString,
            system: Diagnostics.systemDescription,
            language: LocalizationStore.shared.language ?? Locale.current.identifier,
            signedIn: session?.model != nil,
            gateway: session?.gatewayState ?? "demo",
            proxy: ProxySettingsStore.system.storedMode,
            usage: usage,
            activity: activityCounters()
        )
        return diagnostics.preview(events: session?.takeDiagnosticEvents() ?? [])
    }

    func preview(events: [String]) -> String {
        ([report] + events).joined(separator: "\n")
    }
}
