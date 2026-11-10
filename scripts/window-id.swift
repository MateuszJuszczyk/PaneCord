// Prints the CGWindowID of the largest on-screen window owned by the given app name, or by
// the given process id when the argument is numeric (useful when two PaneCord processes run).
import CoreGraphics
import Foundation
let arg = CommandLine.arguments.dropFirst().first ?? "PaneCord"
let pid = Int(arg)
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
let best = list.filter {
        if let pid { return ($0[kCGWindowOwnerPID as String] as? Int) == pid }
        return ($0[kCGWindowOwnerName as String] as? String) == arg
    }
    .max { a, b in
        let ra = a[kCGWindowBounds as String] as? [String: Double] ?? [:], rb = b[kCGWindowBounds as String] as? [String: Double] ?? [:]
        return (ra["Width"] ?? 0) * (ra["Height"] ?? 0) < (rb["Width"] ?? 0) * (rb["Height"] ?? 0)
    }
if let id = best?[kCGWindowNumber as String] as? Int { print(id) } else { exit(1) }
