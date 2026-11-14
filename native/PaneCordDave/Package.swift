// swift-tools-version: 5.9
import PackageDescription
import Foundation
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let build = root.appendingPathComponent("build/dave-supported")
let package = Package(
    name: "PaneCordDave",
    platforms: [.macOS(.v13)],
    products: [.library(name: "PaneCordDave", targets: ["PaneCordDave"])],
    dependencies: [.package(path: "../PaneCordAudio")],
    targets: [
        .systemLibrary(name: "CDave"),
        .target(name: "PaneCordDave", dependencies: ["CDave", .product(name: "PaneCordAudio", package: "PaneCordAudio")],
                swiftSettings: [.unsafeFlags(["-I", build.appendingPathComponent("include").path])],
                linkerSettings: [.unsafeFlags(["-L", build.appendingPathComponent("lib").path]), .linkedLibrary("PaneCordDaveDependencies"), .linkedLibrary("c++")]),
        .target(name: "DaveFixture", path: "Tests/DaveFixture", publicHeadersPath: "include",
                cxxSettings: [.headerSearchPath("."), .unsafeFlags(["-DDAVE_STATIC", "-DWITH_OPENSSL3", "-I", build.appendingPathComponent("include").path, "-I", build.appendingPathComponent("source/cpp/includes").path, "-I", build.appendingPathComponent("source/cpp/src").path, "-I", build.appendingPathComponent("cmake/vcpkg_installed/arm64-osx/include").path, "-I", build.appendingPathComponent("cmake/vcpkg_installed/arm64-osx/include/mlspp").path])]),
        .testTarget(name: "PaneCordDaveTests", dependencies: ["PaneCordDave", "DaveFixture"])
    ],
    cxxLanguageStandard: .cxx17
)
