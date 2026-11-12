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
    // Opt-in, MainActor-isolated counters for synthetic tests only. No production allocation.
    static var counts: [Operation: Int]?
    #endif
    static func begin(_ operation: Operation) -> OSSignpostID {
        #if DEBUG
        if counts != nil { counts![operation, default: 0] += 1 }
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
