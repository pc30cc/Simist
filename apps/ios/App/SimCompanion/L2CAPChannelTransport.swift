import CoreBluetooth
import Foundation
import SimCompanionProtocol
import SimCompanionSecure

// The companion's side of an L2CAP CoC channel (ADR-0008 PROPOSED; LINK.md 5.3 and 6). NOT WIRED: nothing in the app
// creates it yet, and it has never run on a phone. It cannot be compiled on Linux; the coordinator compiles it on the
// Mac. It moves bytes only: LS1 framing (StreamDeframer / StreamFraming), no cryptography; the channel's Noise session
// is ChannelAuthenticator's (SimCompanionProtocol) over `PinnedChannelKeyring` below.
//
// Wiring (coordinator): the peripheral's delegate (BLECentralTransport) forwards
// `peripheral(_:didOpen:error:)` to `channelOpened(_:error:)`; the offer comes from `L2capOfferCheck.take`.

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
final class L2CAPChannelTransport: NSObject, StreamDelegate {
    enum Event {
        /// The channel is open; the channel handshake can start.
        case opened
        /// One LS1 record (a handshake message before `handshakeFinished()`, then one sealed record).
        case record([UInt8])
        /// The channel ended: `nil` for a clean end of the stream, else why. Sent once.
        case closed(String?)
    }

    private let queue: DispatchQueue
    private let deframer = StreamDeframer()
    private var sendQueue: BoundedUnitQueue
    private var channel: CBL2CAPChannel?
    /// The frame being written and how much of it the output stream took (partial writes resume here).
    private var writing: [UInt8]?
    private var written = 0
    private var finished = false
    private let readBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    var onEvent: ((Event) -> Void)?

    /// `queue` must be the queue the CBCentralManager delivers on. The send queue holds at most `maxFrames` frames and
    /// `maxBytes` bytes; beyond that `send` fails and the channel closes (bounded, never buffers without limit).
    init(queue: DispatchQueue, maxFrames: Int = 8, maxBytes: Int = 2 * (4 + ProtocolLimits.maxRecordBytes)) {
        self.queue = queue
        sendQueue = BoundedUnitQueue(maxUnits: maxFrames, maxBytes: maxBytes)
    }

    deinit { readBuffer.deallocate() }

    /// Opens the channel of an offer taken from `L2capOfferCheck` on the peripheral of the authenticated control link.
    func open(on peripheral: CBPeripheral, offer: ReceivedOffer) {
        dispatchPrecondition(condition: .onQueue(queue))
        peripheral.openL2CAPChannel(CBL2CAPPSM(offer.psm))
    }

    /// Forwarded from `peripheral(_:didOpen:error:)`.
    func channelOpened(_ channel: CBL2CAPChannel?, error: Error?) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !finished else { return }
        guard let channel, error == nil else { return finish("open failed: \(error.map { "\($0)" } ?? "no channel")") }
        self.channel = channel
        for s in [channel.inputStream as Stream, channel.outputStream as Stream] {
            s.delegate = self
        }
        CFReadStreamSetDispatchQueue(channel.inputStream as CFReadStream, queue)
        CFWriteStreamSetDispatchQueue(channel.outputStream as CFWriteStream, queue)
        channel.inputStream.open()
        channel.outputStream.open()
        onEvent?(.opened)
    }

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

    /// Closes both streams; no event follows.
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
            if let e = deframer.feed(chunk, onRecord: { [weak self] in self?.onEvent?(.record($0)) }) {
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
        onEvent?(.closed(reason))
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
