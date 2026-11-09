// Prints the CGWindowID of the largest on-screen window owned by the given app name.
import CoreGraphics
import Foundation
let owner = CommandLine.arguments.dropFirst().first ?? "PaneCord"
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let best = list.filter { ($0[kCGWindowOwnerName as String] as? String) == owner }
    .max { a, b in
        let ra = a[kCGWindowBounds as String] as? [String: Double] ?? [:], rb = b[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (ra["Width"] ?? 0) * (ra["Height"] ?? 0) < (rb["Width"] ?? 0) * (rb["Height"] ?? 0)
    }
if let id = best?[kCGWindowNumber as String] as? Int { print(id) } else { exit(1) }
