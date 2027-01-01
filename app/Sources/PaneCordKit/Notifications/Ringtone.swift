import AudioToolbox

/// The sounds of a ringing call: the system sound Hero, arranged into a short phrase and a rest.
/// Hero is one hit on two notes and their octaves. Taken apart, those notes make a melody
/// that has no tone Hero does not have. The file stays where macOS keeps it.
enum Ringtone {
    case incoming, outgoing

    static let sampleRate = 48_000
    private static let step = 0.135

    struct Voices {
        /// The hit as it is, then its lower and its upper note, and both an octave higher.
        var chord, low, high, lowOctave, highOctave: [Double]
    }

    private typealias Note = (step: Int, voice: KeyPath<Voices, [Double]>, level: Double)

    /// Up in the first half, back down in the second. The caller hears the first half only.
    private var notes: [Note] {
        let call: [Note] = [(0, \.chord, 1), (2, \.lowOctave, 0.7), (3, \.highOctave, 0.85),
                            (5, \.lowOctave, 0.7), (6, \.highOctave, 0.9)]
        let answer: [Note] = [(8, \.chord, 1), (10, \.highOctave, 0.85), (11, \.lowOctave, 0.7),
                              (13, \.high, 0.8), (14, \.low, 0.9)]
        return self == .incoming ? call + answer : call
    }

    /// One period with its rest, meant to be looped.
    var seconds: Double { self == .incoming ? 3.4 : 3 }

    /// As loud as Hero for a call that wants an answer, quieter for the one who waits.
    var peak: Double { self == .incoming ? 0.53 : 0.3 }

    /// Nil if the file cannot be read or holds no sound.
    func wav(from file: URL) -> Data? {
        Self.samples(of: file).flatMap(Self.voices).map { Self.wav(arrange($0)) }
    }

    func arrange(_ voices: Voices) -> [Double] {
        let count = Int(seconds * Double(Self.sampleRate))
        var mix = [Double](repeating: 0, count: count)
        for note in notes {
            let start = Int(Double(note.step) * Self.step * Double(Self.sampleRate))
            for (offset, value) in voices[keyPath: note.voice].enumerated() where start + offset < count {
                mix[start + offset] += value * note.level
            }
        }
        Self.fade(&mix, out: 0.06)
        let gain = peak / max(Self.peak(of: mix), .leastNormalMagnitude)
        return mix.map { $0 * gain }
    }

    static func voices(of sound: [Double]) -> Voices? {
        let peak = peak(of: sound)
        guard peak > 0, let loud = sound.firstIndex(where: { abs($0) > 0.3 * peak }) else { return nil }
        // A hardly audible rustle leads up to the hit. In a rhythm it would only be a delay.
        var hit = Array(sound[max(0, loud - sampleRate / 125)...])
        fade(&hit, in: 0.004, out: 0.05)
        let low = without([321, 644], hit), high = without([248, 498], hit)
        // One note is not as loud as the chord, and the ear hears each of them differently.
        return Voices(chord: hit, low: low.map { $0 * 1.88 }, high: high.map { $0 * 1.91 },
                      lowOctave: octave(above: low).map { $0 * 1.93 },
                      highOctave: octave(above: high).map { $0 * 3.09 })
    }

    private static func peak(of samples: [Double]) -> Double { samples.reduce(0) { max($0, abs($1)) } }

    /// A sound that starts or ends away from zero clicks.
    private static func fade(_ samples: inout [Double], in start: Double = 0, out end: Double) {
        let rise = Int(start * Double(sampleRate)), fall = Int(end * Double(sampleRate))
        for index in 0..<min(rise, samples.count) { samples[index] *= Double(index) / Double(rise) }
        for index in 0..<min(fall, samples.count) {
            samples[samples.count - 1 - index] *= Double(index) / Double(fall)
        }
    }

    /// Takes single tones out and leaves the knock of the hit.
    private static func without(_ tones: [Double], _ samples: [Double]) -> [Double] {
        (tones + tones).reduce(samples) { filter($0, at: $1, q: 3.5) { cosine in (1, -2 * cosine, 1) } }
    }

    /// Twice as fast, with the overtones that are now above the tones of Hero turned down.
    private static func octave(above samples: [Double]) -> [Double] {
        let fast = (0..<samples.count / 2).map { index -> Double in
            (samples[index * 2] + samples[index * 2 + 1]) / 2
        }
        return filter(fast, at: 700, q: 0.7) { cosine in ((1 - cosine) / 2, 1 - cosine, (1 - cosine) / 2) }
    }

    /// A second-order filter as in the Audio EQ Cookbook; `zeros` decides what it takes away.
    private static func filter(_ samples: [Double], at frequency: Double, q: Double,
                               zeros: (Double) -> (Double, Double, Double)) -> [Double] {
        let angle = 2 * .pi * frequency / Double(sampleRate), alpha = sin(angle) / (2 * q)
        let (b0, b1, b2) = zeros(cos(angle)), a0 = 1 + alpha, a1 = -2 * cos(angle), a2 = 1 - alpha
        var (x1, x2, y1, y2) = (0.0, 0.0, 0.0, 0.0)
        return samples.map { x in
            let y = (b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2) / a0
            (x2, x1, y2, y1) = (x1, x, y1, y)
            return y
        }
    }

    /// The first seconds of a sound file, mixed down to one channel.
    static func samples(of file: URL) -> [Double]? {
        var opened: ExtAudioFileRef?
        guard ExtAudioFileOpenURL(file as CFURL, &opened) == noErr, let audio = opened else { return nil }
        defer { ExtAudioFileDispose(audio) }
        var format = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked, mBytesPerPacket: 8, mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(audio, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout.size(ofValue: format)), &format) == noErr else { return nil }
        var stereo = [Float](repeating: 0, count: sampleRate * 3 * 2), read = 0
        while read < stereo.count / 2 {
            var frames = UInt32(stereo.count / 2 - read)
            let status = stereo.withUnsafeMutableBytes { raw in
                let rest = UnsafeMutableRawBufferPointer(rebasing: raw[(read * 8)...])
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(rest.count), mData: rest.baseAddress))
                return ExtAudioFileRead(audio, &frames, &list)
            }
            guard status == noErr else { return nil }
            if frames == 0 { break }
            read += Int(frames)
        }
        return (0..<read).map { Double(stereo[$0 * 2] + stereo[$0 * 2 + 1]) / 2 }
    }

    /// 16-bit mono WAV.
    private static func wav(_ samples: [Double]) -> Data {
        let sound = samples.map { Int16(($0 * 32_767).rounded()).littleEndian }.withUnsafeBytes { Data($0) }
        var wav = Data("RIFF".utf8)
        wav.append(littleEndian: UInt32(36 + sound.count))
        wav.append(contentsOf: "WAVEfmt ".utf8)
        wav.append(littleEndian: UInt32(16))
        wav.append(littleEndian: UInt16(1)) // PCM
        wav.append(littleEndian: UInt16(1)) // mono
        wav.append(littleEndian: UInt32(sampleRate))
        wav.append(littleEndian: UInt32(sampleRate * 2))
        wav.append(littleEndian: UInt16(2))
        wav.append(littleEndian: UInt16(16))
        wav.append(contentsOf: "data".utf8)
        wav.append(littleEndian: UInt32(sound.count))
        return wav + sound
    }
}

private extension Data {
    mutating func append(littleEndian value: some FixedWidthInteger) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
