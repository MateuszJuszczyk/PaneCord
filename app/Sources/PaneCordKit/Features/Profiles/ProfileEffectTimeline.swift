import Foundation

/// When each layer of a profile effect is on screen.
///
/// Discord authors an effect as layers that each start at an offset, run for a duration and
/// then either stop or wait a delay and run again. Drawing every layer at once shows a
/// composite of the whole animation rather than one moment of it, so the backdrop asks this
/// for the moment it is drawing.
struct ProfileEffectTimeline: Equatable {
    /// One layer's window, in milliseconds from the start of the effect.
    struct Window: Equatable {
        var start: Int
        var duration: Int
        var loopDelay: Int
        var isLooping: Bool
    }

    private(set) var windows: [Window]

    init(layers: [ProfileEffectLayer]) {
        windows = layers.map {
            Window(start: max(0, $0.startMilliseconds),
                   duration: max(0, $0.durationMilliseconds),
                   loopDelay: max(0, $0.loopDelayMilliseconds),
                   isLooping: $0.isLooping)
        }
    }

    /// Whether any layer moves, so a still effect does not need a timeline at all.
    var isAnimated: Bool {
        windows.contains { $0.duration > 0 || $0.start > 0 }
    }

    /// Whether the layer at `index` is on screen `elapsed` milliseconds into the effect.
    ///
    /// A layer with no duration is a still image: it appears at its start and stays. A layer
    /// that loops repeats on a period of its duration plus its delay; one that does not stops
    /// at the end of its duration.
    func isVisible(_ index: Int, at elapsed: Int) -> Bool {
        guard windows.indices.contains(index) else { return false }
        let window = windows[index]
        guard elapsed >= window.start else { return false }
        guard window.duration > 0 else { return true }
        let offset = elapsed - window.start
        guard window.isLooping else { return offset < window.duration }
        let period = window.duration + window.loopDelay
        return offset % period < window.duration
    }
}
