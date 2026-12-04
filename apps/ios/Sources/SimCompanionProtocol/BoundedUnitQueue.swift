// Readiness / backpressure for device transports (packages/protocol/LINK.md section 5).

/// A FIFO of outgoing LF1 units with hard limits on count and bytes.
///
/// A platform adapter enqueues units from `RecordLink` and drains them only when its link is
/// ready (GATT: after the previous notification was sent, or while CoreBluetooth reports
/// `canSendWriteWithoutResponse`). When a limit would be exceeded, `offer` throws and enqueues
/// nothing, so memory stays bounded and the caller fails the link instead of buffering without
/// limit. Pure and deterministic; not thread-safe (the connection owner serializes calls).
public struct BoundedUnitQueue {
    public enum Overflow: Error, Equatable {
        case tooManyUnits(limit: Int)
        case tooManyBytes(limit: Int)
    }

    public let maxUnits: Int
    public let maxBytes: Int
    private var storage: [[UInt8]] = []
    private var head = 0
    public private(set) var queuedBytes = 0

    public init(maxUnits: Int, maxBytes: Int) {
        precondition(maxUnits > 0 && maxBytes > 0, "limits must be positive")
        self.maxUnits = maxUnits
        self.maxBytes = maxBytes
    }

    public var count: Int { storage.count - head }
    public var isEmpty: Bool { count == 0 }

    /// Append `unit`, or throw without changing the queue if a limit would be exceeded.
    public mutating func offer(_ unit: [UInt8]) throws {
        if count + 1 > maxUnits { throw Overflow.tooManyUnits(limit: maxUnits) }
        if queuedBytes + unit.count > maxBytes { throw Overflow.tooManyBytes(limit: maxBytes) }
        storage.append(unit)
        queuedBytes += unit.count
    }

    /// The oldest unit, without removing it (an adapter retries it if the platform was busy).
    public func peek() -> [UInt8]? { isEmpty ? nil : storage[head] }

    /// Remove and return the oldest unit.
    @discardableResult
    public mutating func poll() -> [UInt8]? {
        guard !isEmpty else { return nil }
        let unit = storage[head]
        head += 1
        queuedBytes -= unit.count
        if head > 64 && head * 2 > storage.count {   // compact occasionally; amortized O(1)
            storage.removeFirst(head)
            head = 0
        }
        return unit
    }

    public mutating func clear() {
        storage.removeAll()
        head = 0
        queuedBytes = 0
    }
}
