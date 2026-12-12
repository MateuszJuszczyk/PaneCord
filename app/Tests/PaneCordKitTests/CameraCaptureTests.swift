import Foundation
import Testing
@testable import PaneCordKit

@Suite struct CameraCaptureTests {
    private let builtIn = CameraDevice(id: "built-in", name: "FaceTime HD Camera")
    private let external = CameraDevice(id: "external", name: "Studio Camera")

    @Test func savedDeviceWinsOverTheSystemDefault() {
        let devices = [builtIn, external]
        #expect(CameraDeviceSelection.select(from: devices, savedID: "external", defaultID: "built-in") == external)
    }

    @Test func noSelectionFallsBackToTheSystemDefault() {
        let devices = [builtIn, external]
        #expect(CameraDeviceSelection.select(from: devices, savedID: nil, defaultID: "external") == external)
    }

    @Test func goneSavedDeviceFallsBackToTheDefault() {
        let devices = [builtIn, external]
        #expect(CameraDeviceSelection.select(from: devices, savedID: "unplugged", defaultID: "built-in") == builtIn)
    }

    @Test func publishingNeverFallsBackWhenTheExplicitSelectionDisappears() {
        #expect(CameraDeviceSelection.select(from: [builtIn], savedID: external.id,
                                              defaultID: builtIn.id, publishing: true) == nil)
        #expect(CameraDeviceSelection.select(from: [builtIn], savedID: nil,
                                              defaultID: builtIn.id, publishing: true) == builtIn)
    }

    @Test func noDefaultFallsBackToTheFirstDevice() {
        #expect(CameraDeviceSelection.select(from: [builtIn, external], savedID: nil, defaultID: nil) == builtIn)
        #expect(CameraDeviceSelection.select(from: [builtIn, external], savedID: "unplugged", defaultID: "gone") == builtIn)
    }

    @Test func noDevicesSelectNothing() {
        #expect(CameraDeviceSelection.select(from: [], savedID: "external", defaultID: "built-in") == nil)
    }

    @Test func permissionStartsUndecidedAndAsksOnce() {
        var machine = CameraPermissionMachine()
        #expect(machine.state == .unknown)
        #expect(!machine.canCapture)
        let asked = machine.beginRequest()
        #expect(asked)
        #expect(machine.state == .requesting)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
        #expect(machine.state == .requesting)
    }

    @Test func grantedRequestAllowsCapture() {
        var machine = CameraPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: true)
        #expect(machine.state == .granted)
        #expect(machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func deniedRequestIsItsOwnState() {
        var machine = CameraPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        #expect(!machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func anAnswerWithoutARequestIsIgnored() {
        var machine = CameraPermissionMachine()
        machine.resolve(granted: true)
        #expect(machine.state == .unknown)
        #expect(!machine.canCapture)
    }

    @Test func systemStatusDecidesAnUndecidedMachine() {
        var denied = CameraPermissionMachine()
        denied.adopt(.denied)
        #expect(denied.state == .denied)
        var restricted = CameraPermissionMachine()
        restricted.adopt(.restricted)
        #expect(restricted.state == .restricted)
        var granted = CameraPermissionMachine()
        granted.adopt(.granted)
        #expect(granted.canCapture)
        var undecided = CameraPermissionMachine()
        undecided.adopt(.notDetermined)
        #expect(undecided.state == .unknown)
    }

    @Test func aRequestInFlightIsNotInterruptedByAStaleRead() {
        var machine = CameraPermissionMachine()
        _ = machine.beginRequest()
        machine.adopt(.notDetermined)
        #expect(machine.state == .requesting)
        machine.resolve(granted: true)
        #expect(machine.canCapture)
    }

    @Test func aChangedSystemSettingReopensADenial() {
        var machine = CameraPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        machine.adopt(.granted)
        #expect(machine.canCapture)
    }
}
