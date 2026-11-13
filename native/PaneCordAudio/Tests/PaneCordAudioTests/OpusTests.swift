import Foundation
import Testing
@testable import PaneCordAudio

@Test func silenceAndOwnership() throws {
    let encoder = try OpusEncoder()
    let decoder = try OpusDecoder()
    let first = try encoder.encode(Array(repeating: 0, count: 1920))
    let saved = first
    let decoded = try decoder.decode(first)
    #expect(decoded.count == 1920)
    #expect(decoded.map { abs($0) }.max()! < 0.01)
    _ = try encoder.encode(Array(repeating: 0.3, count: 1920))
    #expect(first == saved)
}

@Test func toneAndReset() throws {
    let encoder = try OpusEncoder()
    let decoder = try OpusDecoder()
    let tone = (0..<960).flatMap { i -> [Float] in
        let value = Float(0.35 * sin(2 * Double.pi * 440 * Double(i) / 48000))
        return [value, value]
    }
    let first = try encoder.encode(tone)
    _ = try decoder.decode(first)
    let decoded = try decoder.decode(encoder.encode(tone))
    #expect(decoded.count == 1920)
    let rms = sqrt(decoded.reduce(0.0) { $0 + Double($1 * $1) } / Double(decoded.count))
    #expect(rms > 0.15 && rms < 0.35)
    // Opus introduces delay, so compare against the periodic tone at its best phase.
    let left = stride(from: 0, to: decoded.count, by: 2).map { Double(decoded[$0]) }
    let bestMSE = (0..<110).map { shift in
        left.enumerated().reduce(0.0) { sum, pair in
            let expected = 0.35 * sin(2 * Double.pi * 440 * Double(pair.offset + shift) / 48000)
            return sum + pow(pair.element - expected, 2)
        } / Double(left.count)
    }.min()!
    #expect(bestMSE < 0.025)
    try encoder.reset()
    try decoder.reset()
    #expect(try encoder.encode(tone) == first)
    let fresh = try OpusDecoder().decode(first)
    #expect(try decoder.decode(first) == fresh)
}

@Test func boundsAndBadPackets() throws {
    let encoder = try OpusEncoder()
    let decoder = try OpusDecoder()
    #expect(throws: OpusError.invalidPCMCount(1)) { try encoder.encode([0]) }
    var bad = [Float](repeating: 0, count: 1920)
    bad[5] = .nan
    #expect(throws: OpusError.nonFinitePCM) { try encoder.encode(bad) }
    bad[5] = .infinity
    #expect(throws: OpusError.nonFinitePCM) { try encoder.encode(bad) }
    #expect(throws: OpusError.invalidPacketSize(0)) { try decoder.decode([]) }
    #expect(throws: OpusError.self) { try decoder.decode([UInt8](repeating: 0, count: OpusDecoder.maxPacketBytes + 1)) }
    // Code 3 requires a frame-count byte; this packet is structurally truncated.
    #expect(throws: OpusError.self) { try decoder.decode([0x03]) }
    #expect(throws: OpusError.self) { try decoder.decode([0x03, 0x00]) }
}
