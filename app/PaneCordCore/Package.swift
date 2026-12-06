// swift-tools-version: 6.2
import PackageDescription
import Foundation

let libDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("lib").path
let package = Package(
    name: "PaneCordCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "PaneCordCore", targets: ["PaneCordCore"])],
    targets: [
        .target(name: "PaneCordFFI", publicHeadersPath: "include"),
        .target(name: "PaneCordCore", dependencies: ["PaneCordFFI"], swiftSettings: [.swiftLanguageMode(.v5)], linkerSettings: [.unsafeFlags(["-L", libDir]), .linkedLibrary("pc_ffi"), .linkedLibrary("sqlite3")]),
        .testTarget(name: "PaneCordCoreTests", dependencies: ["PaneCordCore"]),
    ],
    swiftLanguageModes: [.v6]
)
