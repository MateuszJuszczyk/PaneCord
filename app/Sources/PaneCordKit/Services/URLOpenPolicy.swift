import Foundation
import Darwin

/// External navigation only. Media playback and local save destinations are separate actions.
enum URLOpenPolicy {
    enum Decision: Equatable {
        case reject
        case open(URL)
        case confirm(URL, destination: String)
    }

    static func decide(_ url: URL, labels: [String] = []) -> Decision {
        let raw = url.absoluteString
        guard !raw.contains("\\"),
              !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let decoded = raw.removingPercentEncoding,
              !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.user == nil, c.password == nil else { return .reject }
        switch c.scheme?.lowercased() {
        case "http", "https":
            guard raw.lowercased().hasPrefix("\(c.scheme!.lowercased())://"),
                  let host = c.host, !host.isEmpty,
                  !host.contains("%"), !host.contains(" "),
                  c.port.map({ (1...65535).contains($0) }) ?? true,
                  validHost(host) else { return .reject }
            if labels.contains(where: { !revealsHost($0, host: host) }) {
                return .confirm(url, destination: host)
            }
            return .open(url)
        case "mailto":
            guard c.host == nil, !c.path.isEmpty, c.path.contains("@"),
                  !c.path.contains(" ") else { return .reject }
            return .confirm(url, destination: url.absoluteString)
        default: return .reject
        }
    }

    private static func validHost(_ host: String) -> Bool {
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            return String(host.dropFirst().dropLast()).withCString { inet_pton(AF_INET6, $0, &address) == 1 }
        }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return !name.isEmpty && name.utf8.count <= 253 && name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-" && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }

    private static func revealsHost(_ label: String, host: String) -> Bool {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if label == host.lowercased() { return true }
        guard let shown = URL(string: label), let shownHost = shown.host,
              ["http", "https"].contains(shown.scheme?.lowercased() ?? "") else { return false }
        return shownHost.lowercased() == host.lowercased() && shown.user == nil && shown.password == nil
    }
}
