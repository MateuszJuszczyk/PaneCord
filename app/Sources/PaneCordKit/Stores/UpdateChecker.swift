import Foundation
import Observation
import PaneCordCore

/// A published release of PaneCord.
public struct AppRelease: Equatable, Sendable {
    public let version: String
    public let name: String
    public let notes: String
    /// The release page on GitHub.
    public let page: URL
    /// The app archive, when the release attached one.
    public let download: URL?
    /// The zipped app and the release's `SHA256SUMS`, which an in-place update needs.
    public var archive: URL? = nil
    public var checksums: URL? = nil
}

/// A dotted version such as `1.2.0` or `v1.3.0-beta.2`, ordered numerically. A pre-release
/// sorts before the same numbers without one.
struct ReleaseVersion: Comparable, Equatable {
    let numbers: [Int]
    let prerelease: [Substring]

    init?(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.first == "v" || value.first == "V" { value.removeFirst() }
        let core = value.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard !parts.isEmpty, numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        self.numbers = numbers
        let suffix = value.dropFirst(core.count).prefix { $0 != "+" }
        prerelease = suffix.isEmpty ? [] : suffix.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard suffix.isEmpty || prerelease.allSatisfy({ part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                && !(part.count > 1 && part.first == "0" && part.allSatisfy(\.isNumber))
        }) else { return nil }
    }

    static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left < right }
        }
        if lhs.prerelease.isEmpty || rhs.prerelease.isEmpty { return rhs.prerelease.isEmpty && !lhs.prerelease.isEmpty }
        for (left, right) in zip(lhs.prerelease, rhs.prerelease) where left != right {
            let numeric = left.allSatisfy(\.isNumber)
            if numeric != right.allSatisfy(\.isNumber) { return numeric }
            if numeric && left.count != right.count { return left.count < right.count }
            return left < right
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }

    static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        !(lhs < rhs) && !(rhs < lhs)
    }
}

/// Checks GitHub for a newer PaneCord release. It reads one public endpoint and sends no
/// account data. `UpdateInstaller` does any installing, only for builds with a signing certificate.
@MainActor @Observable
public final class UpdateChecker {
    public enum State: Equatable {
        case idle
        case checking
        case upToDate
        /// GitHub answered 404: no release is publicly visible. Either nothing is published or
        /// the repository is private, which GitHub reports the same way to an unauthenticated
        /// request, so this must not claim that nothing has been published.
        case noReleases
        /// This build was packaged with update checks off (`PaneCordUpdatesEnabled` = false),
        /// as private builds are. Nothing is ever requested.
        case unavailable
        case available(AppRelease)
        case failed
    }

    public static let automaticKey = "PaneCordCheckForUpdates"
    /// Info.plist key written by `scripts/bundle-app.sh`. Absent means enabled, so an
    /// unbundled run and any future public build need no change.
    public static let enabledInfoKey = "PaneCordUpdatesEnabled"
    private static let attemptKey = "PaneCordUpdateAttempt"
    private static let lastCheckKey = "PaneCordLastUpdateCheck"
    private static let dismissedKey = "PaneCordDismissedUpdate"
    static let endpoint = URL(string: "https://api.github.com/repos/MateuszJuszczyk/PaneCord/releases?per_page=30")!
    static let interval: TimeInterval = 24 * 60 * 60

    public static let shared = UpdateChecker()

    public private(set) var state: State = .idle
    /// Whether the result sheet is showing.
    public var isPresented = false
    /// A newer release the person has not waved away, for the banner.
    public var banner: AppRelease? {
        guard case .available(let release) = state, release.version != dismissedVersion else { return nil }
        return release
    }

    public let currentVersion: String?
    /// False for builds packaged without update checks. The app never asks GitHub then.
    public let updatesEnabled: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fetch: @Sendable (URLRequest) async throws -> (Data, Int)
    @ObservationIgnored private let now: @Sendable () -> Date
    private var dismissedVersion: String?

    public init(currentVersion: String? = Bundle.main.object(forInfoDictionaryKey: "PaneCordReleaseVersion") as? String
                    ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                updatesEnabled: Bool = Bundle.main.object(forInfoDictionaryKey: UpdateChecker.enabledInfoKey) as? Bool ?? true,
                defaults: UserDefaults = .standard,
                now: @escaping @Sendable () -> Date = { Date() },
                fetch: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = UpdateChecker.load) {
        self.currentVersion = currentVersion
        self.updatesEnabled = updatesEnabled
        self.state = updatesEnabled ? .idle : .unavailable
        self.defaults = defaults
        self.now = now
        self.fetch = fetch
        self.dismissedVersion = defaults.string(forKey: Self.dismissedKey)
        defaults.register(defaults: [Self.automaticKey: true])
    }

    public var checksAutomatically: Bool { defaults.bool(forKey: Self.automaticKey) }

    /// A launch-time check: only when enabled, and at most once a day.
    public func checkIfDue() async {
        guard updatesEnabled, checksAutomatically, currentVersion != nil else { return }
        let last = defaults.double(forKey: Self.lastCheckKey)
        let attempted = defaults.double(forKey: Self.attemptKey)
        let current = now().timeIntervalSince1970
        guard current - last >= Self.interval, current - attempted >= 15 * 60 else { return }
        await check()
    }

    /// The menu command: always checks and shows the result.
    public func checkNow() async {
        isPresented = true
        await check()
    }

    public func dismissBanner() {
        guard case .available(let release) = state else { return }
        dismissedVersion = release.version
        defaults.set(release.version, forKey: Self.dismissedKey)
    }

    /// Checks without presenting anything, for a screen that shows the state itself.
    public func check() async {
        guard updatesEnabled else { state = .unavailable; return }
        guard state != .checking else { return }
        state = .checking
        defaults.set(now().timeIntervalSince1970, forKey: Self.attemptKey)
        var request = URLRequest(url: Self.endpoint)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("PaneCord", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15
        do {
            let (data, status) = try await fetch(request)
            guard status == 404 || status == 200, data.count < 1 << 20 else { state = .failed; return }
            let feed = status == 404 ? [] : try Self.releases(from: data)
            if feed.isEmpty {
                defaults.set(now().timeIntervalSince1970, forKey: Self.lastCheckKey)
                state = .noReleases
                return
            }
            guard let release = feed.max(by: { ReleaseVersion($0.version)! < ReleaseVersion($1.version)! }),
                  let latest = ReleaseVersion(release.version) else { state = .failed; return }
            defaults.set(now().timeIntervalSince1970, forKey: Self.lastCheckKey)
            // An unbundled development run has no version to compare against: show what is
            // published rather than claiming it is up to date.
            guard let current = currentVersion.flatMap(ReleaseVersion.init) else { state = .available(release); return }
            state = latest > current ? .available(release) : .upToDate
        } catch {
            state = .failed
        }
    }

    private struct Payload: Decodable {
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        let tag_name: String
        let name: String?
        let body: String?
        let html_url: URL
        let draft: Bool?
        let assets: [Asset]?
    }

    /// Include prereleases and compare tags independently of publication order.
    static func releases(from data: Data) throws -> [AppRelease] {
        let feed = try JSONDecoder().decode([Payload].self, from: data)
        return feed.compactMap { release(from: $0) }
    }

    private static func release(from payload: Payload) -> AppRelease? {
        guard payload.draft != true, isGitHub(payload.html_url),
              ReleaseVersion(payload.tag_name) != nil,
              payload.html_url.path == "/MateuszJuszczyk/PaneCord/releases/tag/\(payload.tag_name)" else { return nil }
        let assets = (payload.assets ?? []).filter {
            isGitHub($0.browser_download_url) && !$0.name.contains("/")
                && $0.browser_download_url.path == "/MateuszJuszczyk/PaneCord/releases/download/\(payload.tag_name)/\($0.name)"
        }
        let download = assets.first {
            let name = $0.name.lowercased()
            return name.hasSuffix(".dmg") || name.hasSuffix(".zip")
        }?.browser_download_url
        let zips = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        let preferred = zips.first { $0.name.hasSuffix("-macOS-universal.zip") }
            ?? zips.first { $0.name.hasSuffix("-macOS-arm64.zip") }
            ?? zips.first
        let archive = preferred?.browser_download_url
        let checksums = assets.first { $0.name == "SHA256SUMS" }?.browser_download_url
        let title = payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        return AppRelease(version: payload.tag_name, name: title?.isEmpty == false ? title! : payload.tag_name,
                          notes: String((payload.body ?? "").prefix(8_000)), page: payload.html_url, download: download,
                          archive: archive, checksums: checksums)
    }

    nonisolated static func isGitHub(_ url: URL) -> Bool {
        url.scheme == "https" && url.host?.lowercased() == "github.com" && url.port == nil
            && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
    }

    @Sendable nonisolated public static func load(_ request: URLRequest) async throws -> (Data, Int) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        NetworkProxy.current?.apply(to: configuration)
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 1 << 20
        guard response.expectedContentLength < limit else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit - 1 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
