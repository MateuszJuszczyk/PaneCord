import Foundation

import Testing
@testable import PaneCordDave

@Test func realSessionLifecycleAndOwnedKeyPackage() throws {
    #expect(DaveSession.maximumProtocolVersion > 0)
    let session = try DaveSession()
    #expect(throws: DaveError.notInitialized) { try session.marshalledKeyPackage() }
    try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1234567890, userID: "1234123412341234")
    #expect(session.protocolVersion == DaveSession.maximumProtocolVersion)
    let package = try session.marshalledKeyPackage()
    #expect(!package.isEmpty)
    session.reset()
    #expect(throws: DaveError.notInitialized) { try session.marshalledKeyPackage() }
    #expect(!package.isEmpty)
    try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1234567890, userID: "1234123412341234")
    #expect(try !session.marshalledKeyPackage().isEmpty)
}

@Test func invalidInputsDoNotInitialize() throws {
    let session = try DaveSession()
    #expect(throws: DaveError.invalidVersion) { try session.initialize(version: 0, groupID: 1, userID: "1") }
    #expect(throws: DaveError.invalidUserID) { try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1, userID: "1\0x") }
    for invalid in ["0", "01", "-1", "18446744073709551616"] {
        #expect(throws: DaveError.invalidUserID) { try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1, userID: invalid) }
    }
    #expect(throws: DaveError.invalidGroupID) { try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 0, userID: "1") }
    #expect(throws: DaveError.notInitialized) { try session.marshalledKeyPackage() }
}

@Test func malformedSignalingFailsClosedAndBoundsInputs() throws {
    let session = try DaveSession()
    #expect(throws: DaveError.notInitialized) { try session.setExternalSender(Data([1])) }
    try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1, userID: "1")
    #expect(throws: DaveError.invalidInput) { try session.setExternalSender(Data()) }
    #expect(throws: DaveError.invalidInput) { try session.processProposals(Data(repeating: 1, count: 1_048_577)) }
    #expect(throws: DaveError.operationFailed) { try session.setExternalSender(Data([0xff])) }
    #expect(throws: DaveError.operationFailed) { try session.processProposals(Data([0xff])) }
    try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1, userID: "1")
    try session.addRecognizedUser("2")
    session.reset()
    #expect(throws: DaveError.notInitialized) { try session.removeRecognizedUser("2") }
}
