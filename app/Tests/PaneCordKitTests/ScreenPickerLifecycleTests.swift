import Foundation
import Testing
@testable import PaneCordKit

@MainActor @Suite struct ScreenPickerLifecycleTests {
    private let display = ScreenSource(id: "7", name: "Display", kind: .display)
    private let window = ScreenSource(id: "7", name: "Notes", kind: .window, ownerPID: 31)
    private let replacement = ScreenSource(id: "7", name: "Mail", kind: .window, ownerPID: 42)

    enum Interruption: CaseIterable { case dismiss, cancel, changeCall }

    @Test(arguments: Interruption.allCases)
    func lateGrantDoesNotEnumerateWindows(_ interruption: Interruption) async {
        let prompt = AsyncStream<Void>.makeStream()
        let answer = DispatchSemaphore(value: 0)
        let capture = ScreenCapture(preflight: { false }, requestAccess: {
            prompt.continuation.yield()
            if answer.wait(timeout: .now() + 5) == .timedOut {
                Issue.record("The test did not release its synthetic grant")
            }
            return true
        }, readSources: {
            Issue.record("A stale picker must not read window titles")
            return []
        })
        var current = true
        let pending = Task {
            defer { prompt.continuation.finish() }
            return await capture.loadSourcesForPicker { current }
        }
        var events = prompt.stream.makeAsyncIterator()
        await events.next()
        #expect(capture.state == .requestingPermission)
        switch interruption {
        case .dismiss:
            capture.dismissSourceList()
            #expect(capture.state == .idle)
        case .cancel: pending.cancel()
        case .changeCall: current = false
        }
        answer.signal()
        #expect(await pending.value == false)
        #expect(capture.sources.isEmpty)
        #expect(capture.state == .idle)
    }

    @Test(arguments: [false, true])
    func dismissedReadCannotReplaceANewList(goLive: Bool) async {
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        var first = true
        let capture = ScreenCapture(preflight: { true }, requestAccess: { false }, readSources: {
            guard first else { return [replacement] }
            first = false
            started.continuation.yield()
            var events = resume.stream.makeAsyncIterator()
            await events.next()
            return [window]
        })
        let pending = Task {
            defer { started.continuation.finish() }
            if goLive {
                #expect(await capture.loadSourcesForPicker() == false)
            } else {
                await capture.refreshSources()
            }
        }
        var events = started.stream.makeAsyncIterator()
        await events.next()
        capture.dismissSourceList()
        if goLive {
            #expect(await capture.loadSourcesForPicker())
        } else {
            await capture.refreshSources()
        }
        resume.continuation.yield()
        await pending.value
        #expect(capture.sources == [replacement])
        capture.dismissSourceList()
        #expect(capture.sources.isEmpty)
    }

    @Test func callChangeDuringEnumerationDropsTheResult() async {
        var current = true
        let capture = ScreenCapture(preflight: { true }, requestAccess: { false }, readSources: {
            current = false
            return [window]
        })
        let loaded = await capture.loadSourcesForPicker { current }
        #expect(!loaded)
        #expect(capture.sources.isEmpty && capture.state == .idle)
    }

    @Test func failedRefreshDiscardsTitlesAndReservationKeepsOnlyTheKey() async {
        var attempt = 0
        let capture = ScreenCapture(preflight: { true }, requestAccess: { false }, readSources: {
            attempt += 1
            if attempt == 2 { throw ScreenCaptureError.sourceUnavailable }
            return [display, window]
        })
        #expect(await capture.loadSourcesForPicker())
        #expect(capture.sources == [display, window])
        #expect(await capture.loadSourcesForPicker() == false)
        #expect(capture.sources.isEmpty)
        #expect(await capture.loadSourcesForPicker())
        capture.select(window.selectionKey)
        #expect(await capture.prepareForSharing())
        capture.dismissSourceList()
        #expect(capture.sources.isEmpty && capture.selectedID == window.selectionKey)
        capture.select(display.selectionKey)
        #expect(capture.selectedID == window.selectionKey)
        capture.stop()
    }

    @Test func missingWindowCannotReserveItsReplacementOrADisplay() async {
        let capture = ScreenCapture(preflight: { true }, requestAccess: { false },
                                    readSources: { [display, replacement] })
        capture.select(window.selectionKey)
        #expect(await capture.prepareForSharing() == false)
        #expect(capture.sources.isEmpty)
        #expect(capture.state == .failed(LocalizedString.string("voice.screen.sourceUnavailable")))
    }

    @Test func selectionAndAudioRequireFreshConsentAfterRefreshOrSourceLoss() {
        var selection = ScreenPickerSelection()
        selection.key = window.selectionKey
        selection.includeAudio = true
        #expect(selection.source(in: [display, window]) == window)
        #expect(selection.source(in: [display, replacement]) == nil)
        selection.invalidate()
        #expect(selection.sourceDisappeared(from: [display, replacement]))
        #expect(selection.source(in: [window]) == nil && !selection.includeAudio)
        selection.key = window.selectionKey
        selection.includeAudio = true
        selection.key = display.selectionKey
        #expect(!selection.includeAudio)
        selection.includeAudio = true
        selection.invalidate()
        #expect(!selection.sourceDisappeared(from: [display]))
        #expect(selection.source(in: [display]) == nil && !selection.includeAudio)
    }
}
