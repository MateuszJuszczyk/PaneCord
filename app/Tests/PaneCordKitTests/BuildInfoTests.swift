import Testing
@testable import PaneCordKit

struct BuildInfoTests {
    private let revision = String(repeating: "a", count: 40)

    @Test func bundledIdentity() {
        let info = BuildInfo(values: ["CFBundleShortVersionString": "0.0.1", "PaneCordGitRevision": revision,
                                      "PaneCordGitDirty": false, "PaneCordBuildConfiguration": "release"])
        #expect(info.displayString == "Version 0.0.1 · aaaaaaaaaaaa · release")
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
