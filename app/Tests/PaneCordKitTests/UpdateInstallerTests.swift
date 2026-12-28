import Foundation
import Security
import Testing
@testable import PaneCordKit

private let base = "https://github.com/MateuszJuszczyk/PaneCord/releases/download/v2.0.0/"
private let archiveName = "PaneCord-2.0.0-macOS-universal.zip"
/// Ad-hoc test bundles have no leaf certificate, so most tests require only the identifier.
private let identifierOnly = #"identifier "app.panecord.PaneCord""#

/// Serves release assets from memory, so nothing leaves the machine. Each test's session adds
/// its own header, which keeps parallel tests apart.
private final class AssetStub: URLProtocol {
    struct Asset { var data = Data(); var finishes = true; var redirect: URL? }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: [String: Asset]] = [:]

    static func configuration(_ assets: [String: Asset]) -> URLSessionConfiguration {
        let id = UUID().uuidString
        lock.withLock { servers[id] = assets }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AssetStub.self]
        configuration.httpAdditionalHeaders = ["X-Stub": id]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let asset = Self.lock.withLock {
            Self.servers[request.value(forHTTPHeaderField: "X-Stub") ?? ""]?[url.lastPathComponent]
        }
        if let redirect = asset?.redirect {
            let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil,
                                           headerFields: ["Location": redirect.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirect), redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: asset == nil ? 404 : 200, httpVersion: nil,
                                       headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: asset?.data ?? Data())
        if asset?.finishes != false { client?.urlProtocolDidFinishLoading(self) }
    }
}

private func shell(_ tool: String, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "\(tool) \(arguments)")
}

/// An installed 1.0.0 app and the zip of a newer one, in a scratch folder.
private struct Fixture {
    enum Signing { case adHoc, none, tampered }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("updater-\(UUID().uuidString)")
    var app: URL { folder.appendingPathComponent("installed/PaneCord.app") }
    let zip: Data

    init(version: String = "2.0.0", signing: Signing = .adHoc, identifier: String = "app.panecord.PaneCord") throws {
        let new = folder.appendingPathComponent("new/PaneCord.app")
        try Self.bundle(at: new, version: version, identifier: identifier)
        if signing != .none { try shell("/usr/bin/codesign", ["--force", "--sign", "-", new.path]) }
        if signing == .tampered {
            try Data("changed".utf8).write(to: new.appendingPathComponent("Contents/Resources/data.txt"))
        }
        let archive = folder.appendingPathComponent(archiveName)
        try shell("/usr/bin/ditto", ["-c", "-k", "--keepParent", new.path, archive.path])
        zip = try Data(contentsOf: archive)
        try Self.bundle(at: folder.appendingPathComponent("installed/PaneCord.app"), version: "1.0.0")
    }

    private static func bundle(at app: URL, version: String, identifier: String = "app.panecord.PaneCord") throws {
        let files = FileManager.default
        try files.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try files.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        try files.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"),
                           to: app.appendingPathComponent("Contents/MacOS/PaneCord"))
        try Data("original".utf8).write(to: app.appendingPathComponent("Contents/Resources/data.txt"))
        let info: NSDictionary = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "PaneCord",
                                  "CFBundlePackageType": "APPL", "PaneCordReleaseVersion": version]
        try info.write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    var installedVersion: String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["PaneCordReleaseVersion"] as? String
    }

    var sums: Data {
        let digest = try! UpdateInstaller.sha256(of: folder.appendingPathComponent(archiveName))
        return Data("\(digest)  \(archiveName)\n".utf8)
    }

    func assets(sums: Data? = nil) -> [String: AssetStub.Asset] {
        [archiveName: .init(data: zip), "SHA256SUMS": .init(data: sums ?? self.sums)]
    }

    @MainActor func installer(_ assets: [String: AssetStub.Asset], requirement: String? = identifierOnly,
                              relaunched: @escaping @MainActor (URL) -> Void = { _ in }) -> UpdateInstaller {
        UpdateInstaller(app: app, currentVersion: "1.0.0", requirement: requirement,
                        configuration: AssetStub.configuration(assets), relaunch: relaunched)
    }

    func remove() { try? FileManager.default.removeItem(at: folder) }
}

private let release = AppRelease(
    version: "v2.0.0", name: "2.0.0", notes: "",
    page: URL(string: "https://github.com/MateuszJuszczyk/PaneCord/releases/tag/v2.0.0")!,
    download: URL(string: base + archiveName), archive: URL(string: base + archiveName),
    checksums: URL(string: base + "SHA256SUMS"))

@MainActor private final class Relaunches { var apps: [URL] = [] }

@MainActor @Test func aVerifiedUpdateReplacesTheAppOnlyAfterConfirmation() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let relaunches = Relaunches()
    let installer = fixture.installer(fixture.assets()) { relaunches.apps.append($0) }
    installer.download(release)
    await installer.task?.value
    #expect(installer.phase == .ready)
    #expect(fixture.installedVersion == "1.0.0", "nothing moves before the person confirms")
    let staging = try #require(installer.staging)

    await installer.installAndRestart()

    #expect(fixture.installedVersion == "2.0.0")
    #expect(relaunches.apps == [fixture.app])
    #expect(!FileManager.default.fileExists(atPath: staging.path))
}

@MainActor private func expectRejected(_ failure: UpdateInstaller.Failure, _ fixture: Fixture,
                                       sums: Data? = nil, requirement: String? = identifierOnly) async {
    defer { fixture.remove() }
    let installer = fixture.installer(fixture.assets(sums: sums), requirement: requirement)
    installer.download(release)
    await installer.task?.value
    #expect(installer.phase == .failed(failure))
    await installer.installAndRestart()
    #expect(fixture.installedVersion == "1.0.0")
    #expect(installer.staging == nil)
}

@MainActor @Test func aWrongOrMissingUpdateChecksumIsRefused() async throws {
    await expectRejected(.checksum, try Fixture(),
                         sums: Data("\(String(repeating: "0", count: 64))  \(archiveName)\n".utf8))
    await expectRejected(.checksum, try Fixture(), sums: Data("nothing here\n".utf8))
}

@MainActor @Test func aBadOrMissingUpdateSignatureIsRefused() async throws {
    await expectRejected(.signature, try Fixture(signing: .none))
    await expectRejected(.signature, try Fixture(signing: .tampered))
    await expectRejected(.signature, try Fixture(identifier: "app.panecord.Other"), requirement: "always")
}

@MainActor @Test func aLeafPinDistinguishesSameNameCertificatesAndRejectsAdHoc() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    func disposableLeaf() throws -> SecCertificate {
        let file = folder.appendingPathComponent("leaf.der")
        try shell("/usr/bin/openssl", ["req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                                      "-subj", "/CN=PaneCord Test", "-keyout", "/dev/null",
                                      "-outform", "DER", "-out", file.path])
        let data = try Data(contentsOf: file)
        return try #require(SecCertificateCreateWithData(nil, data as CFData))
    }
    let first = try disposableLeaf()
    let other = try disposableLeaf()
    #expect(SecCertificateCopySubjectSummary(first) as String? == SecCertificateCopySubjectSummary(other) as String?)
    let pin = UpdateInstaller.requirement(leaf: first)
    var parsed: SecRequirement?
    let status = SecRequirementCreateWithString(pin as CFString, [], &parsed)
    #expect(status == errSecSuccess)
    #expect(pin != UpdateInstaller.requirement(leaf: other))
    await expectRejected(.signature, try Fixture(), requirement: pin)
}

@MainActor @Test func anOlderBuildUnderANewerUpdateTagIsRefused() async throws {
    await expectRejected(.signature, try Fixture(version: "0.9.0"))
}

@MainActor @Test func aStagedUpdateChangedBeforeConfirmationIsNotInstalled() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let installer = fixture.installer(fixture.assets())
    installer.download(release)
    await installer.task?.value
    let staged = try #require(installer.staging).appendingPathComponent("unpacked/PaneCord.app")
    try Data("swapped".utf8).write(to: staged.appendingPathComponent("Contents/Resources/data.txt"))

    await installer.installAndRestart()

    #expect(installer.phase == .failed(.signature))
    #expect(fixture.installedVersion == "1.0.0")
}

@MainActor @Test func cancellingAnUpdateDownloadLeavesNothingBehind() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    var assets = fixture.assets()
    assets[archiveName] = .init(data: Data(fixture.zip.prefix(100)), finishes: false)
    let installer = fixture.installer(assets)
    installer.download(release)
    let task = try #require(installer.task)
    while installer.staging == nil { await Task.yield() }
    let staging = try #require(installer.staging)

    installer.cancel()
    await task.value

    #expect(installer.phase == .idle)
    #expect(!FileManager.default.fileExists(atPath: staging.path))
    #expect(fixture.installedVersion == "1.0.0")
}

@MainActor @Test func aDownloadCancelledBeforeItStartsNeverStages() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let installer = fixture.installer(fixture.assets())
    installer.download(release)
    let task = try #require(installer.task)
    installer.cancel()
    await task.value
    #expect(installer.staging == nil, "a cancelled task must not claim the next download's staging")
}

@Test func onlyOurHTTPSUpdateAssetsAreDownloaded() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("asset-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    func download(_ address: String, _ asset: AssetStub.Asset) async throws {
        try await ReleaseTransfer.download(URL(string: address)!, to: file, limit: 10,
                                           configuration: AssetStub.configuration(["a.zip": asset])) { _ in }
    }
    try await download(base + "a.zip", .init(data: Data(count: 10)))
    #expect(try Data(contentsOf: file).count == 10)
    for address in ["http://github.com/MateuszJuszczyk/PaneCord/releases/download/v2/a.zip",
                    "https://evil.example/MateuszJuszczyk/PaneCord/releases/download/v2/a.zip",
                    "https://github.com/someone/else/releases/download/v2/a.zip"] {
        await #expect(throws: UpdateInstaller.Failure.download) { try await download(address, .init()) }
    }
    await #expect(throws: UpdateInstaller.Failure.download) {
        try await download(base + "a.zip", .init(data: Data(count: 11)))
    }
    await #expect(throws: UpdateInstaller.Failure.download) {
        try await download(base + "a.zip", .init(redirect: URL(string: "https://evil.example/a.zip")))
    }
    #expect(ReleaseTransfer.allowsRedirect(URL(string: "https://release-assets.githubusercontent.com/x?sig=1")!))
    #expect(!ReleaseTransfer.allowsRedirect(URL(string: "http://objects.githubusercontent.com/x")!))
}

@MainActor @Test func aBuildWithoutACertificateCannotUpdateInPlace() throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    let installer = fixture.installer([:], requirement: nil)
    #expect(!installer.canInstall(release))
    installer.download(release)
    #expect(installer.phase == .idle)
}

@MainActor @Test func theUpdateArchiveAndChecksumsComeFromTheSameRelease() throws {
    func asset(_ name: String) -> String { #"{"name":"\#(name)","browser_download_url":"\#(base)\#(name)"}"# }
    let assets = ["PaneCord-2.0.0-source.tar.gz", "SHA256SUMS", archiveName].map(asset).joined(separator: ",")
    let json = #"{"tag_name":"v2.0.0","html_url":"https://github.com/MateuszJuszczyk/PaneCord/releases/tag/v2.0.0","assets":[\#(assets)]}"#
    let found = try #require(UpdateChecker.releases(from: Data("[\(json)]".utf8)).first)
    #expect(found.archive?.lastPathComponent == archiveName)
    #expect(found.checksums?.lastPathComponent == "SHA256SUMS")
}
