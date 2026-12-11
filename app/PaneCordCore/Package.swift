// swift-tools-version: 6.2
import PackageDescription
import Foundation

let libDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("lib").path
let package = Package(
    name: "PaneCordCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "PaneCordCore", targets: ["PaneCordCore"])],
    targets: [
        // The Chromium transport links BoringSSL's C++ objects (and, for system-proxy
        // support, SystemConfiguration symbols) into libpc_ffi.a, so the final link
        // needs the C++ runtime and that framework alongside it.
        .target(name: "PaneCordFFI", publicHeadersPath: "include"),
        .target(name: "PaneCordCore", dependencies: ["PaneCordFFI"], swiftSettings: [.swiftLanguageMode(.v5)], linkerSettings: [.unsafeFlags(["-L", libDir]), .linkedLibrary("pc_ffi"), .linkedLibrary("sqlite3"), .linkedLibrary("c++"), .linkedFramework("SystemConfiguration")]),
        .testTarget(name: "PaneCordCoreTests", dependencies: ["PaneCordCore"]),
    ],
    swiftLanguageModes: [.v6]
)
