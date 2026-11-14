/// A bounded selector for one already transport-authenticated RTP stream.
/// Serialize access; ticks are caller-defined playout deadlines, not wall-clock time.
public struct VoiceJitterBuffer {
    public enum InsertResult: Equatable { case accepted, duplicate, tooOld, tooFar, capacity, staleEpoch, invalidPayload }
    public enum Playout: Equatable { case packet(sequence: UInt16, payload: [UInt8]), loss(sequence: UInt16), wait }
    public let maxPackets: Int
    public let maxBytes: Int
    public let reorderWindow: UInt16
    public let initialDelay: UInt64
    public private(set) var epoch: UInt64
    private var packets: [UInt16: [UInt8]] = [:]
    private var bytes = 0
    private var next: UInt16?
    private var deadline: UInt64?
    private var started = false

    /// Window must be below half the sequence space, making modular ordering unambiguous.
    public init(epoch: UInt64, maxPackets: Int, maxBytes: Int, reorderWindow: UInt16, initialDelay: UInt64) {
        precondition(maxPackets > 0 && maxBytes > 0 && reorderWindow > 0 && reorderWindow < 32768 && initialDelay <= 100)
        self.epoch = epoch; self.maxPackets = maxPackets; self.maxBytes = maxBytes
        self.reorderWindow = reorderWindow; self.initialDelay = initialDelay
    }

    /// The owner must supply a fresh, never-reused epoch for each stream generation.
    public mutating func reset(epoch: UInt64) {
        precondition(epoch > self.epoch)
        self.epoch = epoch; packets.removeAll(); bytes = 0; next = nil; deadline = nil; started = false
    }

    public mutating func insert(epoch: UInt64, sequence: UInt16, payload: [UInt8], tick: UInt64) -> InsertResult {
        guard epoch == self.epoch else { return .staleEpoch }
        guard !payload.isEmpty else { return .invalidPayload }
        if packets[sequence] != nil { return .duplicate }
        if let next {
            let delta = Int(Int16(bitPattern: sequence &- next))
            if delta < 0 {
                guard !started && -delta <= Int(reorderWindow) else { return .tooOld }
                // Moving the start must keep the entire buffered span inside the window.
                guard packets.keys.allSatisfy({ $0 &- sequence <= reorderWindow }) else { return .tooFar }
            } else if delta > Int(reorderWindow) { return .tooFar }
        }
        guard packets.count < maxPackets, payload.count <= maxBytes - bytes else { return .capacity }
        if let current = next {
            if !started && Int16(bitPattern: sequence &- current) < 0 { next = sequence }
        } else {
            next = sequence
            deadline = tick.addingReportingOverflow(initialDelay).overflow ? UInt64.max : tick + initialDelay
        }
        packets[sequence] = payload; bytes += payload.count
        return .accepted
    }

    /// Each due call consumes exactly one deadline; callers may catch up with repeated calls.
    public mutating func playout(tick: UInt64) -> Playout {
        guard let sequence = next, let due = deadline, tick >= due else { return .wait }
        started = true
        next = sequence &+ 1
        deadline = due == UInt64.max ? nil : due + 1
        if let payload = packets.removeValue(forKey: sequence) {
            bytes -= payload.count
            return .packet(sequence: sequence, payload: payload)
        }
        return .loss(sequence: sequence)
    }
}
