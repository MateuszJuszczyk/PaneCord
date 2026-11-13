import Foundation

/// Accounts for pending/failed upload data, including payloads still owned by a request.
final class UploadRetentionBudget: @unchecked Sendable {
    static let shared = UploadRetentionBudget(limit: 32 * 1024 * 1024)
    let limit: Int
    private let lock = NSLock()
    private var used = 0
    init(limit: Int) { self.limit = limit }
    var retainedBytes: Int { lock.lock(); defer { lock.unlock() }; return used }
    func reserve(_ bytes: Int) -> UploadByteLease? {
        lock.lock(); defer { lock.unlock() }
        guard bytes >= 0, bytes <= limit - used else { return nil }
        used += bytes
        return UploadByteLease(bytes: bytes, owner: self)
    }
    fileprivate func release(_ bytes: Int) { lock.lock(); used -= bytes; lock.unlock() }
}
final class UploadByteLease: @unchecked Sendable {
    let bytes: Int
    private let owner: UploadRetentionBudget
    fileprivate init(bytes: Int, owner: UploadRetentionBudget) { self.bytes = bytes; self.owner = owner }
    deinit { owner.release(bytes) }
}
final class RetainedUpload {
    let draft: MessageDraft
    let lease: UploadByteLease
    init(draft: MessageDraft, lease: UploadByteLease) { self.draft = draft; self.lease = lease }
}
