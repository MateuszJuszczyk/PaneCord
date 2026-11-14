import Testing
@testable import PaneCordAudio

@Test func jitterOrderingAndLoss() {
    var b = VoiceJitterBuffer(epoch: 1, maxPackets: 4, maxBytes: 8, reorderWindow: 4, initialDelay: 2)
    #expect(b.insert(epoch: 1, sequence: 0, payload: [2], tick: 10) == .accepted)
    #expect(b.insert(epoch: 1, sequence: 65535, payload: [1], tick: 11) == .accepted)
    #expect(b.insert(epoch: 1, sequence: 0, payload: [2], tick: 11) == .duplicate)
    #expect(b.playout(tick: 11) == .wait)
    #expect(b.playout(tick: 12) == .packet(sequence: 65535, payload: [1]))
    #expect(b.playout(tick: 12) == .wait)
    #expect(b.playout(tick: 13) == .packet(sequence: 0, payload: [2]))
    #expect(b.playout(tick: 14) == .loss(sequence: 1))
    #expect(b.insert(epoch: 1, sequence: 1, payload: [3], tick: 14) == .tooOld)
    #expect(b.insert(epoch: 1, sequence: 7, payload: [3], tick: 14) == .tooFar)
}

@Test func jitterCapacityAndEpoch() {
    var b = VoiceJitterBuffer(epoch: 3, maxPackets: 2, maxBytes: 3, reorderWindow: 4, initialDelay: 0)
    #expect(b.insert(epoch: 3, sequence: 5, payload: [1, 2], tick: 0) == .accepted)
    #expect(b.insert(epoch: 3, sequence: 6, payload: [1, 2], tick: 0) == .capacity)
    #expect(b.insert(epoch: 3, sequence: 6, payload: [1], tick: 0) == .accepted)
    #expect(b.insert(epoch: 3, sequence: 7, payload: [1], tick: 0) == .capacity)
    b.reset(epoch: 4)
    #expect(b.insert(epoch: 3, sequence: 5, payload: [1], tick: 0) == .staleEpoch)
    #expect(b.playout(tick: 100) == .wait)
    #expect(b.insert(epoch: 4, sequence: 5, payload: [1], tick: 100) == .accepted)
    #expect(b.playout(tick: 100) == .packet(sequence: 5, payload: [1]))
}

@Test func realOpusPLC() throws {
    let encoder = try OpusEncoder(); let decoder = try OpusDecoder()
    _ = try decoder.decode(encoder.encode([Float](repeating: 0.2, count: 1920)))
    let samples = try decoder.concealLoss()
    #expect(samples.count == 1920 && samples.allSatisfy(\.isFinite))
    #expect(throws: OpusError.invalidPLCFrameCount(120)) { try decoder.concealLoss(frames: 120) }
    try decoder.reset()
}

@Test func jitterPrestartReorderingCannotWalkOutsideWindow() {
    var b = VoiceJitterBuffer(epoch: 1, maxPackets: 8, maxBytes: 16, reorderWindow: 4, initialDelay: 2)
    #expect(b.insert(epoch: 1, sequence: 100, payload: [100], tick: 0) == .accepted)
    #expect(b.insert(epoch: 1, sequence: 96, payload: [96], tick: 1) == .accepted)
    #expect(b.insert(epoch: 1, sequence: 92, payload: [92], tick: 1) == .tooFar)
    #expect(b.insert(epoch: 1, sequence: 95, payload: [95], tick: 1) == .tooFar)
    #expect(b.insert(epoch: 1, sequence: 101, payload: [101], tick: 1) == .tooFar)
    #expect(b.playout(tick: 2) == .packet(sequence: 96, payload: [96]))
    #expect(b.playout(tick: 6) == .loss(sequence: 97))
    #expect(b.playout(tick: 6) == .loss(sequence: 98))
    #expect(b.playout(tick: 6) == .loss(sequence: 99))
    #expect(b.playout(tick: 6) == .packet(sequence: 100, payload: [100]))
    #expect(b.insert(epoch: 1, sequence: 96, payload: [9], tick: 6) == .tooOld)
}

@Test func jitterTickExhaustionAndReleasedCapacity() {
    var b = VoiceJitterBuffer(epoch: 1, maxPackets: 1, maxBytes: 1, reorderWindow: 4, initialDelay: 2)
    #expect(b.insert(epoch: 1, sequence: 0, payload: [], tick: 0) == .invalidPayload)
    #expect(b.insert(epoch: 1, sequence: 0, payload: [1], tick: UInt64.max - 1) == .accepted)
    #expect(b.playout(tick: UInt64.max - 1) == .wait)
    #expect(b.playout(tick: UInt64.max) == .packet(sequence: 0, payload: [1]))
    #expect(b.insert(epoch: 1, sequence: 1, payload: [2], tick: UInt64.max) == .accepted)
    #expect(b.playout(tick: UInt64.max) == .wait)
    b.reset(epoch: 2)
    #expect(b.insert(epoch: 2, sequence: 1, payload: [2], tick: 0) == .accepted)
    #expect(b.playout(tick: 2) == .packet(sequence: 1, payload: [2]))
}
