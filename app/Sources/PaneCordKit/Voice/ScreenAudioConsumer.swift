import AVFoundation
import CoreMedia
import Synchronization

/// One stream's audio converter. Only the serial ScreenCaptureKit audio queue processes PCM.
final class ScreenAudioConsumer: @unchecked Sendable {
    static let sampleRate = 48_000
    static let channelCount = 2

    private let output: Mutex<ScreenAudioOutput?>
    private var conversion: (format: AVAudioFormat, route: ScreenAudioRoute, processor: CaptureProcessor)?

    init(output: ScreenAudioOutput) {
        self.output = Mutex(output)
    }

    var isActive: Bool { output.withLock { $0 != nil } }

    func invalidate() {
        output.withLock { $0 = nil }
    }

    func process(_ sampleBuffer: CMSampleBuffer) {
        guard let route = currentRoute, sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer), sampleBuffer.numSamples > 0,
              var description = sampleBuffer.formatDescription?.audioStreamBasicDescription,
              description.mFormatID == kAudioFormatLinearPCM,
              (8_000...192_000).contains(description.mSampleRate),
              (1...Self.channelCount).contains(Int(description.mChannelsPerFrame)),
              let format = AVAudioFormat(streamDescription: &description),
              let processor = processor(for: format, route: route) else {
            conversion = nil
            return
        }

        // Limit each conversion to one 20 ms packet's worth of input.
        let batchSize = Int(format.sampleRate / 50)
        for start in stride(from: 0, to: sampleBuffer.numSamples, by: batchSize) {
            let count = min(batchSize, sampleBuffer.numSamples - start)
            guard currentRoute == route,
                  let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else {
                conversion = nil
                return
            }
            input.frameLength = AVAudioFrameCount(count)
            do {
                try sampleBuffer.copyPCMData(fromRange: start..<(start + count), into: input.mutableAudioBufferList)
            } catch {
                conversion = nil
                return
            }
            processor.process(input)
        }
        if currentRoute != route { conversion = nil }
    }

    private var currentRoute: ScreenAudioRoute? { output.withLock { $0?.route() } }

    private func processor(for format: AVAudioFormat, route: ScreenAudioRoute) -> CaptureProcessor? {
        if let conversion, conversion.format == format, conversion.route == route { return conversion.processor }
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(Self.sampleRate),
                                              channels: AVAudioChannelCount(Self.channelCount), interleaved: true),
              let converter = AVAudioConverter(from: format, to: outputFormat) else { return nil }
        let processor = CaptureProcessor(converter: converter, outputFormat: outputFormat) { [weak self] samples in
            self?.output.withLock { output in
                guard let output, output.route() == route else { return }
                output.receive(route, samples)
            }
        }
        conversion = (format, route, processor)
        return processor
    }
}
