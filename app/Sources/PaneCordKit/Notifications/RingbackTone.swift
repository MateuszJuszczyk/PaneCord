import Foundation

/// The tone a caller hears while the other side rings: 425 Hz, one second on and four seconds
/// off, as ITU-T E.180 recommends. macOS has no alert sound for this, so it is computed.
enum RingbackTone {
    static let sampleRate = 8_000
    static let seconds = 5

    /// One period as 16-bit mono WAV, meant to be looped.
    static func wav() -> Data {
        let tone = sampleRate, fade = Double(sampleRate) / 50
        var samples = Data(capacity: sampleRate * seconds * 2)
        for index in 0..<(sampleRate * seconds) {
            var value = 0.0
            if index < tone {
                // Faded over 20 ms at both ends, which would otherwise click.
                let edge = min(1, Double(min(index, tone - 1 - index)) / fade)
                value = sin(2 * .pi * 425 * Double(index) / Double(sampleRate)) * edge * 5_000
            }
            samples.append(littleEndian: Int16(value))
        }
        var wav = Data("RIFF".utf8)
        wav.append(littleEndian: UInt32(36 + samples.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(littleEndian: UInt32(16))
        wav.append(littleEndian: UInt16(1)) // PCM
        wav.append(littleEndian: UInt16(1)) // mono
        wav.append(littleEndian: UInt32(sampleRate))
        wav.append(littleEndian: UInt32(sampleRate * 2))
        wav.append(littleEndian: UInt16(2))
        wav.append(littleEndian: UInt16(16))
        wav.append(contentsOf: "data".utf8)
        wav.append(littleEndian: UInt32(samples.count))
        return wav + samples
    }
}

private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
