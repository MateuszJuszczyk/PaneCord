@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Observation
import Synchronization

/// A camera reduced to the facts the selection rule and the picker need.
struct CameraDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
}

/// A local preview may fall back to another device. A broadcast with a known source may not.
enum CameraDeviceSelection {
    static func select(from devices: [CameraDevice], savedID: String?, defaultID: String?,
                       publishing: Bool = false) -> CameraDevice? {
        if let savedID, let saved = devices.first(where: { $0.id == savedID }) { return saved }
        if publishing, savedID != nil { return nil }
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
private final class CameraSessionBox: @unchecked Sendable {
    let session: AVCaptureSession
    private let cancelled = Mutex(false)

    init(session: AVCaptureSession) { self.session = session }

    func start() -> Bool {
        // A previous session may still be stopping ahead of us on the serial queue.
        guard !cancelled.withLock({ $0 }) else { return false }
        session.startRunning()
        return session.isRunning
    }

    func cancel() { cancelled.withLock { $0 = true } }
}

/// The frame consumer, replaced on the main actor and read on the capture queue.
private final class CameraFrameSink: @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?

    func setHandler(_ handler: (@Sendable (CVPixelBuffer, CMTime) -> Void)?) {
        lock.withLock { self.handler = handler }
    }

    func deliver(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        // Once stop clears the handler, a queued callback cannot still invoke a saved copy.
        lock.withLock { handler?(buffer, timestamp) }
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
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        sink.deliver(buffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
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
    private var activeSession: CameraSessionBox?
    var session: AVCaptureSession? { activeSession?.session }
    /// The session preset the next start uses. The video send path sets it to the size the
    /// encoder was configured for, so a captured frame never has to be scaled before encoding.
    var preset: AVCaptureSession.Preset = .high
    /// Receives every captured frame with its presentation timestamp. Called on the capture
    /// queue, so the consumer must return without waiting; the buffer is not copied and is only
    /// valid for the duration of the call.
    var onFrame: (@Sendable (CVPixelBuffer, CMTime) -> Void)? {
        didSet {
            if onFrame == nil { frameSink?.setHandler(nil) }
        }
    }

    var isRunning: Bool { state == .running }

    @ObservationIgnored private let queue = DispatchQueue(label: "PaneCord.camera.session")
    @ObservationIgnored private let frameQueue = DispatchQueue(label: "PaneCord.camera.frames")
    @ObservationIgnored private var frameSink: CameraFrameSink?
    @ObservationIgnored private var frameOutput: CameraFrameOutput?
    @ObservationIgnored private let requestAccess: @Sendable () async -> Bool
    var cameraRevoked: Bool {
        let status = authorization()
        return status == .denied || status == .restricted
    }
    @ObservationIgnored private let authorization: @Sendable () -> CameraAuthorization
    @ObservationIgnored private var permissionRequest: Task<Bool, Never>?
    @ObservationIgnored private let inventory: @MainActor () -> (devices: [CameraDevice], defaultID: String?)
    @ObservationIgnored private var defaultID: String?
    @ObservationIgnored private var input: AVCaptureDeviceInput?
    @ObservationIgnored private var deviceObservers: [NSObjectProtocol] = []
    /// Bumped by stop, so a permission answer that arrives late cannot start a session.
    @ObservationIgnored private var generation = 0

    init(requestAccess: @escaping @Sendable () async -> Bool = {
             await AVCaptureDevice.requestAccess(for: .video)
         },
         authorization: @escaping @Sendable () -> CameraAuthorization = {
             CameraAuthorization(AVCaptureDevice.authorizationStatus(for: .video))
         },
         inventory: @escaping @MainActor () -> (devices: [CameraDevice], defaultID: String?) = {
             (CameraCapture.listDevices(), AVCaptureDevice.default(for: .video)?.uniqueID)
         }) {
        self.requestAccess = requestAccess
        self.authorization = authorization
        self.inventory = inventory
    }

    isolated deinit {
        for observer in deviceObservers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Keep the picker current even when the last device was unplugged and Start is disabled.
    func refreshDevices() {
        if deviceObservers.isEmpty {
            for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
                let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
                    [weak self] note in
                    guard (note.object as? AVCaptureDevice)?.hasMediaType(.video) == true else { return }
                    Task { @MainActor in self?.refreshDevices() }
                }
                deviceObservers.append(observer)
            }
        }
        (devices, defaultID) = inventory()
        clearMissingCameraIfAvailable()
        // Reconcile against the current input. A notification from a retired session can arrive late.
        if let current = input?.device, !current.isConnected || !devices.contains(where: { $0.id == current.uniqueID }) {
            deviceDisconnected(current.uniqueID)
        }
    }

    private func clearMissingCameraIfAvailable() {
        if state == .noCamera, !devices.isEmpty,
           selectedID == nil || devices.contains(where: { $0.id == selectedID }) { state = .idle }
    }

    private func requestPermission() async -> Bool {
        // A stop retires its caller, but cannot dismiss the system prompt. A restart can join it.
        if let permissionRequest { return await permissionRequest.value }
        let request = Task { [weak self, requestAccess] in
            defer { self?.permissionRequest = nil }
            guard self?.state == .requestingPermission else { return false }
            return await requestAccess()
        }
        permissionRequest = request
        return await request.value
    }

    /// Starts capture. Permission is asked at most once; a denial is reported as `denied` and
    /// the session is never started.
    func start() async {
        await start(whileAllowed: { true })
    }

    func start(whileAllowed: @MainActor () -> Bool) async {
        guard state != .running, state != .starting, state != .requestingPermission else { return }
        guard !Task.isCancelled, whileAllowed() else { return }
        generation += 1
        let token = generation
        refreshDevices()
        let publishing = onFrame != nil
        guard let initial = CameraDeviceSelection.select(from: devices, savedID: selectedID,
                                                        defaultID: defaultID, publishing: publishing) else {
            state = .noCamera
            return
        }
        var permission = CameraPermissionMachine(state: CameraPermissionState(authorization()))
        if permission.beginRequest() {
            state = .requestingPermission
            let granted = await requestPermission()
            guard token == generation else { return }
            guard !Task.isCancelled, whileAllowed() else { stop(); return }
            permission.resolve(granted: granted)
            refreshDevices()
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
        // The system default may have changed while the prompt was up. Do not send a
        // different camera from the one selected at the start of this broadcast.
        let device = CameraDeviceSelection.select(from: devices, savedID: publishing ? initial.id : selectedID,
                                                  defaultID: defaultID, publishing: publishing)
        guard let device else {
            state = .noCamera
            return
        }
        guard !Task.isCancelled, whileAllowed() else { stop(); return }
        do {
            let session = try open(device)
            let box = CameraSessionBox(session: session)
            activeSession = box
            state = .starting
            let running = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: box.start())
                }
            }
            guard token == generation else { return }
            guard !Task.isCancelled, whileAllowed() else { stop(); return }
            guard input?.device.isConnected == true else {
                stop()
                state = .noCamera
                refreshDevices()
                return
            }
            if running {
                frameSink?.setHandler(onFrame)
                state = .running
            } else {
                stop()
                state = .failed(LocalizedString.string("voice.camera.unavailable"))
            }
        } catch {
            state = .failed(LocalizedString.string("voice.camera.unavailable"))
        }
    }

    /// Stops capture and releases the session. A permission outcome is kept, so the panel keeps
    /// explaining why the camera cannot start.
    func stop() {
        generation += 1
        frameSink?.setHandler(nil)
        frameSink = nil
        frameOutput = nil
        if let box = activeSession {
            box.cancel()
            CameraPreviewView.detachAll(from: box.session)
            queue.async { box.session.stopRunning() }
        }
        activeSession = nil
        input = nil
        if state != .denied, state != .restricted, state != .noCamera { state = .idle }
    }

    /// Chooses the camera to open. A running session switches to it immediately; a stopped one
    /// picks it up on the next start.
    func select(_ id: String?) {
        guard state != .requestingPermission, state != .starting else { return }
        guard state == .running, let session else {
            selectedID = id
            clearMissingCameraIfAvailable()
            return
        }
        guard onFrame == nil else { return }
        guard let device = CameraDeviceSelection.select(from: devices, savedID: id,
                                                        defaultID: defaultID) else { return }
        do {
            try switchInput(to: device, on: session)
            selectedID = id
        } catch {
            stop()
            state = .failed(LocalizedString.string("voice.camera.unavailable"))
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
        if input?.device.uniqueID == device.id, input?.device.isConnected == true { return }
        guard let captureDevice = Self.captureDevice(id: device.id) else { throw CameraCaptureError.deviceUnavailable }
        let next = try AVCaptureDeviceInput(device: captureDevice)
        let previews = CameraPreviewView.detachAll(from: session)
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
        for preview in previews { preview.attach(session) }
    }

    enum DisconnectAction { case ignore, stop, switchPreview }

    static func disconnectAction(state: CameraCaptureState, publishing: Bool,
                                 currentID: String?, disconnectedID: String) -> DisconnectAction {
        guard currentID == disconnectedID, state == .starting || state == .running else { return .ignore }
        // Never reconfigure an input while startRunning is on the session queue.
        return publishing || state == .starting ? .stop : .switchPreview
    }

    /// Only a running local preview can switch to a replacement device.
    /// The saved selection is left alone so the next start retries it.
    private func deviceDisconnected(_ id: String) {
        guard let session else { return }
        let action = Self.disconnectAction(state: state, publishing: onFrame != nil,
                                           currentID: input?.device.uniqueID, disconnectedID: id)
        guard action != .ignore else { return }
        if action == .stop {
            stop()
            state = .noCamera
            return
        }
        guard let fallback = CameraDeviceSelection.select(from: devices,
                                                          savedID: nil,
                                                          defaultID: defaultID) else {
            stop()
            state = .noCamera
            return
        }
        do {
            try switchInput(to: fallback, on: session)
        } catch {
            stop()
            state = .failed(LocalizedString.string("voice.camera.unavailable"))
        }
    }

    private static func listDevices() -> [CameraDevice] {
        discovery().devices.filter(\.isConnected).map { CameraDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    private static func captureDevice(id: String) -> AVCaptureDevice? {
        discovery().devices.first { $0.uniqueID == id && $0.isConnected }
    }

    private static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external,
                                                       .continuityCamera, .deskViewCamera],
                                         mediaType: .video,
                                         position: .unspecified)
    }
}
