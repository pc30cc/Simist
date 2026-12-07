import CoreBluetooth
import Foundation
import SimCompanionProtocol
import SimCompanionSecure

// The companion's side of an L2CAP CoC channel (ADR-0008 PROPOSED; LINK.md 5.3 and 6): the `ChannelStream` of
// L2capCompanionChannels (SimCompanionProtocol), which owns the offer check, the channel handshake, the bind and every
// decision. It cannot be compiled on Linux (CI and the Mac compile it); it has never run on a phone. It moves bytes
// only: LS1 framing (StreamDeframer / StreamFraming), no cryptography. Wired by WS-W: BLECentralTransport forwards
// `peripheral(_:didOpen:error:)` to `CentralL2capConnector` (Link/L2capLink.swift), which wraps the opened channel here.
// The channel keyring is `ControlChannelKeyring` over the session's Noise keyring; `PinnedChannelKeyring` below is an
// alternative over a raw key source (kept, unused).

/// KK handshakes for channels with this side's static key and the gateway key pinned by the pairing (a channel-only
/// keyring). `localPrivateKey` reads the static private key for one channel handshake (DECISIONS D19 item 4); that
/// copy is zeroed once the handshake object exists, so no private key is held between handshakes, and nil refuses the
/// handshake (our copy only; the binding's and snow's copies are RA-001's). `peerPublic` returns the current pin; nil
/// means unpaired, so no channel opens.
final class PinnedChannelKeyring: ChannelKeyring {
    private let localPrivateKey: () -> Data?
    private let peerPublic: () -> Data?

    init(localPrivateKey: @escaping () -> Data?, peerPublic: @escaping () -> Data?) {
        self.localPrivateKey = localPrivateKey
        self.peerPublic = peerPublic
    }

    func newChannelHandshake(initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        guard let peer = peerPublic(), var key = localPrivateKey() else { return nil }
        defer { key.resetBytes(in: 0..<key.count) }
        return UniffiNoiseEngine(try NoiseHandshake.reconnect(initiator: initiator, localPrivate: key,
                                                              peerPublic: peer, prologue: Data(prologue)))
    }
}

/// One L2CAP channel's byte streams, on the Bluetooth queue (the central manager's queue). Every call and every
/// callback runs on that queue.
final class L2CAPChannelTransport: NSObject, StreamDelegate, ChannelStream {
    private let queue: DispatchQueue
    private let deframer = StreamDeframer()
    private var sendQueue: BoundedUnitQueue
    private var channel: CBL2CAPChannel?
    /// The frame being written and how much of it the output stream took (partial writes resume here).
    private var writing: [UInt8]?
    private var written = 0
    private var finished = false
    private let readBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    private var onRecord: (([UInt8]) -> Void)?
    private var onClosed: ((String?) -> Void)?

    /// `queue` must be the queue the CBCentralManager delivers on. The send queue holds at most `maxFrames` frames and
    /// `maxBytes` bytes; beyond that `send` fails and the channel closes (bounded, never buffers without limit).
    init(queue: DispatchQueue, maxFrames: Int = 8, maxBytes: Int = 2 * (4 + ProtocolLimits.maxRecordBytes)) {
        self.queue = queue
        sendQueue = BoundedUnitQueue(maxUnits: maxFrames, maxBytes: maxBytes)
    }

    deinit { readBuffer.deallocate() }

    /// Holds `channel` (CoreBluetooth closes a channel whose object is released). Called by the connector with the
    /// channel `peripheral(_:didOpen:error:)` delivered; the streams open in `start`.
    func attach(_ channel: CBL2CAPChannel) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.channel = channel
    }

    /// Starts the streams on the Bluetooth queue: `onRecord` for each LS1 record, `onClosed` once.
    func start(onRecord: @escaping ([UInt8]) -> Void, onClosed: @escaping (String?) -> Void) {
        dispatchPrecondition(condition: .onQueue(queue))
        self.onRecord = onRecord
        self.onClosed = onClosed
        guard !finished, let channel else { return finish("no channel") }
        for s in [channel.inputStream as Stream, channel.outputStream as Stream] {
            s.delegate = self
        }
        CFReadStreamSetDispatchQueue(channel.inputStream as CFReadStream, queue)
        CFWriteStreamSetDispatchQueue(channel.outputStream as CFWriteStream, queue)
        channel.inputStream.open()
        channel.outputStream.open()
    }

    /// Diagnostics: CoreBluetooth does not show the LE CoC MTU; the PSM only.
    func describe() -> String? { channel.map { "psm=\($0.psm)" } }

    /// Frames waiting in the send queue plus the one partly written (FRAMING.md 7.7); on the Bluetooth queue.
    var pendingSends: Int { sendQueue.count + (writing == nil ? 0 : 1) }

    /// The channel handshake finished: LS1 accepts records up to max_record_bytes from now on (both directions).
    func handshakeFinished() { deframer.handshakeFinished() }

    /// Queues one record as an LS1 frame. False (and the channel closes) when it is too long or the queue is full.
    @discardableResult
    func send(_ record: [UInt8]) -> Bool {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !finished else { return false }
        do {
            try sendQueue.offer(try StreamFraming.encode(record, limit: deframer.limit))
        } catch {
            finish("send refused: \(error)")
            return false
        }
        pump()
        return true
    }

    /// Closes both streams; no callback follows.
    func close() {
        dispatchPrecondition(condition: .onQueue(queue))
        finished = true
        teardown()
    }

    func stream(_ s: Stream, handle event: Stream.Event) {
        guard !finished, let channel else { return }
        switch event {
        case .hasBytesAvailable where s === channel.inputStream: read(channel.inputStream)
        case .hasSpaceAvailable where s === channel.outputStream: pump()
        case .endEncountered: finish(deframer.end().map { "stream ended: \($0.rawValue)" })
        case .errorOccurred: finish("stream error: \(s.streamError.map { "\($0)" } ?? "unknown")")
        default: break
        }
    }

    private func read(_ input: InputStream) {
        while !finished && input.hasBytesAvailable {
            let n = input.read(readBuffer, maxLength: 4096)
            if n < 0 { return finish("read failed") }
            if n == 0 { return finish(deframer.end().map { "stream ended: \($0.rawValue)" }) }
            let chunk = Array(UnsafeBufferPointer(start: readBuffer, count: n))
            if let e = deframer.feed(chunk, onRecord: { [weak self] in self?.onRecord?($0) }) {
                return finish("LS1 \(e.rawValue)")
            }
        }
    }

    /// Writes queued frames while the output stream has space; a partial write resumes at the first unwritten byte.
    private func pump() {
        guard let out = channel?.outputStream, !finished else { return }
        while out.hasSpaceAvailable {
            if writing == nil {
                guard let next = sendQueue.poll() else { return }
                writing = next
                written = 0
            }
            guard let frame = writing else { return }
            let n = frame.withUnsafeBufferPointer { b in
                out.write(b.baseAddress! + written, maxLength: frame.count - written)
            }
            if n < 0 { return finish("write failed") }
            if n == 0 { return }
            written += n
            if written == frame.count { writing = nil }
        }
    }

    private func finish(_ reason: String?) {
        guard !finished else { return }
        finished = true
        teardown()
        onClosed?(reason)
    }

    private func teardown() {
        deframer.close()
        sendQueue.clear()
        writing = nil
        if let c = channel {
            c.inputStream.delegate = nil
            c.outputStream.delegate = nil
            c.inputStream.close()
            c.outputStream.close()
        }
        channel = nil
    }
}
