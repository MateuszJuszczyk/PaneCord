import PaneCordCore
import Testing

@testable import PaneCordKit

struct ClientIdentityTests {
    private func view(
        os: String = "Mac OS X",
        osArch: String = "arm64",
        systemLocale: String = "en-US",
        launchID: String = "3f2a1b4c-5d6e-4f70-8a9b-0c1d2e3f4a5b"
    ) -> ClientIdentityView {
        ClientIdentityView(
            os: os,
            browser: "PaneCord",
            clientVersion: "0.1.0",
            osArch: osArch,
            systemLocale: systemLocale,
            launchId: launchID,
            profileVersion: 2
        )
    }

    @Test func theMachineStringJoinsTheThreeFields() {
        #expect(ClientIdentity(view()).machineString == "Mac OS X · arm64 · en-US")
    }

    @Test func anEmptyFieldIsLeftOutRatherThanLeavingASeparator() {
        #expect(ClientIdentity(view(osArch: "")).machineString == "Mac OS X · en-US")
        #expect(ClientIdentity(view(os: "", osArch: "", systemLocale: "")).machineString == "")
    }

    @Test func theLaunchStringIsTheFirstEightCharacters() {
        #expect(ClientIdentity(view()).launchString == "3f2a1b4c")
    }

    @Test func aShortLaunchIdIsNotPadded() {
        #expect(ClientIdentity(view(launchID: "abc")).launchString == "abc")
        #expect(ClientIdentity(view(launchID: "")).launchString == "")
    }

    @Test func theCoreReportsTheMachinesOwnIdentity() {
        let identity = ClientIdentity(clientIdentity())
        #expect(identity.browser == "Discord Client")
        #expect(!identity.os.isEmpty)
        #expect(!identity.osArch.isEmpty)
        #expect(identity.systemLocale.count == 5)
        #expect(identity.launchID.count == 36)
        #expect(identity.profileVersion == 2)
        #expect(!identity.machineString.isEmpty)
    }

    @Test func oneLaunchPresentsOneIdentity() {
        #expect(clientIdentity() == clientIdentity())
    }
}
