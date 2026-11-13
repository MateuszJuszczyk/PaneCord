// swift-tools-version: 5.9
import PackageDescription
import Foundation
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let opus = root.appendingPathComponent("build/opus-native/install")
let package = Package(
    name: "PaneCordAudio", platforms: [.macOS(.v13)],
    products: [.library(name: "PaneCordAudio", targets: ["PaneCordAudio"])],
    targets: [
        .target(name: "COpus", cSettings: [.unsafeFlags(["-I", opus.appendingPathComponent("include/opus").path])], linkerSettings: [.unsafeFlags([opus.appendingPathComponent("lib/libopus.a").path])]),
        .target(name: "PaneCordAudio", dependencies: ["COpus"], swiftSettings: [.unsafeFlags(["-Xcc", "-I", "-Xcc", opus.appendingPathComponent("include/opus").path])]),
        .testTarget(name: "PaneCordAudioTests", dependencies: ["PaneCordAudio"])
    ]
)
