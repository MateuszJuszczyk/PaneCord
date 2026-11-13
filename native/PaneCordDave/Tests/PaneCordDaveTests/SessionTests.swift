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
