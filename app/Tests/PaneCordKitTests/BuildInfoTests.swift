import Testing
@testable import PaneCordKit

struct BuildInfoTests {
    private let revision = String(repeating: "a", count: 40)

    @Test func bundledIdentity() {
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.0.1", "PaneCordGitRevision": revision,
                                      "PaneCordGitDirty": false, "PaneCordBuildConfiguration": "release"])
        #expect(info.displayString == "Version 0.0.1 · aaaaaaaaaaaa · release")
    }

    @Test func diagnosticBuildNumberDistinguishesRepeatedVersions() {
        for number in ["685", "686"] {
            let info = BuildInfo(values: ["CFBundleShortVersionString": "1.2.0-beta.1", "CFBundleVersion": number,
                                          "PaneCordGitRevision": revision, "PaneCordGitDirty": true,
                                          "PaneCordBuildConfiguration": "debug"])
            #expect(info.displayString == "Version 1.2.0-beta.1 · #\(number) · aaaaaaaaaaaa · modified · debug")
        }
    }

    @Test func prereleaseVersionKeepsTheLabelForDiagnostics() {
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.2.0", "PaneCordReleaseVersion": "0.2.0-rc.1"])
        #expect(info.releaseVersion == "0.2.0-rc.1")
        #expect(info.displayString.contains("0.2.0-rc.1"))
    }

    @Test func modifiedIdentity() {
        let info = BuildInfo(values: ["PaneCordGitRevision": revision, "PaneCordGitDirty": true])
        #expect(info.displayString == "Development build · aaaaaaaaaaaa · modified")
    }

    @Test func missingOrMalformedIdentityIsUnknown() {
        #expect(BuildInfo(values: [:]).displayString == "Development build · revision unknown")
        #expect(BuildInfo(values: ["PaneCordGitRevision": revision]).displayString.contains("revision unknown"))
        #expect(BuildInfo(values: ["PaneCordGitRevision": "bad", "PaneCordGitDirty": false]).displayString.contains("revision unknown"))
    }
}
