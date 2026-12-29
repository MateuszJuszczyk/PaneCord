import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import Observation
import ScreenCaptureKit

/// What a shareable source is. A display is a whole screen; a window is one application window.
enum ScreenSourceKind: Equatable, Sendable {
    case display, window
}

/// A shareable source reduced to the facts the selection rule and the picker need. The id is the
/// system's own: a `CGDirectDisplayID` or a `CGWindowID`, as a string.
struct ScreenSource: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let kind: ScreenSourceKind
    var ownerPID: pid_t? = nil

    var selectionKey: String {
        switch kind {
        case .display: "display:\(id)"
        case .window: "window:\(id):\(ownerPID ?? 0)"
        }
    }
}

/// Chooses the source to capture. A saved id wins while that source is present, then the primary
/// display, then the first display, then the first window. Nil when nothing is shareable.
enum ScreenSourceSelection {
    static func select(from sources: [ScreenSource],
                       savedID: String?,
                       primaryDisplayID: String?,
                       allowFallback: Bool = true) -> ScreenSource? {
        if let savedID {
            if let selected = match(savedID, in: sources) { return selected }
            if !allowFallback { return nil }
        }
        if let primaryDisplayID,
           let primary = sources.first(where: { $0.kind == .display && $0.id == primaryDisplayID }) {
            return primary
        }
        return sources.first { $0.kind == .display } ?? (allowFallback ? sources.first : nil)
    }

    /// A display wins over a window carrying the same id. Display ids are stable across launches
    /// and window ids are not, so a stale window id must not shadow the display it collides with.
    private static func match(_ id: String, in sources: [ScreenSource]) -> ScreenSource? {
        sources.first { $0.selectionKey == id }
            ?? sources.first { $0.id == id && $0.kind == .display }
            ?? sources.first { $0.id == id }
    }
}

/// Screen recording permission as the panel shows it. A denial is its own state, not a capture
/// failure, so the panel can point at System Settings instead of reporting a broken stream.
enum ScreenPermissionState: Equatable, Sendable {
    case unknown, requesting, granted, denied
}

/// Permission transitions. Only an undecided state asks, so the system prompt is raised at most
/// once per launch; a decided state is never reopened by a stale read.
struct ScreenPermissionMachine: Equatable, Sendable {
    private(set) var state: ScreenPermissionState

    init(state: ScreenPermissionState = .unknown) {
        self.state = state
    }

    /// Whether the stream may start.
    var canCapture: Bool { state == .granted }

    /// Moves an undecided state to `requesting`. Returns whether the caller should ask.
    mutating func beginRequest() -> Bool {
        guard state == .unknown else { return false }
        state = .requesting
        return true
    }

    /// Records the answer to a request. Ignored when no request is in flight.
    mutating func resolve(granted: Bool) {
        guard state == .requesting else { return }
        state = granted ? .granted : .denied
    }

    /// Records a preflight read. Screen recording has no authorization status to read: the
    /// preflight answers yes or no, and a no cannot tell "never asked" from "denied". So a passing
    /// preflight grants, and a failing one only clears a grant the user has since revoked.
    mutating func adopt(preflightGranted: Bool) {
        guard state != .requesting else { return }
        if preflightGranted { state = .granted }
        else if state == .granted { state = .unknown }
    }
}

/// What the panel shows for the screen share.
enum ScreenCaptureState: Equatable, Sendable {
    case idle
    case requestingPermission
    case denied
    case noSource
    case starting
    case running
    case failed(String)
}

enum ScreenCaptureError: Error {
    case sourceUnavailable
}

/// The frame consumer, replaced on the main actor and read on the stream's queue.
private final class ScreenFrameConsumer: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private var handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?

    init(handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?) {
        self.handler = handler
    }

    func deliver(_ buffer: CVPixelBuffer, at time: CMTime, preview: ScreenFrameSink) {
        lock.lock(); defer { lock.unlock() }
        guard active else { return }
        preview.deliver(buffer)
        handler?(buffer, time)
    }

    func invalidate() {
        lock.lock(); defer { lock.unlock() }
        active = false
        handler = nil
    }
}

/// Receives the stream's frames and stop notifications on the stream's own queues, so
/// `ScreenCapture` itself stays main-actor bound.
final class ScreenStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let frames: ScreenFrameSink
    private let consumer: ScreenFrameConsumer
    private let audioConsumer: ScreenAudioConsumer?
    private let stopped: @MainActor @Sendable (Bool) -> Void

    fileprivate init(frames: ScreenFrameSink,
                     consumer: ScreenFrameConsumer,
                     audioConsumer: ScreenAudioConsumer?,
                     stopped: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.frames = frames
        self.consumer = consumer
        self.audioConsumer = audioConsumer
        self.stopped = stopped
    }

    /// Only complete frames are drawn: an idle or blank frame carries no new picture, and a
    /// suspended one carries a stale surface.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }
        if type == .audio {
            audioConsumer?.process(sampleBuffer)
            return
        }
        guard type == .screen else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[String: Any]],
              let status = attachments.first?[SCStreamFrameInfo.status.rawValue] as? Int,
              status == SCFrameStatus.complete.rawValue else { return }
        guard let buffer = sampleBuffer.imageBuffer else { return }
        consumer.deliver(buffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer), preview: frames)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        audioConsumer?.invalidate()
        consumer.invalidate()
        let failure = error as NSError
        let byUser = failure.domain == SCStreamError.errorDomain && failure.code == SCStreamError.Code.userStopped.rawValue
        Task { @MainActor in stopped(byUser) }
    }
}

/// Local screen capture. The stream feeds `ScreenPreview` and any attached broadcast outputs.
@MainActor @Observable
final class ScreenCapture {
    private(set) var state: ScreenCaptureState = .idle
    private(set) var stoppedByUser = false
    private(set) var sources: [ScreenSource] = []
    /// The source the user chose. Nil follows the primary display. A selection whose source is
    /// gone is kept, so it is retried when the source comes back.
    private(set) var selectedID: String?
    /// The frames the preview renders. It carries the newest frame only.
    let frames = ScreenFrameSink()
    /// The size the next stream delivers. The screen send path sets it to the size the encoder was
    /// configured for, so a captured frame never has to be scaled before it is encoded. Nil caps
    /// the stream at the preview size.
    var captureSize: (width: Int, height: Int)?
    /// The highest frame rate the next stream delivers. The screen send path sets it to the
    /// chosen Go Live preset.
    var captureFrameRate = 30
    /// Receives every captured frame with its presentation timestamp. Called on the stream's
    /// queue, so the consumer must return without waiting; the buffer is not copied and is only
    /// valid for the duration of the call.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        didSet {
            if onFrame == nil { frameConsumer?.invalidate() }
        }
    }
    /// Set before starting a broadcast. Delivers 20 ms of interleaved stereo PCM on the audio queue.
    @ObservationIgnored var audioOutput: ScreenAudioOutput? {
        didSet { audioConsumer?.invalidate() }
    }

    var isRunning: Bool { state == .running }

    /// Whether the toggle has anything to do. Sources cannot be listed before the permission is
    /// granted, so an empty list only means "nothing to capture" once a start has enumerated and
    /// found nothing.
    var canStart: Bool { state != .noSource && state != .starting && state != .requestingPermission }

    @ObservationIgnored private let queue = DispatchQueue(label: "PaneCord.screen.frames")
    @ObservationIgnored private let audioQueue = DispatchQueue(label: "PaneCord.screen.audio")
    @ObservationIgnored private var frameConsumer: ScreenFrameConsumer?
    @ObservationIgnored private var audioConsumer: ScreenAudioConsumer?
    @ObservationIgnored private var preparedSource: String?
    @ObservationIgnored private let preflight: @Sendable () -> Bool
    @ObservationIgnored private let requestAccess: @Sendable () -> Bool
    @ObservationIgnored private var permission = ScreenPermissionMachine()
    @ObservationIgnored private var permissionRequest: Task<Bool, Never>?
    @ObservationIgnored private let readSources: @MainActor () async throws -> [ScreenSource]
    @ObservationIgnored private var previewListGeneration = 0
    @ObservationIgnored private var loadingPicker = false
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: ScreenStreamOutput?
    /// Bumped by stop, so a permission answer that arrives late cannot start a stream.
    @ObservationIgnored private var generation = 0

    init(preflight: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
         requestAccess: @escaping @Sendable () -> Bool = { CGRequestScreenCaptureAccess() },
         readSources: @escaping @MainActor () async throws -> [ScreenSource] = {
             ScreenCapture.sources(from: try await ScreenCapture.loadContent())
         }) {
        self.preflight = preflight
        self.requestAccess = requestAccess
        self.readSources = readSources
    }

    /// The local preview menu never requests permission just to list window titles.
    func refreshSources() async {
        guard !Task.isCancelled, state != .starting, state != .requestingPermission,
              preparedSource == nil, captureSize == nil else { return }
        dismissSourceList()
        guard preflight() else { return }
        let token = previewListGeneration
        guard let loaded = try? await readSources(), token == previewListGeneration, !Task.isCancelled else { return }
        sources = loaded
        if state == .noSource, !sources.isEmpty { state = .idle }
    }

    /// Menu reads are independent of a running preview. Only interrupt authorization
    /// if it belongs to the picker, never a preview or a confirmed broadcast.
    func dismissSourceList() {
        previewListGeneration += 1
        sources = []
        if loadingPicker {
            loadingPicker = false
            generation += 1
            state = .idle
        }
    }

    /// Loads source metadata for the user-opened picker without creating a capture stream.
    func loadSourcesForPicker(whileAllowed: @MainActor () -> Bool = { true }) async -> Bool {
        guard !Task.isCancelled, whileAllowed(), state != .running, state != .starting,
              state != .requestingPermission, preparedSource == nil else { return false }
        dismissSourceList()
        generation += 1
        let token = generation
        loadingPicker = true
        defer { if token == generation { loadingPicker = false } }
        guard let loaded = await authorizeAndLoad(generation: token, whileAllowed: whileAllowed, load: readSources),
              token == generation else { return false }
        sources = loaded
        state = .idle
        return true
    }

    /// Authorize capture and reserve only the chosen key before Go Live is announced.
    func prepareForSharing() async -> Bool {
        guard state != .running, state != .starting, state != .requestingPermission else { return false }
        dismissSourceList()
        generation += 1
        let token = generation
        guard let loaded = await authorizeAndLoad(generation: token, load: readSources), token == generation else { return false }
        guard let selectedID, loaded.contains(where: { $0.selectionKey == selectedID }) else {
            state = .failed(LocalizedString.string("voice.screen.sourceUnavailable"))
            return false
        }
        preparedSource = selectedID
        state = .idle
        return true
    }

    /// Starts capture. A Go Live capture revalidates the reserved source after RTC negotiation.
    func start() async {
        await start(whileAllowed: { true })
    }

    func start(whileAllowed: @MainActor () -> Bool) async {
        guard state != .running, state != .starting, state != .requestingPermission else { return }
        generation += 1
        let token = generation
        stoppedByUser = false
        let publishing = captureSize != nil
        let audioConsumer = publishing ? audioOutput.map(ScreenAudioConsumer.init(output:)) : nil
        self.audioConsumer = audioConsumer
        defer {
            if token == generation, !isRunning { invalidateConsumers() }
        }
        guard let content = await authorizeAndLoad(generation: token, whileAllowed: whileAllowed, load: Self.loadContent),
              token == generation else { return }
        let sources = Self.sources(from: content)
        let source = publishing
            ? sources.first(where: { $0.selectionKey == preparedSource })
            : ScreenSourceSelection.select(from: sources, savedID: selectedID,
                                           primaryDisplayID: Self.primaryDisplayID(from: content), allowFallback: false)
        guard let source else {
            state = publishing || selectedID != nil ? .failed(LocalizedString.string("voice.screen.sourceUnavailable")) : .noSource
            return
        }
        do {
            try await open(source, in: content, generation: token, audioConsumer: audioConsumer)
            guard token == generation else { return }
            state = .running
        } catch {
            guard token == generation else { return }
            state = Self.isDenied(error) ? .denied : .failed(LocalizedString.string("voice.screen.captureFailed"))
        }
    }

    private func authorizeAndLoad<Value>(generation token: Int,
                                         whileAllowed: @MainActor () -> Bool = { true },
                                         load: @MainActor () async throws -> Value) async -> Value? {
        func stillAllowed() -> Bool {
            guard token == generation else { return false }
            guard !Task.isCancelled, whileAllowed() else { state = .idle; return false }
            return true
        }
        guard stillAllowed() else { return nil }
        permission.adopt(preflightGranted: preflight())
        if permission.beginRequest() {
            let request = requestAccess
            // The system call can block while its prompt is up. Swift's shared threads are few,
            // so waiting on one of them could stall unrelated work.
            permissionRequest = Task.detached {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: request()) }
                }
            }
        }
        // Reopening the picker can join an outstanding prompt. Its old caller
        // must never proceed from a late grant to enumerating window titles.
        if let request = permissionRequest {
            state = .requestingPermission
            let granted = await request.value
            if permissionRequest == request {
                permissionRequest = nil
                permission.resolve(granted: granted)
            }
            guard stillAllowed() else { return nil }
        }
        guard permission.canCapture else {
            state = .denied
            return nil
        }
        state = .starting
        do {
            let loaded = try await load()
            return stillAllowed() ? loaded : nil
        } catch {
            guard stillAllowed() else { return nil }
            state = Self.isDenied(error) ? .denied : .failed(LocalizedString.string("voice.screen.loadFailed"))
            return nil
        }
    }

    /// Stops capture and releases the stream. A permission outcome is kept, so the panel keeps
    /// explaining why the screen cannot be shared.
    func stop() {
        generation += 1
        preparedSource = nil
        dismissSourceList()
        invalidateConsumers()
        let stream = self.stream
        self.stream = nil
        output = nil
        if let stream { Task { try? await stream.stopCapture() } }
        if state != .denied { state = .idle }
    }

    /// Chooses the source to capture. A running stream switches to it immediately; a stopped one
    /// picks it up on the next start.
    func select(_ id: String?) {
        guard captureSize == nil, preparedSource == nil else { return }
        selectedID = id
        guard state == .running else { return }
        let selectedGeneration = generation
        Task {
            guard generation == selectedGeneration else { return }
            await restart()
        }
    }

    /// A preview switches sources only when the user explicitly selects one.
    private func restart() async {
        generation += 1
        let token = generation
        state = .starting
        await closeStream()
        guard generation == token else { return }
        state = .idle
        await start()
    }

    /// A system stop is terminal, even for a preview. Reopening here could
    /// override Control Center's Stop command or show an unrelated display.
    func streamStopped(generation token: Int, byUser: Bool) {
        guard token == generation else { return }
        generation += 1
        stoppedByUser = byUser
        invalidateConsumers()
        stream = nil
        output = nil
        preparedSource = nil
        dismissSourceList()
        state = byUser ? .idle : .failed(LocalizedString.string("voice.screen.sourceUnavailable"))
    }

    /// Builds the stream for one source and starts it. A source that vanished between enumeration
    /// and start fails here rather than capturing something the user did not pick.
    private func open(_ source: ScreenSource, in content: SCShareableContent, generation token: Int,
                      audioConsumer initialAudioConsumer: ScreenAudioConsumer? = nil) async throws {
        let audioConsumer = initialAudioConsumer?.isActive == true ? initialAudioConsumer : nil
        let filter: SCContentFilter
        switch source.kind {
        case .display:
            guard let display = content.displays.first(where: { String($0.displayID) == source.id }) else {
                throw ScreenCaptureError.sourceUnavailable
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
        case .window:
            guard let window = content.windows.first(where: {
                String($0.windowID) == source.id && $0.owningApplication?.processID == source.ownerPID
            }), audioConsumer == nil || window.owningApplication != nil else {
                throw ScreenCaptureError.sourceUnavailable
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
        }
        let configuration = SCStreamConfiguration()
        let size = captureSize ?? Self.size(for: filter)
        configuration.width = size.width
        configuration.height = size.height
        // A share keeps the whole picture: content is letterboxed into the encoder's size rather
        // than cropped to it. The preview cap needs no such care, so it fills instead.
        configuration.scalesToFit = captureSize != nil
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, min(captureFrameRate, 60))))
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 3
        if audioConsumer != nil {
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = ScreenAudioConsumer.sampleRate
            configuration.channelCount = ScreenAudioConsumer.channelCount
            configuration.captureMicrophone = false
        }
        let consumer = ScreenFrameConsumer(handler: onFrame)
        frameConsumer = consumer
        let output = ScreenStreamOutput(frames: frames, consumer: consumer, audioConsumer: audioConsumer) { [weak self] byUser in
            self?.streamStopped(generation: token, byUser: byUser)
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        if audioConsumer != nil {
            try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: audioQueue)
        }
        try await stream.startCapture()
        guard generation == token else {
            consumer.invalidate()
            try? await stream.stopCapture()
            return
        }
        self.output = output
        self.stream = stream
    }

    private func closeStream() async {
        invalidateConsumers()
        guard let stream else { return }
        self.stream = nil
        output = nil
        try? await stream.stopCapture()
    }

    private func invalidateConsumers() {
        audioConsumer?.invalidate()
        audioConsumer = nil
        frameConsumer?.invalidate()
        frameConsumer = nil
        frames.clear()
    }

    /// The preview is a thumbnail, so the stream is capped rather than captured at full display
    /// resolution: a 6K display would otherwise hand back 6000-pixel-wide buffers for a 108-point
    /// view.
    private static func size(for filter: SCContentFilter) -> (width: Int, height: Int) {
        let scale = CGFloat(filter.pointPixelScale)
        let natural = CGSize(width: filter.contentRect.width * scale,
                             height: filter.contentRect.height * scale)
        let longest = max(natural.width, natural.height)
        let factor = longest > 1280 ? 1280 / longest : 1
        return (max(2, Int((natural.width * factor).rounded())),
                max(2, Int((natural.height * factor).rounded())))
    }

    /// A refusal from the capture service is a permission answer, not a broken stream.
    private static func isDenied(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SCStreamError.errorDomain
            && error.code == SCStreamError.Code.userDeclined.rawValue
    }

    private static func loadContent() async throws -> SCShareableContent {
        try await SCShareableContent.current
    }

    private static func sources(from content: SCShareableContent) -> [ScreenSource] {
        let displays = content.displays.enumerated().map { index, display in
            ScreenSource(id: String(display.displayID),
                         name: displayName(display.displayID, index: index),
                         kind: .display)
        }
        let windows = content.windows.compactMap { window -> ScreenSource? in
            guard window.isOnScreen, window.frame.width >= 40, window.frame.height >= 40 else { return nil }
            guard window.owningApplication?.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
            let app = window.owningApplication?.applicationName
            let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name: String
            switch (app, title?.isEmpty == false ? title : nil) {
            case let (app?, title?): name = "\(app) — \(title)"
            case let (app?, nil): name = app
            case let (nil, title?): name = title
            default: return nil
            }
            return ScreenSource(id: String(window.windowID), name: name, kind: .window,
                                ownerPID: window.owningApplication?.processID)
        }
        return displays + windows
    }

    /// The primary display is the one the menu bar is on. A Mac with no main display in the list
    /// falls back to the first one, so the fallback always resolves.
    private static func primaryDisplayID(from content: SCShareableContent) -> String? {
        let main = CGMainDisplayID()
        if content.displays.contains(where: { $0.displayID == main }) { return String(main) }
        return content.displays.first.map { String($0.displayID) }
    }

    private static func displayName(_ displayID: CGDirectDisplayID, index: Int) -> String {
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        return screen?.localizedName ?? LocalizedString.string("voice.screen.display", index + 1)
    }
}
