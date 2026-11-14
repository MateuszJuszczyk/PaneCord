// swift-tools-version: 5.9
import PackageDescription
import Foundation
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let build = root.appendingPathComponent("build/dave-supported")
let package = Package(
    name: "PaneCordDave",
    platforms: [.macOS(.v13)],
    products: [.library(name: "PaneCordDave", targets: ["PaneCordDave"])],
    targets: [
        .systemLibrary(name: "CDave"),
        .target(name: "PaneCordDave", dependencies: ["CDave"],
                swiftSettings: [.unsafeFlags(["-I", build.appendingPathComponent("include").path])],
                linkerSettings: [.unsafeFlags(["-L", build.appendingPathComponent("lib").path]), .linkedLibrary("PaneCordDaveDependencies"), .linkedLibrary("c++")]),
        .testTarget(name: "PaneCordDaveTests", dependencies: ["PaneCordDave"])
    ]
)
