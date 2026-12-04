// The LF1 data plane over a bounded-unit transport (packages/protocol/LINK.md section 6).

/// The data-plane carrier of bounded LF1 units.
///
/// One `send` call carries one unit: a single GATT write / notification, or one L2CAP CoC
/// segment. The platform implements this once a link is open; it owns no framing or trust logic.
/// `maxUnitBytes` is the effective MTU the peer accepts now — `RecordLink` fragments records to
/// fit it. Flow control (readiness / backpressure) and the connection lifecycle live elsewhere:
/// the lifecycle is `LinkStateMachine`; a real adapter adds backpressure when its platform needs
/// it. The in-memory loopback used for host tests needs neither.
public protocol UnitTransport: AnyObject {
    var maxUnitBytes: Int { get }

    /// Deliver one bounded unit (<= `maxUnitBytes`) toward the peer, in order.
    func send(_ unit: [UInt8])

    /// Register the handler invoked for each unit arriving from the peer.
    func onReceive(_ handler: @escaping ([UInt8]) -> Void)

    /// Release transport resources.
    func close()
}

/// Composes LF1 framing with a `UnitTransport`: fragments outgoing records into units sized to
/// the transport's MTU, and reassembles incoming units into whole records. One instance per open
/// link; record sequence numbers are per channel and wrap at 0xFFFF, matching `LinkReassembler`.
///
/// Pure glue — no clock, no trust, no I/O of its own. Used only after the link reaches READY
/// (see LINK.md); it does not drive the lifecycle. Not thread-safe: like `LinkReassembler`, the
/// connection owner (an actor) serializes all calls and discards the instance when the link
/// session ends (a new session gets a new RecordLink, so sequence numbers restart at 0).
public final class RecordLink {
    private let transport: UnitTransport
    private var reassembler: LinkReassembler
    private var nextSeq: [LinkFraming.Channel: Int] = [.control: 0, .bulk: 0, .media: 0]

    /// A whole record arrived and passed LF1 reassembly.
    public var onRecord: ((LinkFraming.Channel, [UInt8]) -> Void)?

    /// An incoming unit violated LF1; the link is now failed and must be torn down.
    public var onError: ((LinkFramingError) -> Void)?

    public init(
        transport: UnitTransport,
        maxRecordBytes: Int = ProtocolLimits.maxRecordBytes,
        maxReassemblyBytes: Int = ProtocolLimits.maxReassemblyBytesPerPeer,
        maxConcurrentIncomplete: Int = ProtocolLimits.maxConcurrentIncompleteRecords
    ) {
        self.transport = transport
        self.reassembler = LinkReassembler(
            maxRecordBytes: maxRecordBytes,
            maxReassemblyBytes: maxReassemblyBytes,
            maxConcurrentIncomplete: maxConcurrentIncomplete)
        transport.onReceive { [weak self] unit in self?.receive(unit) }
    }

    private func receive(_ unit: [UInt8]) {
        switch reassembler.accept(unit) {
        case .record(let channel, _, let bytes): onRecord?(channel, bytes)
        case .pending: break
        case .error(let e): onError?(e)
        }
    }

    /// Fragment `record` into LF1 units for `channel` and send them in order. Encoding happens
    /// before the sequence number advances, so a rejected record (empty or too large; throws
    /// `LinkFraming.EncodeError`) sends nothing and does not desynchronize the receiver.
    public func send(_ channel: LinkFraming.Channel, _ record: [UInt8]) throws {
        let seq = nextSeq[channel, default: 0]
        let units = try LinkFraming.encode(
            channel: channel, recordSeq: seq, record: record, maxUnitSize: transport.maxUnitBytes)
        nextSeq[channel] = (seq + 1) & 0xFFFF
        for unit in units { transport.send(unit) }
    }
}
