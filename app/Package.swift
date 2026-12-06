// swift-tools-version: 6.2
import Foundation
import PackageDescription

// With only the Command Line Tools installed, SwiftPM's swift-build backend does not pass the
// swift-testing macro plugin path to the compiler (`@Test` → "plugin for module 'TestingMacros'
// not found"). Point at it explicitly when building with CLT; Xcode toolchains don't need this.
let cltTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugins])]
    : []

let package = Package(
    name: "PaneCord",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "PaneCordKit", targets: ["PaneCordKit"]),
        .executable(name: "PaneCord", targets: ["PaneCord"]),
    ],
    dependencies: [.package(path: "PaneCordCore")],
    targets: [
        .target(name: "PaneCordKit", dependencies: [.product(name: "PaneCordCore", package: "PaneCordCore")],
                resources: [.process("Resources")]),
        .executableTarget(
            name: "PaneCord",
            dependencies: ["PaneCordKit"],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-dead_strip"], .when(configuration: .release))]
        ),
        .testTarget(name: "PaneCordKitTests", dependencies: ["PaneCordKit"], swiftSettings: testSettings),
    ],
    swiftLanguageModes: [.v6]
)
