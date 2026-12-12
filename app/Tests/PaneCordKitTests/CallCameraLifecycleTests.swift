import AppKit
import AVFoundation
import Testing
@testable import PaneCordKit

/// No device discovery, system permission prompt or live capture.
@MainActor private final class CallCameraPrompt {
    var devices = [CameraDevice(id: "a", name: "A"), CameraDevice(id: "b", name: "B")]
    var allowed = true
    private(set) var requests = 0
    private let answers = AsyncStream<Bool>.makeStream()

    func camera() -> CameraCapture {
        CameraCapture(requestAccess: { await self.request() }, authorization: { .notDetermined },
                      inventory: { (self.devices, self.devices.first?.id) })
    }

    private func request() async -> Bool {
        requests += 1
        for await answer in answers.stream { return answer }
        return false
    }

    func waitForRequest() async throws {
        for _ in 0..<200 where requests == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(requests == 1)
    }

    func resolve(_ granted: Bool) {
        answers.continuation.yield(granted)
        answers.continuation.finish()
    }
}

@MainActor @Suite struct CallCameraLifecycleTests {
    @Test func deniedPermissionIsKeptAcrossStopAndSelectionChanges() async {
        let prompt = CallCameraPrompt()
        let camera = CameraCapture(requestAccess: { Issue.record("Unexpected prompt"); return false },
                                   authorization: { .denied }, inventory: { (prompt.devices, "a") })
        camera.select("b")
        await camera.start()
        camera.stop()
        #expect(camera.selectedID == "b")
        #expect(camera.state == .denied)
        #expect(camera.session == nil)
        camera.select(nil)
        #expect(camera.selectedID == nil)
        #expect(camera.state == .denied)
    }

    @Test func stoppedRequestCannotOverrideTheNextStartOrItsSelection() async throws {
        let prompt = CallCameraPrompt()
        let camera = prompt.camera()
        camera.select("b")
        let first = Task { await camera.start() }
        try await prompt.waitForRequest()
        camera.select("a")
        #expect(camera.selectedID == "b")
        camera.stop()
        camera.select("a")
        let second = Task.immediate { @MainActor in await camera.start() }
        #expect(camera.state == .requestingPermission)
        prompt.resolve(false)
        await first.value
        await second.value
        #expect(prompt.requests == 1)
        #expect(camera.selectedID == "a")
        #expect(camera.state == .denied)
        #expect(camera.session == nil)
    }

    @Test func lateAnswerIsDiscardedAfterStopOrLossOfCallAccess() async throws {
        for stop in [true, false] {
            let prompt = CallCameraPrompt()
            let camera = prompt.camera()
            let pending = Task { await camera.start(whileAllowed: { prompt.allowed }) }
            try await prompt.waitForRequest()
            if stop { camera.stop() } else { prompt.allowed = false }
            prompt.devices = []
            prompt.resolve(true)
            await pending.value
            #expect(camera.state == .idle)
            #expect(camera.session == nil)
            #expect(camera.devices.count == 2)
        }
    }

    @Test func publicationCannotChangeSourceWhileWaitingForPermission() async throws {
        for id: String? in [nil, "a"] {
            let prompt = CallCameraPrompt()
            let camera = prompt.camera()
            camera.select(id)
            camera.onFrame = { _, _ in Issue.record("Unexpected camera frame") }
            let pending = Task { await camera.start() }
            try await prompt.waitForRequest()
            let unplugged = prompt.devices.removeFirst()
            prompt.resolve(true)
            await pending.value
            camera.onFrame = nil
            camera.stop()
            #expect(camera.state == .noCamera)
            #expect(camera.session == nil)
            #expect(camera.devices.map(\.id) == ["b"])
            #expect(camera.selectedID == id)
            prompt.devices.append(unplugged)
            camera.refreshDevices()
            #expect(camera.state == .idle)
            #expect(camera.selectedID == id)
        }
    }

    @Test func emptyPickerRecoversWithoutRequestingPermission() async {
        let prompt = CallCameraPrompt()
        let camera = prompt.camera()
        let original = prompt.devices
        prompt.devices = []
        await camera.start()
        #expect(camera.state == .noCamera)
        prompt.devices = original
        camera.refreshDevices()
        #expect(camera.devices == original)
        #expect(camera.state == .idle)
        #expect(prompt.requests == 0)
    }

    @Test func bothPreviewsFitTheWholeFrameAndReleaseOnlyTheRetiredSession() throws {
        let first = AVCaptureSession(), next = AVCaptureSession()
        let sidebar = CameraPreviewView(frame: .zero), workspace = CameraPreviewView(frame: .zero)
        sidebar.show(first, cornerRadius: 8)
        workspace.show(first, cornerRadius: 14)
        let small = try preview(in: sidebar)
        let large = try preview(in: workspace)
        for size in [CGSize(width: 132, height: 108), CGSize(width: 440, height: 150),
                     CGSize(width: 176, height: 150)] {
            workspace.setFrameSize(size)
            workspace.layoutSubtreeIfNeeded()
            #expect(large.frame == workspace.bounds)
            #expect(large.videoGravity == .resizeAspect)
            #expect(workspace.layer?.masksToBounds == true)
            #expect(workspace.window == nil)
        }
        workspace.show(first, cornerRadius: 10)
        #expect(try preview(in: workspace) === large)
        #expect(workspace.layer?.cornerRadius == 10)
        sidebar.show(next, cornerRadius: 8)
        #expect(small.session == nil && small.superlayer == nil)
        let current = try preview(in: sidebar)
        CameraPreviewView.detachAll(from: first)
        #expect(large.session == nil && large.superlayer == nil)
        #expect(current.session === next)
        CameraPreview.dismantleNSView(sidebar, coordinator: ())
        #expect(current.session == nil && current.superlayer == nil)
    }

    @Test func switchingInputDropsBothOldImagesBeforeReattachingTheSameSession() throws {
        let session = AVCaptureSession()
        let views = [CameraPreviewView(frame: .zero), CameraPreviewView(frame: .zero)]
        var buffer: CVPixelBuffer?
        try #require(CVPixelBufferCreate(nil, 16, 16, kCVPixelFormatType_32BGRA,
                                         [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                                         &buffer) == kCVReturnSuccess)
        let old = try views.map { view in
            view.show(session, cornerRadius: 8)
            let layer = try preview(in: view)
            layer.contents = buffer
            try #require(layer.contents != nil)
            return layer
        }
        let detached = CameraPreviewView.detachAll(from: session)
        #expect(detached.count == 2)
        for layer in old {
            #expect(layer.contents == nil && layer.session == nil && layer.superlayer == nil)
        }
        for view in detached {
            view.attach(session)
            let layer = try preview(in: view)
            #expect(layer.session === session)
            #expect(layer.contents == nil)
            #expect(!old.contains(layer))
            view.detach()
        }
    }

    private func preview(in view: CameraPreviewView) throws -> AVCaptureVideoPreviewLayer {
        try #require(view.layer?.sublayers?.compactMap { $0 as? AVCaptureVideoPreviewLayer }.first)
    }
}
