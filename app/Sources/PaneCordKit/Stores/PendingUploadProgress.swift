import Foundation
import Observation

public typealias UploadProgressHandler = @MainActor @Sendable (_ part: UInt32, _ attempt: UInt32, _ sent: UInt64, _ total: UInt64) -> Void

/// Owned by one pending row for one send. Its byte updates redraw only the progress view.
@MainActor @Observable
final class PendingUploadProgress: Hashable {
    struct Counts: Equatable {
        let sent: UInt64
        let total: UInt64
    }

    private(set) var counts: Counts?
    @ObservationIgnored private var active = true
    @ObservationIgnored private var parts: [UInt32: (attempt: UInt32, sent: UInt64)] = [:]
    private let stagedSizes: [UInt64]?

    init(draft: MessageDraft) {
        stagedSizes = draft.uploadPath == .staged ? draft.files.map { UInt64($0.data.count) } : nil
    }

    func update(part: UInt32, attempt: UInt32, sent: UInt64, total: UInt64) {
        guard active, sent <= total else { return }
        if let sizes = stagedSizes {
            guard sizes.indices.contains(Int(part)), sizes[Int(part)] == total else { return }
        } else if part != 0 { return }
        if let last = parts[part] {
            guard attempt > last.attempt || (attempt == last.attempt && sent > last.sent) else { return }
        }
        parts[part] = (attempt, sent)
        counts = Counts(sent: parts.values.reduce(0) { $0 + $1.sent }, total: stagedSizes?.reduce(0, +) ?? total)
    }

    func finish() { active = false }
    nonisolated static func == (lhs: PendingUploadProgress, rhs: PendingUploadProgress) -> Bool { lhs === rhs }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}
