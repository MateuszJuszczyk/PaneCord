import Foundation
import Testing
@testable import PaneCordKit

@Test func releaseVersionsCompareNumerically() {
    func newer(_ a: String, _ b: String) -> Bool { ReleaseVersion(a)! > ReleaseVersion(b)! }
    #expect(newer("v0.10.0", "0.9.9"))
    #expect(newer("1.0", "0.9"))
    #expect(newer("1.0.0", "1.0.0-beta.1"), "the release is newer than its pre-release")
    #expect(newer("1.0-beta.10", "1.0-beta.2"))
    #expect(newer("1.0-rc.1", "1.0-beta.10"))
    #expect(newer("1.0-beta.1", "1.0-beta"))
    #expect(newer("1.0-alpha", "1.0-99"))
    #expect(ReleaseVersion("1.0-beta.1+build") == ReleaseVersion("1.0-beta.1"))
    #expect(ReleaseVersion("1.0-beta.") == nil)
    #expect(!newer("1.0", "1.0.0"))
    #expect(ReleaseVersion("nightly") == nil)
    #expect(ReleaseVersion("1..2") == nil)
}

private final class FakeFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [(String, Int)]
    private(set) var requests: [URLRequest] = []
    init(_ responses: [(String, Int)]) { self.responses = responses }
    func fetch(_ request: URLRequest) async throws -> (Data, Int) {
        let next = lock.withLock { () -> (String, Int) in
            requests.append(request)
            return responses.isEmpty ? ("", 500) : responses.removeFirst()
        }
        return (Data(next.0.utf8), next.1)
    }
}

private func release(_ tag: String, page: String? = nil,
                     asset: String? = nil) -> String {
    let page = page ?? "https://github.com/MateuszJuszczyk/PaneCord/releases/tag/\(tag)"
    let asset = asset ?? "https://github.com/MateuszJuszczyk/PaneCord/releases/download/\(tag)/PaneCord.zip"
    return #"[{"tag_name":"\#(tag)","name":"","body":"- fixes","html_url":"\#(page)","draft":false,"assets":[{"name":"PaneCord.zip","browser_download_url":"\#(asset)"}]}]"#
}

private func scratchDefaults() -> UserDefaults {
    let name = "PaneCordTests.updates.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@MainActor @Test func aNewerReleaseIsOfferedUntilDismissed() async {
    let feed = FakeFeed([(release("v1.2.0"), 200)])
    let defaults = scratchDefaults()
    let checker = UpdateChecker(currentVersion: "1.1.0", defaults: defaults, fetch: { try await feed.fetch($0) })
    await checker.checkNow()
    #expect(checker.isPresented)
    #expect(checker.banner?.version == "v1.2.0")
    #expect(checker.banner?.name == "v1.2.0")
    #expect(checker.banner?.download?.lastPathComponent == "PaneCord.zip")
    checker.dismissBanner()
    #expect(checker.banner == nil)
    #expect(feed.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
}

@MainActor @Test func noReleaseAndFailuresAreSaidPlainly() async {
    let feed = FakeFeed([("{}", 404), ("oops", 500), (release("v1.0.0"), 200)])
    let checker = UpdateChecker(currentVersion: "1.0.0", defaults: scratchDefaults(), fetch: { try await feed.fetch($0) })
    await checker.checkNow()
    #expect(checker.state == .noReleases)
    await checker.checkNow()
    #expect(checker.state == .failed)
    await checker.checkNow()
    #expect(checker.state == .upToDate)
}

@MainActor @Test func automaticChecksFollowTheSettingAndRunOnceADay() async {
    let feed = FakeFeed([(release("v2.0.0"), 200), (release("v2.0.0"), 200)])
    let defaults = scratchDefaults()
    let checker = UpdateChecker(currentVersion: "1.0.0", defaults: defaults, fetch: { try await feed.fetch($0) })
    #expect(checker.checksAutomatically, "on by default")
    defaults.set(false, forKey: UpdateChecker.automaticKey)
    await checker.checkIfDue()
    #expect(feed.requests.isEmpty)
    defaults.set(true, forKey: UpdateChecker.automaticKey)
    await checker.checkIfDue()
    await checker.checkIfDue()
    #expect(feed.requests.count == 1)
    #expect(!checker.isPresented, "a launch check only shows the banner")
}

@MainActor @Test func onlyGitHubLinksAreEverOffered() {
    #expect((try? UpdateChecker.releases(from: Data(release("v1.0", page: "https://evil.example/release").utf8)).first) == nil)
    #expect((try? UpdateChecker.releases(from: Data(release("v1.0", page: "http://github.com/x").utf8)).first) == nil)
    let value = (try? UpdateChecker.releases(from: Data(release("v1.0", asset: "https://evil.example/PaneCord.zip").utf8)).first)
    #expect(value?.download == nil)
}

/// A `swift run` build has no version: it shows what is published and never claims to be current.
@MainActor @Test func anUnversionedBuildNeverChecksByItself() async {
    let feed = FakeFeed([(release("v2.0.0"), 200)])
    let checker = UpdateChecker(currentVersion: nil, defaults: scratchDefaults(), fetch: { try await feed.fetch($0) })
    await checker.checkIfDue()
    #expect(feed.requests.isEmpty)
    await checker.check()
    #expect(checker.banner?.version == "v2.0.0")
    #expect(!checker.isPresented)
}

/// A build made after v0.1.0 carries that tag's version, so it is up to date with it. A `-dev`
/// suffix would sort before the tag and offer v0.1.0 to a newer build, which is why
/// scripts/resolve-version.sh never adds one.
@MainActor @Test func aBuildAfterTheLatestTagIsUpToDateOnlyWithoutADevSuffix() async {
    let feed = FakeFeed([(release("v0.1.0"), 200), (release("v0.1.0"), 200)])
    let clean = UpdateChecker(currentVersion: "0.1.0", defaults: scratchDefaults(), fetch: { try await feed.fetch($0) })
    await clean.check()
    #expect(clean.state == .upToDate)
    let suffixed = UpdateChecker(currentVersion: "0.1.0-dev", defaults: scratchDefaults(), fetch: { try await feed.fetch($0) })
    await suffixed.check()
    if case .available = suffixed.state {} else { Issue.record("a -dev build sorts before its tag") }
}

@MainActor @Test func updatesAreEnabledUnlessTheBundleTurnsThemOff() {
    let checker = UpdateChecker(currentVersion: "1.0.0", defaults: scratchDefaults())
    #expect(checker.updatesEnabled, "an unbundled or future public build needs no key")
    #expect(checker.state == .idle)
}

@MainActor @Test func aBuildWithUpdatesOffNeverAsksGitHub() async {
    let feed = FakeFeed([(release("v2.0.0"), 200)])
    let defaults = scratchDefaults()
    defaults.set(true, forKey: UpdateChecker.automaticKey)
    let checker = UpdateChecker(currentVersion: "1.0.0", updatesEnabled: false, defaults: defaults,
                                fetch: { try await feed.fetch($0) })
    #expect(checker.state == .unavailable)
    await checker.checkIfDue()
    #expect(feed.requests.isEmpty, "no launch-time request")
    await checker.checkNow()
    #expect(checker.isPresented, "the menu command still answers")
    #expect(checker.state == .unavailable)
    await checker.check()
    #expect(feed.requests.isEmpty)
    #expect(checker.banner == nil)
}

@Test func updateMessagesDoNotClaimNothingWasPublished() {
    let unavailable = LocalizedString.string("updates.unavailable")
    #expect(unavailable != "updates.unavailable" && !unavailable.isEmpty)
    // GitHub answers 404 for a private repository too, so the 404 message must not say
    // that nothing has been published.
    #expect(!LocalizedString.string("updates.noReleases").contains("published yet"))
}

@MainActor @Test func updateLinksMustMatchProjectAndVersion() {
    let other = release("v1.2", page: "https://github.com/other/PaneCord/releases/tag/v1.2")
    #expect((try? UpdateChecker.releases(from: Data(other.utf8)).first) == nil)
    let stale = release("v1.2", asset: "https://github.com/MateuszJuszczyk/PaneCord/releases/download/v1.0/PaneCord.zip")
    #expect((try? UpdateChecker.releases(from: Data(stale.utf8)).first)?.download == nil)
}

@MainActor @Test func universalArchiveIsPreferredWithAnArm64Fallback() {
    let tag = "v2.0.0"
    let base = "https://github.com/MateuszJuszczyk/PaneCord/releases/download/\(tag)/"
    func feed(_ names: [String]) -> Data {
        let assets = names.map {
            #"{"name":"\#($0)","browser_download_url":"\#(base)\#($0)"}"#
        }.joined(separator: ",")
        let json = #"[{"tag_name":"\#(tag)","name":"","body":"","html_url":"https://github.com/MateuszJuszczyk/PaneCord/releases/tag/\#(tag)","draft":false,"assets":[\#(assets)]}]"#
        return Data(json.utf8)
    }
    let both = feed(["PaneCord-2.0.0-macOS-arm64.zip", "PaneCord-2.0.0-macOS-universal.zip"])
    #expect((try? UpdateChecker.releases(from: both).first)?.archive?.lastPathComponent == "PaneCord-2.0.0-macOS-universal.zip")
    let arm64 = feed(["PaneCord-2.0.0-macOS-arm64.zip"])
    #expect((try? UpdateChecker.releases(from: arm64).first)?.archive?.lastPathComponent == "PaneCord-2.0.0-macOS-arm64.zip")
    let generic = feed(["PaneCord.zip"])
    #expect((try? UpdateChecker.releases(from: generic).first)?.archive?.lastPathComponent == "PaneCord.zip")
}

@MainActor @Test func failedUpdateCheckRetriesBeforeTomorrow() async {
    let defaults = scratchDefaults()
    let feed = FakeFeed([("", 500), (release("v2.0"), 200)])
    for elapsed in [0, 60, 901] {
        let checker = UpdateChecker(currentVersion: "1.0", defaults: defaults,
            now: { Date(timeIntervalSince1970: 1_700_000_000 + Double(elapsed)) },
            fetch: { try await feed.fetch($0) })
        await checker.checkIfDue()
    }
    #expect(feed.requests.count == 2)
}

@MainActor @Test func betaReleasesAreDiscoveredInAnyOrder() async {
    let tags = ["v0.1.0", "v0.2.0-beta.10", "v0.2.0-beta.2"]
    let list = tags.map { release($0).dropFirst().dropLast() }.joined(separator: ",")
    let feed = FakeFeed([("[\(list)]", 200), ("[]", 200)])
    let checker = UpdateChecker(currentVersion: "0.2.0-beta.1", defaults: scratchDefaults(), fetch: feed.fetch)
    await checker.check()
    #expect(feed.requests.first?.url?.path == "/repos/MateuszJuszczyk/PaneCord/releases")
    #expect(checker.banner?.version == "v0.2.0-beta.10")
    await checker.check()
    #expect(checker.state == .noReleases)
}
