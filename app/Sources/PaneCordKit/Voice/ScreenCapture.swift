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
}

/// Chooses the source to capture. A saved id wins while that source is present, then the primary
/// display, then the first display, then the first window. Nil when nothing is shareable.
enum ScreenSourceSelection {
    static func select(from sources: [ScreenSource],
                       savedID: String?,
                       primaryDisplayID: String?) -> ScreenSource? {
        if let savedID, let saved = match(savedID, in: sources) { return saved }
        if let primaryDisplayID, let primary = match(primaryDisplayID, in: sources) { return primary }
        return sources.first { $0.kind == .display } ?? sources.first
    }

    /// A display wins over a window carrying the same id. Display ids are stable across launches
    /// and window ids are not, so a stale window id must not shadow the display it collides with.
    private static func match(_ id: String, in sources: [ScreenSource]) -> ScreenSource? {
        sources.first { $0.id == id && $0.kind == .display } ?? sources.first { $0.id == id }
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
    case running
    case failed(String)
}

enum ScreenCaptureError: Error {
    case sourceUnavailable
}

/// The frame consumer, replaced on the main actor and read on the stream's queue.
private final class ScreenFrameConsumer: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?

    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return handler }
        set { lock.lock(); handler = newValue; lock.unlock() }
    }
}

/// Receives the stream's frames and stop notifications on the stream's own queues, so
/// `ScreenCapture` itself stays main-actor bound.
final class ScreenStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let frames: ScreenFrameSink
    private let consumer: ScreenFrameConsumer
    private let stopped: @MainActor @Sendable () async -> Void

    fileprivate init(frames: ScreenFrameSink,
                     consumer: ScreenFrameConsumer,
                     stopped: @escaping @MainActor @Sendable () async -> Void) {
        self.frames = frames
        self.consumer = consumer
        self.stopped = stopped
    }

    /// Only complete frames are drawn: an idle or blank frame carries no new picture, and a
    /// suspended one carries a stale surface.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[String: Any]],
              let status = attachments.first?[SCStreamFrameInfo.status.rawValue] as? Int,
              status == SCFrameStatus.complete.rawValue else { return }
        guard let buffer = sampleBuffer.imageBuffer else { return }
        frames.deliver(buffer)
        consumer.onFrame?(buffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in await stopped() }
    }
}

/// Local screen capture. The stream feeds `ScreenPreview` and, when a consumer is attached,
/// `onFrame`.
@MainActor @Observable
final class ScreenCapture {
    private(set) var state: ScreenCaptureState = .idle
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
    /// Receives every captured frame with its presentation timestamp. Called on the stream's
    /// queue, so the consumer must return without waiting; the buffer is not copied and is only
    /// valid for the duration of the call.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        get { frameConsumer.onFrame }
        set { frameConsumer.onFrame = newValue }
    }

    var isRunning: Bool { state == .running }

    /// Whether the toggle has anything to do. Sources cannot be listed before the permission is
    /// granted, so an empty list only means "nothing to capture" once a start has enumerated and
    /// found nothing.
    var canStart: Bool { state != .noSource && state != .requestingPermission }

    @ObservationIgnored private let queue = DispatchQueue(label: "PaneCord.screen.frames")
    @ObservationIgnored private let frameConsumer = ScreenFrameConsumer()
    @ObservationIgnored private let preflight: @Sendable () -> Bool
    @ObservationIgnored private let requestAccess: @Sendable () -> Bool
    @ObservationIgnored private var permission = ScreenPermissionMachine()
    @ObservationIgnored private var content: SCShareableContent?
    @ObservationIgnored private var stream: SCStream?
    @ObservationIgnored private var output: ScreenStreamOutput?
    @ObservationIgnored private var primaryDisplayID: String?
    /// Bumped by stop, so a permission answer that arrives late cannot start a stream.
    @ObservationIgnored private var generation = 0

    init(preflight: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
         requestAccess: @escaping @Sendable () -> Bool = { CGRequestScreenCaptureAccess() }) {
        self.preflight = preflight
        self.requestAccess = requestAccess
    }

    /// Re-reads the shareable sources. Enumerating needs the permission, so a failure leaves the
    /// list as it was rather than reporting an error the panel cannot act on.
    func refreshSources() async {
        guard state != .running, state != .requestingPermission else { return }
        guard let loaded = try? await Self.loadContent() else { return }
        content = loaded
        sources = Self.sources(from: loaded)
        primaryDisplayID = Self.primaryDisplayID(from: loaded)
        if state == .noSource, !sources.isEmpty { state = .idle }
    }

    /// Starts capture. Permission is asked at most once; a denial is reported as `denied` and the
    /// stream is never started.
    func start() async {
        guard state != .running, state != .requestingPermission else { return }
        generation += 1
        let token = generation
        permission.adopt(preflightGranted: preflight())
        if permission.state == .unknown {
            guard permission.beginRequest() else { return }
            state = .requestingPermission
            let request = requestAccess
            let granted = await Task.detached { request() }.value
            guard token == generation else { return }
            permission.resolve(granted: granted)
        }
        guard permission.canCapture else {
            state = .denied
            return
        }
        do {
            let loaded = try await Self.loadContent()
            guard token == generation else { return }
            content = loaded
            sources = Self.sources(from: loaded)
            primaryDisplayID = Self.primaryDisplayID(from: loaded)
        } catch {
            guard token == generation else { return }
            state = Self.isDenied(error) ? .denied : .failed("Could not read the screens on this Mac.")
            return
        }
        guard let source = ScreenSourceSelection.select(from: sources,
                                                        savedID: selectedID,
                                                        primaryDisplayID: primaryDisplayID) else {
            state = .noSource
            return
        }
        do {
            try await open(source)
            guard token == generation else { return }
            state = .running
        } catch {
            guard token == generation else { return }
            state = Self.isDenied(error) ? .denied : .failed("Could not start screen capture.")
        }
    }

    /// Stops capture and releases the stream. A permission outcome is kept, so the panel keeps
    /// explaining why the screen cannot be shared.
    func stop() {
        generation += 1
        let stream = self.stream
        self.stream = nil
        output = nil
        if let stream { Task { try? await stream.stopCapture() } }
        if state != .denied { state = .idle }
    }

    /// Chooses the source to capture. A running stream switches to it immediately; a stopped one
    /// picks it up on the next start.
    func select(_ id: String?) {
        selectedID = id
        guard state == .running else { return }
        Task { await restart() }
    }

    /// Reopens the stream on the current selection, falling back to the primary display when the
    /// chosen source is gone.
    private func restart() async {
        generation += 1
        let token = generation
        await closeStream()
        guard let source = ScreenSourceSelection.select(from: sources,
                                                        savedID: selectedID,
                                                        primaryDisplayID: primaryDisplayID) else {
            state = .noSource
            return
        }
        do {
            try await open(source)
            guard token == generation else { return }
            state = .running
        } catch {
            guard token == generation else { return }
            state = .failed("Could not switch the screen.")
        }
    }

    /// A stopped stream is usually the captured window closing or the display being unplugged.
    /// Re-enumerates and falls back to the primary display when the chosen source is gone.
    private func streamStopped() async {
        guard state == .running else { return }
        generation += 1
        let token = generation
        await closeStream()
        guard let loaded = try? await Self.loadContent() else {
            guard token == generation else { return }
            state = .failed("Screen capture stopped.")
            return
        }
        guard token == generation else { return }
        content = loaded
        sources = Self.sources(from: loaded)
        primaryDisplayID = Self.primaryDisplayID(from: loaded)
        let stillThere = sources.contains { $0.id == selectedID }
        guard let source = ScreenSourceSelection.select(from: sources,
                                                        savedID: stillThere ? selectedID : nil,
                                                        primaryDisplayID: primaryDisplayID) else {
            state = .noSource
            return
        }
        do {
            try await open(source)
            guard token == generation else { return }
            state = .running
        } catch {
            guard token == generation else { return }
            state = .failed("Screen capture stopped.")
        }
    }

    /// Builds the stream for one source and starts it. A source that vanished between enumeration
    /// and start fails here rather than capturing something the user did not pick.
    private func open(_ source: ScreenSource) async throws {
        guard let content else { throw ScreenCaptureError.sourceUnavailable }
        let filter: SCContentFilter
        switch source.kind {
        case .display:
            guard let display = content.displays.first(where: { String($0.displayID) == source.id }) else {
                throw ScreenCaptureError.sourceUnavailable
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
        case .window:
            guard let window = content.windows.first(where: { String($0.windowID) == source.id }) else {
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
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 3
        let output = ScreenStreamOutput(frames: frames, consumer: frameConsumer) { [weak self] in
            await self?.streamStopped()
        }
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.output = output
        self.stream = stream
    }

    private func closeStream() async {
        guard let stream else { return }
        self.stream = nil
        output = nil
        try? await stream.stopCapture()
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
            return ScreenSource(id: String(window.windowID), name: name, kind: .window)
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
        return screen?.localizedName ?? "Display \(index + 1)"
    }
}
