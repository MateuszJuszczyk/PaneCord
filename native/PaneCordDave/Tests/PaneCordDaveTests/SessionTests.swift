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

@Test func mediaRequiresEstablishedRoster() throws {
    let session = try DaveSession()
    #expect(throws: DaveError.notInitialized) { try session.opusSender(userID: "1", ssrc: 1) }
    try session.initialize(version: DaveSession.maximumProtocolVersion, groupID: 1, userID: "1")
    #expect(throws: DaveError.invalidInput) { try session.opusSender(userID: "1", ssrc: 0) }
    #expect(throws: DaveError.invalidUserID) { try session.opusSender(userID: "01", ssrc: 1) }
    #expect(throws: DaveError.notReady) { try session.opusSender(userID: "1", ssrc: 1) }
    session.reset()
    #expect(throws: DaveError.notInitialized) { try session.opusSender(userID: "1", ssrc: 1) }
}

import DaveFixture

private func fixtureData(_ make: (UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, UnsafeMutablePointer<Int>) -> Void) throws -> Data {
    var bytes: UnsafeMutablePointer<UInt8>?
    var count = 0
    make(&bytes, &count)
    guard let bytes, count > 0 else { throw DaveError.operationFailed }
    defer { free(bytes) }
    return Data(bytes: bytes, count: count)
}

@Test func twoPeerSwiftNegotiationAndOpus() throws {
    let aID = "1234123412341234", bID = "5678567856785678"
    let group: UInt64 = 1234567890
    let fixture = try #require(daveExternalSenderCreate(group))
    defer { daveExternalSenderDestroy(fixture) }
    let external = try fixtureData { daveExternalSenderGetMarshalledExternalSender(fixture, $0, $1) }
    let a = try DaveSession(), b = try DaveSession()
    try a.initialize(version: 1, groupID: group, userID: aID)
    try b.initialize(version: 1, groupID: group, userID: bID)
    try a.setExternalSender(external); try b.setExternalSender(external)
    try a.addRecognizedUser(bID); try b.addRecognizedUser(aID)
    let key = try b.marshalledKeyPackage()
    let proposal = try key.withUnsafeBytes { raw in
        try fixtureData { daveExternalSenderProposeAdd(fixture, 0, UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), key.count, $0, $1) }
    }
    let combined = try a.processProposals(proposal)
    var commitPtr: UnsafeMutablePointer<UInt8>?, welcomePtr: UnsafeMutablePointer<UInt8>?
    var commitCount = 0, welcomeCount = 0
    combined.withUnsafeBytes { raw in
        daveExternalSenderSplitCommitWelcome(fixture, UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), combined.count, &commitPtr, &commitCount, &welcomePtr, &welcomeCount)
    }
    defer { free(commitPtr); free(welcomePtr) }
    let commit = Data(bytes: try #require(commitPtr), count: commitCount)
    let welcome = Data(bytes: try #require(welcomePtr), count: welcomeCount)
    guard case .applied(let members) = try a.processCommit(commit) else { Issue.record("Commit ignored"); return }
    #expect(Set(members) == Set([UInt64(aID)!, UInt64(bID)!]))
    #expect(Set(try b.processWelcome(welcome)) == Set(members))
    #expect(throws: DaveError.notReady) { try a.opusSender(userID: bID, ssrc: 1) }
    let sender = try a.opusSender(userID: aID, ssrc: 1)
    let receiver = try b.opusReceiver(userID: aID)
    let frame = Data([0xf8, 0xff, 0xfe])
    let ciphertext = try sender.encrypt(frame)
    var modified = ciphertext
    modified[0] ^= 1
    #expect(throws: DaveError.operationFailed) { try receiver.decrypt(modified) }
    #expect(try receiver.decrypt(ciphertext) == frame)
    let c = try DaveSession()
    let cID = "9988776655443322"
    try c.initialize(version: 1, groupID: group, userID: cID)
    try c.setExternalSender(external)
    try a.addRecognizedUser(cID)
    let cKey = try c.marshalledKeyPackage()
    let addition = try cKey.withUnsafeBytes { raw in
        try fixtureData { daveExternalSenderProposeAdd(fixture, 1, UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), cKey.count, $0, $1) }
    }
    try b.addRecognizedUser(cID)
    _ = try b.processProposals(addition)
    let nextCommit = try a.processProposals(addition)
    #expect(throws: DaveError.notReady) { try sender.encrypt(frame) }
    var nextPtr: UnsafeMutablePointer<UInt8>?, unusedPtr: UnsafeMutablePointer<UInt8>?
    var nextCount = 0, unusedCount = 0
    nextCommit.withUnsafeBytes { raw in
        daveExternalSenderSplitCommitWelcome(fixture, UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), nextCommit.count, &nextPtr, &nextCount, &unusedPtr, &unusedCount)
    }
    defer { free(nextPtr); free(unusedPtr) }
    let next = Data(bytes: try #require(nextPtr), count: nextCount)
    guard case .applied(let remaining) = try a.processCommit(next) else { Issue.record("Next commit ignored"); return }
    #expect(Set(remaining) == Set([UInt64(aID)!, UInt64(bID)!, UInt64(cID)!]))
    guard case .applied(let peerRoster) = try b.processCommit(next) else { Issue.record("Peer rekey ignored"); return }
    #expect(Set(peerRoster) == Set(remaining))
    #expect(throws: DaveError.notReady) { try receiver.decrypt(ciphertext) }
    let nextSender = try a.opusSender(userID: aID, ssrc: 1)
    let nextReceiver = try b.opusReceiver(userID: aID)
    #expect(try nextReceiver.decrypt(nextSender.encrypt(frame)) == frame)
    #expect(throws: DaveError.notReady) { try sender.encrypt(frame) }
    try a.removeRecognizedUser(bID)
    #expect(throws: DaveError.notReady) { try nextSender.encrypt(frame) }
    b.reset()
    #expect(throws: DaveError.notInitialized) { try receiver.decrypt(ciphertext) }
}
