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
    #expect(throws: DaveError.creationFailed) {
        try a.voiceSender(userID: aID, ssrc: 1, makeEncoder: { throw DaveError.creationFailed })
    }
    #expect(throws: DaveError.invalidInput) { try a.voiceSender(userID: aID, ssrc: 0) }
    let live = DaveSession.MediaResources()
    var resources = live
    var released = 0
    resources.destroyRatchet = { released += 1; live.destroyRatchet($0) }
    resources.ratchet = { _, _ in nil }
    #expect(throws: DaveError.notReady) {
        try a.makeOpusMedia(userID: aID, ssrc: 1, sender: true, reserveVoiceSender: true, resources: resources)
    }
    #expect(released == 0)
    var acquired = 0
    resources.ratchet = { session, user in
        let result = live.ratchet(session, user)
        if result != nil { acquired += 1 }
        return result
    }
    resources.encryptor = { nil }
    resources.decryptor = { nil }
    #expect(throws: DaveError.creationFailed) {
        try a.makeOpusMedia(userID: aID, ssrc: 1, sender: true, reserveVoiceSender: true, resources: resources)
    }
    #expect(throws: DaveError.creationFailed) {
        try b.makeOpusMedia(userID: aID, ssrc: 0, sender: false, resources: resources)
    }
    #expect(released == 2)
    resources.decryptor = live.decryptor
    var receiversReleased = 0
    resources.destroyDecryptor = { receiversReleased += 1; live.destroyDecryptor($0) }
    do {
        let media = try b.makeOpusMedia(userID: aID, ssrc: 0, sender: false, resources: resources)
        try media.withCurrentGeneration { #expect(released == 2) }
    }
    #expect(receiversReleased == 1 && released == 3)
    resources.encryptor = live.encryptor
    var sendersReleased = 0
    resources.destroyEncryptor = { sendersReleased += 1; live.destroyEncryptor($0) }
    do {
        let media = try a.makeOpusMedia(userID: aID, ssrc: 1, sender: true, resources: resources)
        try media.withCurrentGeneration { #expect(released == 3) }
    }
    #expect(sendersReleased == 1 && released == 4 && acquired == released)
    let voiceA = try a.voiceSender(userID: aID, ssrc: 1)
    // The generation's one sender slot is taken: the error names that, so a
    // caller knows a new session generation is required rather than a retry.
    #expect(throws: DaveError.voiceSenderAlreadyReserved) { try a.voiceSender(userID: aID, ssrc: 3) }
    let voiceB = try b.voiceReceiver(userID: aID)
    let voiceBSender = try b.voiceSender(userID: bID, ssrc: 2)
    let voiceAReceiver = try a.voiceReceiver(userID: bID)
    let pcm = (0..<1920).map { Float(sin(Double($0 / 2) * 0.08) * 0.4) }
    let packet = try voiceA.encode(pcm)
    var corrupt = packet
    corrupt[corrupt.count / 2] ^= 1
    #expect(throws: DaveError.operationFailed) { try voiceB.decode(corrupt) }
    for decoded in [try voiceB.decode(packet), try voiceAReceiver.decode(voiceBSender.encode(pcm))] {
        #expect(decoded.count == 1920)
        let finite = decoded.allSatisfy { $0.isFinite }
        #expect(finite)
        #expect(decoded.reduce(0) { $0 + $1 * $1 } > 1)
    }
    let stream = VoiceStreamAdapter(epoch: 7, expectedSSRC: 1, receiver: voiceB,
                                    maxPackets: 2, maxBytes: 4096, reorderWindow: 8, initialDelay: 2)
    let p10 = try voiceA.encode(pcm)
    _ = try voiceA.encode(pcm) // Encoded packet 11 is lost in transit.
    let p12 = try voiceA.encode(pcm), p13 = try voiceA.encode(pcm)
    #expect(try stream.insert(epoch: 6, ssrc: 1, sequence: 10, authenticatedPayload: p10, tick: 0) == .staleEpoch)
    #expect(try stream.insert(epoch: 7, ssrc: 2, sequence: 10, authenticatedPayload: p10, tick: 0) == .wrongSSRC)
    #expect(try stream.insert(epoch: 7, ssrc: 1, sequence: 12, authenticatedPayload: p12, tick: 0) == .accepted)
    #expect(try stream.insert(epoch: 7, ssrc: 1, sequence: 10, authenticatedPayload: p10, tick: 0) == .accepted)
    #expect(try stream.insert(epoch: 7, ssrc: 1, sequence: 13, authenticatedPayload: p13, tick: 0) == .capacity)
    if case .wait = try stream.playout(epoch: 7, tick: 1) {} else { Issue.record("Expected wait") }
    #expect(throws: DaveError.notReady) { try stream.playout(epoch: 6, tick: 2) }
    for (tick, sequence, concealed) in [(2, 10, false), (3, 11, true), (4, 12, false)] {
        guard case .pcm(let actual, let samples, let isConcealed) = try stream.playout(epoch: 7, tick: UInt64(tick)) else {
            Issue.record("Expected PCM"); return
        }
        #expect(actual == UInt16(sequence)); #expect(isConcealed == concealed)
        #expect(samples.count == 1920 && samples.allSatisfy { $0.isFinite })
    }
    #expect(try stream.insert(epoch: 7, ssrc: 1, sequence: 13, authenticatedPayload: p13, tick: 4) == .accepted)
    if case .pcm = try stream.playout(epoch: 7, tick: 5) {} else { Issue.record("Expected packet") }
    #expect(try stream.insert(epoch: 7, ssrc: 1, sequence: 14, authenticatedPayload: corrupt, tick: 5) == .accepted)
    #expect(throws: DaveError.operationFailed) { try stream.playout(epoch: 7, tick: 6) }
    let concealed = try voiceB.concealLoss()
    #expect(concealed.count == 1920)
    #expect(concealed.allSatisfy { $0.isFinite })
    #expect(throws: (any Error).self) { try voiceA.encode([0]) }
    #expect(throws: (any Error).self) { try voiceA.encode([Float](repeating: .nan, count: 1920)) }
    #expect(throws: DaveError.invalidInput) { try voiceB.decode(Data()) }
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
    #expect(throws: DaveError.notReady) { try voiceA.encode(pcm) }
    #expect(throws: DaveError.notReady) { try voiceB.decode(packet) }
    #expect(throws: DaveError.notReady) { try voiceB.concealLoss() }
    #expect(throws: DaveError.notReady) { try stream.playout(epoch: 7, tick: 0) }
    #expect(throws: DaveError.notReady) { try stream.insert(epoch: 7, ssrc: 1, sequence: 14, authenticatedPayload: p13, tick: 0) }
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
    // B occupied leaf 1 in the initial add; remove it from MLS epoch 2.
    let removal = try fixtureData { daveExternalSenderProposeRemove(fixture, 2, 1, $0, $1) }
    let removedCommit = try a.processProposals(removal)
    #expect(throws: DaveError.notReady) { try nextSender.encrypt(frame) }
    var removePtr: UnsafeMutablePointer<UInt8>?, removeWelcome: UnsafeMutablePointer<UInt8>?
    var removeCount = 0, removeWelcomeCount = 0
    removedCommit.withUnsafeBytes { raw in
        daveExternalSenderSplitCommitWelcome(fixture, UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress), removedCommit.count, &removePtr, &removeCount, &removeWelcome, &removeWelcomeCount)
    }
    defer { free(removePtr); free(removeWelcome) }
    let removeBytes = Data(bytes: try #require(removePtr), count: removeCount)
    guard case .applied(let roster) = try a.processCommit(removeBytes) else { Issue.record("Removal commit ignored"); return }
    #expect(Set(roster) == Set([UInt64(aID)!, UInt64(cID)!]))
    let afterRemoval = try a.opusSender(userID: aID, ssrc: 1)
    let protected = try afterRemoval.encrypt(frame)
    #expect(throws: DaveError.operationFailed) { try nextReceiver.decrypt(protected) }
    #expect(throws: DaveError.notReady) { try nextSender.encrypt(frame) }
    b.reset()
    #expect(throws: DaveError.notInitialized) { try voiceB.decode(packet) }
    #expect(throws: DaveError.notInitialized) { try voiceB.concealLoss() }
    #expect(throws: DaveError.notInitialized) { try stream.playout(epoch: 7, tick: 0) }
    #expect(throws: DaveError.notInitialized) { try stream.insert(epoch: 7, ssrc: 1, sequence: 14, authenticatedPayload: p13, tick: 0) }
    #expect(throws: DaveError.notInitialized) { try receiver.decrypt(ciphertext) }
    try b.initialize(version: 1, groupID: group, userID: bID)
    #expect(throws: DaveError.notReady) { try nextReceiver.decrypt(protected) }
    #expect(throws: DaveError.notReady) { try voiceB.concealLoss() }
}
