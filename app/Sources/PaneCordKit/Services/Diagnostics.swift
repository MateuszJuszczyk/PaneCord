import Foundation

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
