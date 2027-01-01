import AppKit
import Testing
@testable import PaneCordKit

@Suite struct RingtoneTests {
    private static let rate = Double(Ringtone.sampleRate)
    private static let hero = URL(fileURLWithPath: "/System/Library/Sounds/Hero.aiff")

    /// A stand-in for Hero: a quiet lead of 0.2 s, then a hit on the same two notes and their octaves.
    private static func sound() -> [Double] {
        (0..<Int(rate)).map { index in
            let time = Double(index) / rate - 0.2
            guard time >= 0 else { return 0.004 * sin(2 * .pi * 300 * time) }
            let tones: [(Double, Double)] = [(248, 1), (321, 0.65), (498, 0.2), (644, 0.45)]
            return tones.reduce(0) { $0 + $1.1 * sin(2 * .pi * $1.0 * time) } * exp(-time / 0.1) * 0.3
        }
    }

    /// How strong one tone is in a stretch of sound.
    private func strength(_ tone: Double, in samples: some Collection<Double>) -> Double {
        var (x, y) = (0.0, 0.0)
        for (index, value) in samples.enumerated() {
            let angle = 2 * .pi * tone * Double(index) / Self.rate
            x += value * cos(angle); y += value * sin(angle)
        }
        return (x * x + y * y).squareRoot() / Double(samples.count)
    }

    private func loudest(_ samples: some Collection<Double>) -> Double { samples.reduce(0) { max($0, abs($1)) } }

    @Test func theHitIsTakenApartIntoItsOwnNotes() throws {
        let voices = try #require(Ringtone.voices(of: Self.sound()))
        #expect(loudest(voices.chord.prefix(Int(Self.rate / 50))) > 0.3, "the quiet lead is gone")
        for (voice, kept, gone) in [(voices.low, 248.0, [321.0, 644]), (voices.high, 321, [248, 498]),
                                    (voices.lowOctave, 496, [248, 321, 642]),
                                    (voices.highOctave, 642, [248, 321, 496])] {
            let hit = voice.prefix(Int(Self.rate / 5)), own = strength(kept, in: hit)
            for tone in gone { #expect(strength(tone, in: hit) < own / 8, "\(tone) Hz next to \(kept) Hz") }
        }
    }

    @Test(arguments: [Ringtone.incoming, .outgoing])
    func aPeriodEndsInARestAndLoopsWithoutAClick(_ ringtone: Ringtone) throws {
        let period = ringtone.arrange(try #require(Ringtone.voices(of: Self.sound())))
        #expect(period.count == Int(ringtone.seconds * Self.rate))
        #expect(period.first == 0 && period.last == 0)
        #expect(abs(loudest(period) - ringtone.peak) < 1e-9)
        #expect(loudest(period.suffix(Int(Self.rate))) < ringtone.peak / 100, "a second of rest")
    }

    @Test func theCallerHearsTheFirstHalfAndQuieter() throws {
        let voices = try #require(Ringtone.voices(of: Self.sound()))
        let incoming = Ringtone.incoming.arrange(voices), outgoing = Ringtone.outgoing.arrange(voices)
        let half = Int(Self.rate), ratio = loudest(incoming[..<half]) / loudest(outgoing[..<half])
        #expect(ratio > 1.5)
        #expect(zip(incoming[..<half], outgoing[..<half]).allSatisfy { abs($0 - $1 * ratio) < 1e-9 })
        let second = Int(1.1 * Self.rate)..<Int(1.9 * Self.rate)
        #expect(loudest(incoming[second]) > 0.3 && loudest(outgoing[second]) < 0.03)
    }

    @Test func nothingToArrangeIsNoRingtone() {
        #expect(Ringtone.voices(of: []) == nil)
        #expect(Ringtone.voices(of: [Double](repeating: 0, count: 4_800)) == nil)
        #expect(Ringtone.incoming.wav(from: URL(fileURLWithPath: "/nonexistent/Hero.aiff")) == nil)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: hero.path)), arguments: [Ringtone.incoming, .outgoing])
    func theSoundOfThisMacBecomesAPlayableRingtone(_ ringtone: Ringtone) throws {
        let wav = try #require(ringtone.wav(from: Self.hero))
        #expect(try #require(NSSound(data: wav)).duration == ringtone.seconds)
    }
}
