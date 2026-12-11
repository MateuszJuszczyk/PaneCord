@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation

/// A camera reduced to the facts the selection rule and the picker need.
struct CameraDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Chooses the camera to open. A saved id wins while that device is present, then the system
/// default, then the first device. Nil when the system reports no camera at all.
enum CameraDeviceSelection {
    static func select(from devices: [CameraDevice], savedID: String?, defaultID: String?) -> CameraDevice? {
        if let savedID, let saved = devices.first(where: { $0.id == savedID }) { return saved }
        if let defaultID, let fallback = devices.first(where: { $0.id == defaultID }) { return fallback }
        return devices.first
    }
}

/// The authorization answers the system can give, mirrored so the state machine stays pure.
enum CameraAuthorization: Equatable, Sendable {
    case notDetermined, granted, denied, restricted

    /// Mirrors the system status. Anything unrecognised counts as undecided.
    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .denied: self = .denied
        case .restricted: self = .restricted
        default: self = .notDetermined
        }
    }
}

/// Camera permission as the panel shows it. A denial is its own state, not a capture failure,
/// so the panel can point at System Settings instead of reporting a broken camera.
enum CameraPermissionState: Equatable, Sendable {
    case unknown, requesting, granted, denied, restricted

    init(_ authorization: CameraAuthorization) {
        switch authorization {
        case .notDetermined: self = .unknown
        case .granted: self = .granted
        case .denied: self = .denied
        case .restricted: self = .restricted
        }
    }
}

/// Permission transitions. Only an undecided state asks, so a request is made at most once per
/// launch; a decided state is never reopened by a stale read.
struct CameraPermissionMachine: Equatable, Sendable {
    private(set) var state: CameraPermissionState

    init(state: CameraPermissionState = .unknown) {
        self.state = state
    }

    /// Whether the capture session may start.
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

    /// Records an authorization read from the system. A request in flight is left alone, so a
    /// stale read cannot interrupt it; a decision the user changed in System Settings is adopted.
    mutating func adopt(_ authorization: CameraAuthorization) {
        guard state != .requesting else { return }
        state = CameraPermissionState(authorization)
    }
}

/// What the panel shows for the camera.
enum CameraCaptureState: Equatable, Sendable {
    case idle
    case requestingPermission
    case denied
    case restricted
    case noCamera
    case starting
    case running
    case failed(String)
}

enum CameraCaptureError: Error {
    case deviceUnavailable
    case outputUnavailable
}

/// AVCaptureSession is safe to start and stop off the main actor but is not marked Sendable.
private struct CameraSessionBox: @unchecked Sendable {
    let session: AVCaptureSession
}

/// The frame consumer, replaced on the main actor and read on the capture queue.
private final class CameraFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?

    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return handler }
        set { lock.lock(); handler = newValue; lock.unlock() }
    }
}

/// Forwards captured frames to the sink. The output holds its delegate weakly, so the capture
/// object keeps this alive for as long as the session exists.
private final class CameraFrameOutput: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    private let sink: CameraFrameSink

    init(sink: CameraFrameSink) {
        self.sink = sink
    }

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let handler = sink.onFrame,
              let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        handler(buffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }
}

/// Local camera capture. The session feeds `CameraPreview` and, when a consumer is attached,
/// `onFrame`.
@MainActor @Observable
final class CameraCapture {
    private(set) var state: CameraCaptureState = .idle
    private(set) var devices: [CameraDevice] = []
    /// The camera the user chose. Nil follows the system default. A selection whose camera is
    /// gone is kept, so it is retried when the camera comes back.
    private(set) var selectedID: String?
    /// The session the preview renders. Nil while capture is stopped.
    private(set) var session: AVCaptureSession?
    /// The session preset the next start uses. The video send path sets it to the size the
    /// encoder was configured for, so a captured frame never has to be scaled before encoding.
    var preset: AVCaptureSession.Preset = .high
    /// Receives every captured frame with its presentation timestamp. Called on the capture
    /// queue, so the consumer must return without waiting; the buffer is not copied and is only
    /// valid for the duration of the call.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        didSet {
            if onFrame == nil { frameSink?.onFrame = nil }
        }
    }

    var isRunning: Bool { state == .running }

    @ObservationIgnored private let queue = DispatchQueue(label: "PaneCord.camera.session")
    @ObservationIgnored private let frameQueue = DispatchQueue(label: "PaneCord.camera.frames")
    @ObservationIgnored private var frameSink: CameraFrameSink?
    @ObservationIgnored private var frameOutput: CameraFrameOutput?
    @ObservationIgnored private let requestAccess: @Sendable () async -> Bool
    @ObservationIgnored private let authorization: @Sendable () -> CameraAuthorization
    @ObservationIgnored private var permission = CameraPermissionMachine()
    @ObservationIgnored private var input: AVCaptureDeviceInput?
    @ObservationIgnored private var disconnectObserver: NSObjectProtocol?
    /// Bumped by stop, so a permission answer that arrives late cannot start a session.
    @ObservationIgnored private var generation = 0

    init(requestAccess: @escaping @Sendable () async -> Bool = {
             await AVCaptureDevice.requestAccess(for: .video)
         },
         authorization: @escaping @Sendable () -> CameraAuthorization = {
             CameraAuthorization(AVCaptureDevice.authorizationStatus(for: .video))
         }) {
        self.requestAccess = requestAccess
        self.authorization = authorization
    }

    deinit {
        if let disconnectObserver { NotificationCenter.default.removeObserver(disconnectObserver) }
    }

    /// Re-reads the camera list. Enumerating needs no permission; only starting does.
    func refreshDevices() {
        devices = Self.listDevices()
    }

    /// Starts capture. Permission is asked at most once; a denial is reported as `denied` and
    /// the session is never started.
    func start() async {
        guard state != .running, state != .starting, state != .requestingPermission else { return }
        generation += 1
        let token = generation
        refreshDevices()
        guard !devices.isEmpty else { state = .noCamera; return }
        permission.adopt(authorization())
        if permission.state == .unknown {
            guard permission.beginRequest() else { return }
            state = .requestingPermission
            let granted = await requestAccess()
            permission.resolve(granted: granted)
            guard token == generation else { return }
            if Task.isCancelled { stop(); return }
        }
        switch permission.state {
        case .granted:
            break
        case .denied:
            state = .denied
            return
        case .restricted:
            state = .restricted
            return
        case .unknown, .requesting:
            state = .denied
            return
        }
        let device = if onFrame != nil, let selectedID {
            devices.first { $0.id == selectedID }
        } else {
            CameraDeviceSelection.select(from: devices, savedID: selectedID, defaultID: Self.defaultDeviceID())
        }
        guard let device else {
            state = .noCamera
            return
        }
        do {
            let session = try open(device)
            self.session = session
            observeDisconnects()
            let box = CameraSessionBox(session: session)
            state = .starting
            let running = await withCheckedContinuation { continuation in
                queue.async {
                    box.session.startRunning()
                    continuation.resume(returning: box.session.isRunning)
                }
            }
            guard token == generation else { return }
            guard !Task.isCancelled, input?.device.isConnected == true else {
                stop()
                if !Task.isCancelled { state = .noCamera }
                return
            }
            if running { state = .running }
            else {
                stop()
                state = .failed("Could not start the camera.")
            }
        } catch {
            state = .failed("Could not start the camera.")
        }
    }

    /// Stops capture and releases the session. A permission outcome is kept, so the panel keeps
    /// explaining why the camera cannot start.
    func stop() {
        generation += 1
        frameSink?.onFrame = nil
        frameSink = nil
        frameOutput = nil
        if let disconnectObserver {
            NotificationCenter.default.removeObserver(disconnectObserver)
            self.disconnectObserver = nil
        }
        if let session {
            let box = CameraSessionBox(session: session)
            queue.async { box.session.stopRunning() }
        }
        session = nil
        input = nil
        if state != .denied, state != .restricted { state = .idle }
    }

    /// Chooses the camera to open. A running session switches to it immediately; a stopped one
    /// picks it up on the next start.
    func select(_ id: String?) {
        selectedID = id
        guard state == .running, let session,
              let device = CameraDeviceSelection.select(from: devices,
                                                        savedID: id,
                                                        defaultID: Self.defaultDeviceID()) else { return }
        do {
            try switchInput(to: device, on: session)
        } catch {
            stop()
            state = .failed("Could not switch the camera.")
        }
    }

    /// Builds a session with the device as its only input and a video data output for `onFrame`.
    /// Configuration stays on the main actor; only `startRunning` and `stopRunning` go to the
    /// session queue.
    private func open(_ device: CameraDevice) throws -> AVCaptureSession {
        guard let captureDevice = Self.captureDevice(id: device.id) else { throw CameraCaptureError.deviceUnavailable }
        let input = try AVCaptureDeviceInput(device: captureDevice)
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(preset) { session.sessionPreset = preset }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw CameraCaptureError.deviceUnavailable
        }
        session.addInput(input)
        let sink = CameraFrameSink()
        sink.onFrame = onFrame
        let frameOutput = CameraFrameOutput(sink: sink)
        let output = AVCaptureVideoDataOutput()
        // A frame the consumer cannot keep up with is dropped rather than queued, so the capture
        // queue never backs up behind the encoder.
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(frameOutput, queue: frameQueue)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CameraCaptureError.outputUnavailable
        }
        session.addOutput(output)
        session.commitConfiguration()
        self.input = input
        self.frameSink = sink
        self.frameOutput = frameOutput
        return session
    }

    /// Replaces the session's input. A device that cannot be added leaves the previous input in
    /// place and the failure is reported to the caller.
    private func switchInput(to device: CameraDevice, on session: AVCaptureSession) throws {
        guard let captureDevice = Self.captureDevice(id: device.id) else { throw CameraCaptureError.deviceUnavailable }
        let next = try AVCaptureDeviceInput(device: captureDevice)
        session.beginConfiguration()
        if let input { session.removeInput(input) }
        guard session.canAddInput(next) else {
            if let input { session.addInput(input) }
            session.commitConfiguration()
            throw CameraCaptureError.deviceUnavailable
        }
        session.addInput(next)
        session.commitConfiguration()
        input = next
    }

    enum DisconnectAction { case ignore, stop, switchPreview }

    static func disconnectAction(state: CameraCaptureState, publishing: Bool,
                                 currentID: String?, disconnectedID: String) -> DisconnectAction {
        guard currentID == disconnectedID, state == .starting || state == .running else { return .ignore }
        // Never reconfigure an input while startRunning is on the session queue.
        return publishing || state == .starting ? .stop : .switchPreview
    }

    /// Watches for a camera that disappears mid-session.
    private func observeDisconnects() {
        guard disconnectObserver == nil else { return }
        let token = generation
        disconnectObserver = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification,
                                                                   object: nil,
                                                                   queue: .main) { [weak self] note in
            guard let id = (note.object as? AVCaptureDevice)?.uniqueID else { return }
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                self.deviceDisconnected(id)
            }
        }
    }

    /// Only a running local preview can switch to a replacement device.
    /// The saved selection is left alone so the next start retries it.
    private func deviceDisconnected(_ id: String) {
        guard let session else { return }
        let action = Self.disconnectAction(state: state, publishing: onFrame != nil,
                                           currentID: input?.device.uniqueID, disconnectedID: id)
        guard action != .ignore else { return }
        refreshDevices()
        if action == .stop {
            stop()
            state = .noCamera
            return
        }
        guard let fallback = CameraDeviceSelection.select(from: devices,
                                                          savedID: nil,
                                                          defaultID: Self.defaultDeviceID()) else {
            stop()
            state = .noCamera
            return
        }
        do {
            try switchInput(to: fallback, on: session)
        } catch {
            stop()
            state = .failed("The camera disconnected. Turn it back on to try again.")
        }
    }

    private static func listDevices() -> [CameraDevice] {
        discovery().devices.map { CameraDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    private static func captureDevice(id: String) -> AVCaptureDevice? {
        discovery().devices.first { $0.uniqueID == id }
    }

    private static func defaultDeviceID() -> String? {
        AVCaptureDevice.default(for: .video)?.uniqueID
    }

    private static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external,
                                                       .continuityCamera, .deskViewCamera],
                                         mediaType: .video,
                                         position: .unspecified)
    }
}
