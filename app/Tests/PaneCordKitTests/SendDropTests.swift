import Foundation
import Testing
@testable import PaneCordKit

@Suite struct SendDropTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func restingStatesAreMergedOrClearlyApart() {
        let hidden = SendDrop(shown: false).shape(at: start)
        #expect(hidden.slot == 0 && hidden.diameter == 0 && hidden.content == 0)
        let shown = SendDrop(shown: true).shape(at: start)
        #expect(shown.width == SendDrop.diameter && shown.height == SendDrop.diameter && shown.content == 1)
        // At rest the glass container must not bridge the two shapes.
        #expect(shown.slot - shown.width > SendDrop.mergeDistance)
    }

    @Test func showingPinchesOffOnceAndHidingCoalesces() {
        var drop = SendDrop()
        drop.retarget(shown: true, at: start)
        let frames = stride(from: 0.0, through: drop.duration, by: 1.0 / 120).map { drop.shape(at: start + $0) }
        #expect(zip(frames, frames.dropFirst()).allSatisfy { $1.slot >= $0.slot })
        // The bridge snaps exactly once and the drop rings out before settling.
        let apart = frames.map { $0.slot - SendDrop.diameter > SendDrop.mergeDistance }
        #expect(zip(apart, apart.dropFirst()).filter { !$0 && $1 }.count == 1)
        #expect(frames.contains { $0.width > SendDrop.diameter * 1.05 })
        #expect(frames.last == SendDrop(shown: true).shape(at: start))

        drop.settle()
        drop.retarget(shown: false, at: start)
        #expect(drop.duration < SendDrop.travel)
        #expect(drop.shape(at: start + drop.duration) == SendDrop(shown: false).shape(at: start))
    }

    @Test func retargetingMidwayContinuesFromTheCurrentShape() {
        var drop = SendDrop()
        drop.retarget(shown: true, at: start)
        let mid = start + 0.3
        let before = drop.shape(at: mid).slot
        drop.retarget(shown: false, at: mid)
        #expect(abs(drop.shape(at: mid).slot - before) < 0.001)
    }
}
