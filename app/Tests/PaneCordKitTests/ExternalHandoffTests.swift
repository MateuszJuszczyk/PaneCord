import Foundation
import Testing
@testable import PaneCordKit

@Suite struct ExternalHandoffTests {
    @MainActor private final class Recorder {
        var launched: [URL] = []
        var confirmed: [String] = []
    }

    @Test func officialDiscordDestinationsAreHttpsOnDiscordCom() {
        #expect(ExternalHandoff.loginURL.absoluteString == "https://discord.com/login")
        #expect(ExternalHandoff.appDirectoryURL.absoluteString == "https://discord.com/discovery/applications")
        #expect(ExternalHandoff.activityURL(code: "AbC-123_xy")?.absoluteString == "https://discord.com/invite/AbC-123_xy")
        #expect(ExternalHandoff.activityURL(code: "  abc123  ")?.absoluteString == "https://discord.com/invite/abc123")

        for invalid in ["", "   ", "../evil", "abc?redirect=https://evil.example", "abc#frag", "abc def", "abc/def", "abc\\def", "ąę"] {
            #expect(ExternalHandoff.activityURL(code: invalid) == nil, "should reject code: \(invalid)")
        }
    }

    @Test func signInProblemsExposeExpectedBrowserURLs() {
        #expect(SignInProblem.newLocation.browserURL == nil)
        #expect(SignInProblem.actionRequired.browserURL == ExternalHandoff.loginURL)
        #expect(SignInProblem.unsupportedSecondFactor.browserURL == ExternalHandoff.loginURL)
        #expect(SignInProblem(.UnsupportedMfa)?.browserURL == ExternalHandoff.loginURL)
    }

    @Test @MainActor func allHandoffURLsRouteDirectlyThroughURLOpenPolicyToBrowser() {
        let activityURL = ExternalHandoff.activityURL(code: "activity42")!
        let destinations = [
            activityURL,
            ExternalHandoff.loginURL,
            ExternalHandoff.appDirectoryURL,
        ]
        for url in destinations {
            #expect(URLOpenPolicy.decide(url) == .open(url), "\(url)")
            #expect(url.scheme == "https")
            #expect(url.host == "discord.com")
        }

        let recorder = Recorder()
        let router = ExternalURLRouter(
            confirm: { destination in
                recorder.confirmed.append(destination)
                return false
            },
            launch: { recorder.launched.append($0) }
        )

        // Calling open(_:) with no inApp handler sends every handoff URL to the browser
        // without triggering a confirmation alert or deep-link hijack.
        for url in destinations {
            router.open(url)
        }
        #expect(recorder.confirmed.isEmpty)
        #expect(recorder.launched == destinations)
    }

    @Test func handoffStringsExistInAllFifteenLocalizations() throws {
        let root = try #require(LocalizedString.bundle.resourceURL)
        let entries = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let languages = entries
            .filter { $0.hasSuffix(".lproj") }
            .map { String($0.dropLast(".lproj".count)) }
            .sorted()
        #expect(languages.count == 15)

        let keys = [
            "activities.openInDiscord",
            "signIn.continueOnDiscord",
            "signIn.problem.unsupportedSecondFactor",
            "signIn.useQr",
            "members.integrations.readOnly",
            "members.integrations.openAppDirectory",
        ]

        let enData = try Data(contentsOf: root.appendingPathComponent("en.lproj/Localizable.strings"))
        let en = try #require(PropertyListSerialization.propertyList(from: enData, options: [], format: nil) as? [String: String])

        for language in languages {
            let data = try Data(contentsOf: root.appendingPathComponent("\(language).lproj/Localizable.strings"))
            let table = try #require(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: String])
            for key in keys {
                let value = try #require(table[key], "missing \(key) in \(language)")
                #expect(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "empty \(key) in \(language)")
                if language != "en" {
                    #expect(value != en[key], "untranslated \(key) in \(language)")
                }
            }
        }
    }
}
