import os

/// Static names only: no payloads, identifiers, text or credentials enter signposts.
@MainActor
enum PerformanceTrace {
    static let log = OSLog(subsystem: "app.panecord.PaneCord", category: .pointsOfInterest)
    enum Operation: String, CaseIterable {
        case rowInsertion, rowRemoval, rowReload, tableDiff, consume, timelineCommit, tableUpdate, tableReload, visibleReload, heightCalculation
        var name: StaticString {
            switch self {
            case .rowInsertion: "Table insert rows"
            case .rowRemoval: "Table remove rows"
            case .rowReload: "Table reload rows"
            case .tableDiff: "Table incremental update"
            case .consume: "Session consume"
            case .timelineCommit: "Timeline commit"
            case .tableUpdate: "Table update"
            case .tableReload: "Table reload"
            case .visibleReload: "Visible rows reload"
            case .heightCalculation: "Height sizeThatFits"
            }
        }
    }
    #if DEBUG
    // Counters belong to one test scope. Other suites may render a table on
    // the same main actor while a benchmark is suspended.
    @MainActor final class Recorder {
        var counts: [Operation: Int]?
    }
    // Not `@TaskLocal`: Swift 6.3 and older isolate what it generates to the main actor.
    nonisolated static let recorder = TaskLocal<Recorder?>(wrappedValue: nil)
    static var counts: [Operation: Int]? {
        get { recorder.get()?.counts }
        set { recorder.get()?.counts = newValue }
    }
    #endif
    static func begin(_ operation: Operation) -> OSSignpostID {
        #if DEBUG
        recorder.get()?.counts?[operation, default: 0] += 1
        #endif
        guard log.signpostsEnabled else { return .invalid }
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: operation.name, signpostID: id)
        return id
    }
    static func end(_ operation: Operation, _ id: OSSignpostID) {
        guard id != .invalid else { return }
        os_signpost(.end, log: log, name: operation.name, signpostID: id)
    }
}
