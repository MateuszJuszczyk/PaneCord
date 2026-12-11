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
