import AVFoundation
import CoreMedia
import Foundation
import QuartzCore
import Synchronization
import Testing
@testable import PaneCordKit

@Suite struct ScreenCaptureTests {
    private let builtIn = ScreenSource(id: "1", name: "Built-in Display", kind: .display)
    private let studio = ScreenSource(id: "2", name: "Studio Display", kind: .display)
    private let notes = ScreenSource(id: "40", name: "Notes", kind: .window)

    @Test func savedSourceWinsOverThePrimaryDisplay() {
        let sources = [builtIn, studio, notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "2", primaryDisplayID: "1") == studio)
        #expect(ScreenSourceSelection.select(from: sources, savedID: "40", primaryDisplayID: "1") == notes)
    }

    @Test func noSelectionFallsBackToThePrimaryDisplay() {
        let sources = [studio, builtIn, notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: "1") == builtIn)
    }

    @Test func goneSavedSourceFallsBackToThePrimaryDisplay() {
        let sources = [builtIn, studio]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "unplugged", primaryDisplayID: "2") == studio)
    }

    @Test func noPrimaryFallsBackToTheFirstDisplay() {
        let sources = [notes, studio, builtIn]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: nil) == studio)
        #expect(ScreenSourceSelection.select(from: sources, savedID: "gone", primaryDisplayID: "gone") == studio)
    }

    @Test func aWindowIsUsedWhenNoDisplayIsShareable() {
        let sources = [notes]
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: nil) == notes)
    }

    @Test func aDisplayWinsOverAWindowWithTheSameIdentifier() {
        let window = ScreenSource(id: "1", name: "Notes", kind: .window)
        let sources = [window, builtIn]
        #expect(ScreenSourceSelection.select(from: sources, savedID: "1", primaryDisplayID: nil) == builtIn)
        #expect(ScreenSourceSelection.select(from: sources, savedID: nil, primaryDisplayID: "1") == builtIn)
    }

    @Test func broadcastSelectionCannotFallbackToADisplayWithTheSameIdentifier() {
        let window = ScreenSource(id: builtIn.id, name: "Notes", kind: .window, ownerPID: 20)
        let reused = ScreenSource(id: window.id, name: "Mail", kind: .window, ownerPID: 30)
        #expect(ScreenSourceSelection.select(from: [builtIn, window], savedID: window.selectionKey,
                                            primaryDisplayID: builtIn.id, allowFallback: false) == window)
        #expect(ScreenSourceSelection.select(from: [builtIn, reused], savedID: window.selectionKey,
                                            primaryDisplayID: builtIn.id, allowFallback: false) == nil)
        #expect(ScreenSourceSelection.select(from: [reused], savedID: nil,
                                            primaryDisplayID: nil, allowFallback: false) == nil)
    }

    @Test @MainActor func systemStopClearsTheCurrentAndPendingImageWithoutReopening() async throws {
        let capture = ScreenCapture(preflight: { false }, requestAccess: { false })
        let canvas = CALayer()
        capture.frames.attach(canvas)
        var storage: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &storage) == kCVReturnSuccess)
        let frame = try #require(storage)
        canvas.contents = frame
        #expect(canvas.contents != nil)
        capture.frames.deliver(frame)
        capture.streamStopped(generation: 0, byUser: true)
        #expect(canvas.contents == nil)
        #expect(capture.state == .idle && capture.stoppedByUser)
        capture.streamStopped(generation: 0, byUser: false)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(canvas.contents == nil && capture.state == .idle)
        #expect(capture.sources.isEmpty)
    }

    @Test @MainActor func replacingAPreviewDoesNotDisplayFramesQueuedForThePreviousLayer() async throws {
        let sink = ScreenFrameSink(), first = CALayer(), next = CALayer()
        sink.attach(first)
        var storage: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &storage) == kCVReturnSuccess)
        let frame = try #require(storage)
        sink.deliver(frame)
        sink.attach(next)
        sink.detach(first)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(next.contents == nil)
        sink.deliver(frame)
        sink.attach(next)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(next.contents != nil)
        sink.clear()
        #expect(next.contents == nil)
    }

    @Test @MainActor func closingWorkspaceDoesNotFreezeTheSidebarPreview() async throws {
        let sink = ScreenFrameSink(), sidebar = CALayer(), workspace = CALayer()
        func nextFrame() async throws {
            var storage: CVPixelBuffer?
            try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA, nil, &storage) == kCVReturnSuccess)
            sink.deliver(try #require(storage))
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        sink.attach(sidebar)
        sink.attach(workspace)
        try await nextFrame()
        #expect(sidebar.contents != nil && workspace.contents != nil)
        sink.clear()
        #expect(sidebar.contents == nil && workspace.contents == nil)
        try await nextFrame()
        sink.detach(workspace)
        #expect(workspace.contents == nil)
        sidebar.contents = nil
        try await nextFrame()
        #expect(sidebar.contents != nil && workspace.contents == nil)
    }

    @Test @MainActor func openingPreviewOptionsNeverPromptsForPermission() async {
        let capture = ScreenCapture(preflight: { false }, requestAccess: {
            Issue.record("Opening preview options must not ask for recording access")
            return false
        })
        capture.select("window:91")
        await capture.refreshSources()
        capture.dismissSourceList()
        #expect(capture.selectedID == "window:91")
        #expect(capture.sources.isEmpty)
        #expect(capture.state == .idle)
    }

    @Test func noSourcesSelectNothing() {
        #expect(ScreenSourceSelection.select(from: [], savedID: "1", primaryDisplayID: "1") == nil)
    }

    @Test func permissionStartsUndecidedAndAsksOnce() {
        var machine = ScreenPermissionMachine()
        #expect(machine.state == .unknown)
        #expect(!machine.canCapture)
        let asked = machine.beginRequest()
        #expect(asked)
        #expect(machine.state == .requesting)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
        #expect(machine.state == .requesting)
    }

    @Test func grantedRequestAllowsCapture() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: true)
        #expect(machine.state == .granted)
        #expect(machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func deniedRequestIsItsOwnState() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        #expect(!machine.canCapture)
        let askedAgain = machine.beginRequest()
        #expect(!askedAgain)
    }

    @Test func anAnswerWithoutARequestIsIgnored() {
        var machine = ScreenPermissionMachine()
        machine.resolve(granted: true)
        #expect(machine.state == .unknown)
        #expect(!machine.canCapture)
    }

    @Test func aPassingPreflightGrants() {
        var machine = ScreenPermissionMachine()
        machine.adopt(preflightGranted: true)
        #expect(machine.state == .granted)
        #expect(machine.canCapture)
    }

    @Test func aFailingPreflightOnlyClearsAGrant() {
        var undecided = ScreenPermissionMachine()
        undecided.adopt(preflightGranted: false)
        #expect(undecided.state == .unknown)

        var denied = ScreenPermissionMachine()
        _ = denied.beginRequest()
        denied.resolve(granted: false)
        denied.adopt(preflightGranted: false)
        #expect(denied.state == .denied)

        var revoked = ScreenPermissionMachine()
        revoked.adopt(preflightGranted: true)
        revoked.adopt(preflightGranted: false)
        #expect(revoked.state == .unknown)
        #expect(!revoked.canCapture)
    }

    @Test func aRequestInFlightIsNotInterruptedByAStaleRead() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.adopt(preflightGranted: true)
        #expect(machine.state == .requesting)
        machine.resolve(granted: true)
        #expect(machine.canCapture)
    }

    @Test func aGrantMadeInSystemSettingsReopensADenial() {
        var machine = ScreenPermissionMachine()
        _ = machine.beginRequest()
        machine.resolve(granted: false)
        #expect(machine.state == .denied)
        machine.adopt(preflightGranted: true)
        #expect(machine.canCapture)
    }

    @Test func planarFloatAudioCarriesPartialFramesIntoTheNextBuffer() throws {
        let recording = ScreenAudioRecording()
        let consumer = ScreenAudioConsumer(output: recording.output)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        pcm.frameLength = 480
        let channels = try #require(pcm.floatChannelData)
        for index in 0..<480 {
            channels[0][index] = 0.25
            channels[1][index] = -0.5
        }
        let buffer = try audioSampleBuffer(pcm)

        consumer.process(buffer)
        #expect(recording.samples.isEmpty)
        consumer.process(buffer)

        let frames = recording.samples
        let frame = try #require(frames.first)
        #expect(frames.count == 1)
        #expect(frame.count == 1_920)
        #expect(frame.enumerated().allSatisfy { index, sample in
            abs(Int(sample) - (index.isMultiple(of: 2) ? 8_192 : -16_384)) <= 1
        })
    }

    @Test func interleavedInt16AudioPreservesSamplesAcrossConversionBatches() throws {
        let recording = ScreenAudioRecording()
        let consumer = ScreenAudioConsumer(output: recording.output)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                               channels: 2, interleaved: true))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 6_000))
        pcm.frameLength = 6_000
        let samples = try #require(pcm.int16ChannelData?[0])
        let expected = (0..<12_000).map(Int16.init)
        for (index, sample) in expected.enumerated() { samples[index] = sample }

        consumer.process(try audioSampleBuffer(pcm))

        let frames = recording.samples
        #expect(frames.count == 6)
        #expect(frames.allSatisfy { $0.count == 1_920 })
        let output = frames.flatMap { $0 }
        #expect(output.count == 6 * 1_920)
        #expect(zip(output, expected).allSatisfy { actual, expected in actual == expected })
    }

    @Test func audioResamplesMonoIntoInterleavedStereo() throws {
        let recording = ScreenAudioRecording()
        let consumer = ScreenAudioConsumer(output: recording.output)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1_102))
        pcm.frameLength = 1_102
        let channel = try #require(pcm.floatChannelData?[0])
        for index in 0..<1_102 { channel[index] = 0.25 }
        let buffer = try audioSampleBuffer(pcm)

        for _ in 0..<4 { consumer.process(buffer) }

        let frames = recording.samples
        #expect(frames.count == 4)
        #expect(frames.allSatisfy { $0.count == 1_920 })
        let frame = try #require(frames.last)
        #expect(frame.allSatisfy { abs(Int($0) - 8_192) <= 4 })
    }

    @Test func invalidatingAudioSuppressesQueuedSamplesAndDiscardsTheOldPartialFrame() throws {
        let recording = ScreenAudioRecording()
        let oldConsumer = ScreenAudioConsumer(output: recording.output)
        let newConsumer = ScreenAudioConsumer(output: recording.output)
        let oldBuffer = try halfAudioFrame(1)
        let newBuffer = try halfAudioFrame(2)
        oldConsumer.process(oldBuffer)

        oldConsumer.invalidate()
        oldConsumer.process(oldBuffer)
        #expect(recording.samples.isEmpty)

        newConsumer.process(newBuffer)
        #expect(recording.samples.isEmpty)
        newConsumer.process(newBuffer)

        #expect(recording.samples == [Array(repeating: 2, count: 1_920)])
    }

    @Test func partialAudioIsDiscardedOnEpochChangeAndWhileTheRouteIsUnavailable() throws {
        let recording = ScreenAudioRecording()
        let consumer = ScreenAudioConsumer(output: recording.output)
        let previous = try halfAudioFrame(1)
        let current = try halfAudioFrame(2)
        let nextRoute = ScreenAudioRoute(serial: 1, epoch: 2)

        consumer.process(previous)
        recording.route.withLock { $0 = nextRoute }
        consumer.process(current)
        #expect(recording.samples.isEmpty)

        recording.route.withLock { $0 = nil }
        consumer.process(previous)
        recording.route.withLock { $0 = nextRoute }
        consumer.process(current)
        #expect(recording.samples.isEmpty)

        consumer.process(current)
        #expect(recording.samples == [Array(repeating: 2, count: 1_920)])
        #expect(recording.routes == [nextRoute])
    }

    private func halfAudioFrame(_ value: Int16) throws -> CMSampleBuffer {
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                               channels: 2, interleaved: true))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 480))
        pcm.frameLength = 480
        let samples = try #require(pcm.int16ChannelData?[0])
        for index in 0..<960 { samples[index] = value }
        return try audioSampleBuffer(pcm)
    }

    private func audioSampleBuffer(_ pcm: AVAudioPCMBuffer) throws -> CMSampleBuffer {
        let buffer = try CMSampleBuffer(dataBuffer: nil, dataReady: false, formatDescription: pcm.format.formatDescription,
                                        numSamples: Int(pcm.frameLength), presentationTimeStamp: .zero,
                                        packetDescriptions: [], makeDataReadyHandler: { _ in noErr })
        try buffer.setDataBuffer(fromAudioBufferList: pcm.audioBufferList)
        try #require(CMSampleBufferSetDataReady(buffer) == noErr)
        return buffer
    }
}

private final class ScreenAudioRecording: Sendable {
    let route = Mutex<ScreenAudioRoute?>(ScreenAudioRoute(serial: 1, epoch: 1))
    private let frames = Mutex<[(route: ScreenAudioRoute, samples: [Int16])]>([])

    var output: ScreenAudioOutput {
        ScreenAudioOutput(route: { self.route.withLock { $0 } },
                          receive: { route, samples in self.frames.withLock { $0.append((route, samples)) } })
    }
    var routes: [ScreenAudioRoute] { frames.withLock { $0.map(\.route) } }
    var samples: [[Int16]] { frames.withLock { $0.map(\.samples) } }
}
