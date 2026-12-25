import AppKit
import CryptoKit
import Foundation
import Observation
import PaneCordCore
import Security

/// Downloads a published release, proves it is ours and swaps it in for the running app.
/// Nothing replaces the app unless the archive matches the release's SHA256SUMS, the bundle's
/// signature satisfies the requirement and the person asked to restart.
@MainActor @Observable
public final class UpdateInstaller {
    public enum Failure: Error, Equatable {
        case download, checksum, signature, install
    }

    public enum Phase: Equatable {
        case idle
        case downloading(Double)
        case verifying
        case ready
        case installing
        case failed(Failure)
    }

    static let archiveLimit = 500 << 20
    static let checksumsLimit = 64 << 10
    nonisolated private static let bundleID = "app.panecord.PaneCord"

    public static let shared = UpdateInstaller()

    public private(set) var phase: Phase = .idle
    /// The release `phase` is about.
    public private(set) var version: String?

    @ObservationIgnored private let app: URL
    @ObservationIgnored private let currentVersion: String?
    /// The code requirement a downloaded app must satisfy. Nil when this build has no Apple team
    /// identity, because nothing could then prove an update comes from the same developer.
    @ObservationIgnored private let requirement: String?
    @ObservationIgnored private let configuration: URLSessionConfiguration
    @ObservationIgnored private let relaunch: @MainActor (URL) -> Void
    @ObservationIgnored private(set) var task: Task<Void, Never>?
    @ObservationIgnored private(set) var staging: URL?

    init(app: URL = Bundle.main.bundleURL,
         currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "PaneCordReleaseVersion") as? String,
         requirement: String? = UpdateInstaller.runningRequirement(),
         configuration: URLSessionConfiguration = .ephemeral,
         relaunch: @escaping @MainActor (URL) -> Void = UpdateInstaller.restart) {
        self.app = app
        self.currentVersion = currentVersion
        self.requirement = requirement
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        self.configuration = configuration
        self.relaunch = relaunch
    }

    /// Whether this release can be installed in place; otherwise the browser download remains.
    public func canInstall(_ release: AppRelease) -> Bool {
        requirement != nil && release.archive != nil && release.checksums != nil && app.pathExtension == "app"
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    /// The phase for one release: a download of an older one says nothing about a newer one.
    public func phase(for release: AppRelease) -> Phase { version == release.version ? phase : .idle }

    public func download(_ release: AppRelease) {
        guard canInstall(release), let archive = release.archive, let checksums = release.checksums,
              phase != .installing else { return }
        if version == release.version, task != nil || phase == .ready { return }
        cancel()
        version = release.version
        phase = .downloading(0)
        task = Task { await prepare(release.version, archive: archive, checksums: checksums) }
    }

    public func cancel() {
        guard phase != .installing else { return }
        task?.cancel()
        task = nil
        discard()
        phase = .idle
    }

    /// The person's confirmation: checks the staged bundle once more, swaps it in atomically
    /// and restarts.
    public func installAndRestart() async {
        guard phase == .ready, let staging, let version else { return }
        phase = .installing
        let staged = staging.appendingPathComponent("unpacked/PaneCord.app")
        do {
            try await verify(staged, version: version)
            // Same-volume swap, as in scripts/install-bundle.swift: the app is either the old
            // bundle or the new one, never half of each.
            guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.install }
        } catch {
            discard()
            phase = .failed(error as? Failure ?? .install)
            return
        }
        discard()
        relaunch(app)
    }

    private func discard() {
        if let staging { try? FileManager.default.removeItem(at: staging) }
        staging = nil
    }

    private func prepare(_ release: String, archive: URL, checksums: URL) async {
        var folder: URL?
        do {
            // A download cancelled before this task ran must not take over `staging`.
            try Task.checkCancellation()
            // On the app's own volume, so the final swap is a rename.
            let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                                   appropriateFor: app, create: true)
            folder = work
            staging = work
            let sums = work.appendingPathComponent("SHA256SUMS")
            let zip = work.appendingPathComponent("update.zip")
            try await ReleaseTransfer.download(checksums, to: sums, limit: Self.checksumsLimit,
                                               configuration: configuration) { _ in }
            try await ReleaseTransfer.download(archive, to: zip, limit: Self.archiveLimit,
                                               configuration: configuration) { fraction in
                Task { @MainActor [weak self] in
                    guard let self, self.staging == work, case .downloading(let shown) = self.phase,
                          fraction > shown else { return }
                    self.phase = .downloading(fraction)
                }
            }
            try Task.checkCancellation()
            phase = .verifying
            let expected = Self.checksum(for: archive.lastPathComponent,
                                         in: (try? String(contentsOf: sums, encoding: .utf8)) ?? "")
            let actual = try await Task.detached { try Self.sha256(of: zip) }.value
            guard let expected, expected == actual else { throw Failure.checksum }
            let unpacked = work.appendingPathComponent("unpacked")
            guard await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) else {
                throw Failure.install
            }
            try await verify(unpacked.appendingPathComponent("PaneCord.app"), version: release)
            try Task.checkCancellation()
            phase = .ready
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            // Cancelled or replaced: the newer state is not this task's to change.
            guard !Task.isCancelled else { return }
            staging = nil
            phase = .failed(error as? Failure ?? .download)
        }
        if !Task.isCancelled { task = nil }
    }

    /// A real bundle, signed as required, that is this release and newer than what runs.
    private func verify(_ bundle: URL, version release: String) async throws {
        let values = try? bundle.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard let requirement, values?.isSymbolicLink == false, values?.isDirectory == true,
              await Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", bundle.path])
        else { throw Failure.signature }
        // Read the file itself: Bundle(url:) caches by path.
        let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Self.bundleID,
              let found = (info?["PaneCordReleaseVersion"] as? String).flatMap(ReleaseVersion.init),
              found == ReleaseVersion(release),
              let current = currentVersion.flatMap(ReleaseVersion.init), found > current
        else { throw Failure.signature }
    }

    /// The hex digest a `shasum -a 256` list gives for one file, when it names it exactly once.
    nonisolated static func checksum(for name: String, in list: String) -> String? {
        let matches = list.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            let file = parts[1].drop { $0 == " " || $0 == "*" }
            return file == name && parts[0].count == 64 ? parts[0].lowercased() : nil
        }
        return matches.count == 1 ? matches[0] : nil
    }

    nonisolated static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hash.update(data: chunk) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) async -> Bool {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }

    /// The same Developer ID requirement `scripts/package-release.sh` enforces, for the team
    /// that signed the running app. Nil for ad-hoc and self-signed builds.
    nonisolated public static func runningRequirement() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        else { return nil }
        return requirement(team: team)
    }

    nonisolated static func requirement(team: String) -> String? {
        guard team.count == 10, team.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return "anchor apple generic and identifier \"\(bundleID)\" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Opens the new bundle once this process has exited, then quits.
    public static func restart(_ app: URL) {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", #"while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open "$2""#,
                            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path]
        try? helper.run()
        // An open sheet, such as the one holding the button just clicked, would refuse the quit.
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        NSApp.terminate(nil)
    }
}

/// One HTTPS download of a release asset to a file, under a size cap. All delegate callbacks
/// arrive on the session's serial queue.
final class ReleaseTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// Where GitHub serves release assets from.
    private static let hosts: Set = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]

    static func isReleaseAsset(_ url: URL) -> Bool {
        UpdateChecker.isGitHub(url) && url.path.hasPrefix("/MateuszJuszczyk/PaneCord/releases/download/")
            && !url.pathComponents.contains("..")
    }

    static func allowsRedirect(_ url: URL) -> Bool {
        url.scheme == "https" && url.port == nil && url.user == nil && url.password == nil
            && hosts.contains(url.host?.lowercased() ?? "")
    }

    private let file: FileHandle
    private let limit: Int
    private let progress: @Sendable (Double) -> Void
    private var received = 0
    private var expected: Int64 = -1
    private var accepted = false
    private var continuation: CheckedContinuation<Void, Error>?

    private init(file: FileHandle, limit: Int, progress: @escaping @Sendable (Double) -> Void) {
        self.file = file
        self.limit = limit
        self.progress = progress
    }

    static func download(_ url: URL, to destination: URL, limit: Int, configuration: URLSessionConfiguration,
                         progress: @escaping @Sendable (Double) -> Void) async throws {
        guard isReleaseAsset(url), FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw UpdateInstaller.Failure.download
        }
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        let routed = configuration.copy() as! URLSessionConfiguration
        NetworkProxy.current?.apply(to: routed)
        let transfer = ReleaseTransfer(file: handle, limit: limit, progress: progress)
        let session = URLSession(configuration: routed, delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("PaneCord", forHTTPHeaderField: "User-Agent")
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.continuation = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.allowsRedirect(url) else {
            completionHandler(nil)
            task.cancel()
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, Self.allowsRedirect(url), response.expectedContentLength <= Int64(limit) else {
            completionHandler(.cancel)
            return
        }
        accepted = true
        expected = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - received, (try? file.write(contentsOf: data)) != nil else {
            accepted = false
            dataTask.cancel()
            return
        }
        let before = percent
        received += data.count
        if percent != before { progress(Double(percent) / 100) }
    }

    private var percent: Int { expected > 0 ? min(100, Int(Int64(received) * 100 / expected)) : 0 }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error == nil, accepted { continuation?.resume() }
        else { continuation?.resume(throwing: UpdateInstaller.Failure.download) }
        continuation = nil
    }
}
