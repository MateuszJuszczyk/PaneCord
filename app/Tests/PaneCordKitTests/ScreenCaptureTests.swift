import Foundation
import Testing
@testable import PaneCordKit

@Suite struct ScreenCaptureTests {
    private let builtIn = ScreenSource(id: "1", name: "Built-in Display", kind: .display)
    private let studio = ScreenSource(id: "2", name: "Studio Display", kind: .display)
    private let notes = ScreenSource(id: "40", name: "Notes", kind: .window)

    @Test func savedSourceWinsOverThePrimaryDisplay() {
        let sources = [builtIn, studio, notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "2", primaryDisplayID: "1") == studio)
        #expect(ScreenSourceSelection.select(from: sources, savedID: "40", primaryDisplayID: "1") == notes)
    }

    @Test func noSelectionFallsBackToThePrimaryDisplay() {
        let sources = [studio, builtIn, notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: "1") == builtIn)
    }

    @Test func goneSavedSourceFallsBackToThePrimaryDisplay() {
        let sources = [builtIn, studio]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "unplugged", primaryDisplayID: "2") == studio)
    }

    @Test func noPrimaryFallsBackToTheFirstDisplay() {
        let sources = [notes, studio, builtIn]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: nil) == studio)
        #expect(ScreenSourceSelection.select(from: sources, savedID: "gone", primaryDisplayID: "gone") == studio)
    }

    @Test func aWindowIsUsedWhenNoDisplayIsShareable() {
        let sources = [notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: nil) == notes)
    }

    @Test func aDisplayWinsOverAWindowWithTheSameIdentifier() {
        let window = ScreenSource(id: "1", name: "Notes", kind: .window)
        let sources = [window, builtIn]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "1", primaryDisplayID: nil) == builtIn)
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: "1") == builtIn)
    }

    @Test func noSourcesSelectNothing() {
        #expect(ScreenSourceSelection.select(from: [], savedID: "1", primaryDisplayID: "1") == nil)
    }

    @Test func permissionStartsUndecidedAndAsksOnce() {
        var machine = ScreenPermissionMachine()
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
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: true)
        #expect(machine.state == .granted)
        #expect(machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func deniedRequestIsItsOwnState() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        #expect(!machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func anAnswerWithoutARequestIsIgnored() {
        var machine = ScreenPermissionMachine()
        machine.resolve(granted: true)
        #expect(machine.state == .unknown)
        #expect(!machine.canCapture)
    }

    @Test func aPassingPreflightGrants() {
        var machine = ScreenPermissionMachine()
        machine.adopt(preflightGranted: true)
        #expect(machine.state == .granted)
        #expect(machine.canCapture)
    }

    @Test func aFailingPreflightOnlyClearsAGrant() {
        var undecided = ScreenPermissionMachine()
        undecided.adopt(preflightGranted: false)
        #expect(undecided.state == .unknown)

        var denied = ScreenPermissionMachine()
        _ = denied.beginRequest()
        denied.resolve(granted: false)
        denied.adopt(preflightGranted: false)
        #expect(denied.state == .denied)

        var revoked = ScreenPermissionMachine()
        revoked.adopt(preflightGranted: true)
        revoked.adopt(preflightGranted: false)
        #expect(revoked.state == .unknown)
        #expect(!revoked.canCapture)
    }

    @Test func aRequestInFlightIsNotInterruptedByAStaleRead() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.adopt(preflightGranted: true)
        #expect(machine.state == .requesting)
        machine.resolve(granted: true)
        #expect(machine.canCapture)
    }

    @Test func aGrantMadeInSystemSettingsReopensADenial() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        machine.adopt(preflightGranted: true)
        #expect(machine.canCapture)
    }
}
