import Foundation

// L2CAP channel managers (ADR-0008 PROPOSED; LINK.md 5.3; WS-W). Pure and host-tested: the clock, the random source,
// the platform's channel streams, the control sender and the channel keyring are injected. Every call and every
// callback runs on one serialized context (the iPhone's main queue, the gateway's link Handler thread); the platform
// adapters deliver their callbacks there. Mirrors L2capChannels.kt.
//
// Gateway: offer (a listener is open only while its offer lives), accept, channel KK as responder, bind check,
// records of the channel's purpose, release, expiry, end with the control session.
// Companion: offer check, open, channel KK as initiator with the pinned keys, bind, records, release.
// A channel failure never ends the control session: the managers only send l2cap_offer / l2cap_release on control.
// The private key is read by the keyring once per channel handshake (D19 item 4) and never kept here.

/// One L2CAP CoC channel's LS1 record stream, from the platform adapter (iOS `L2CAPChannelTransport`, Android
/// `L2capStreamChannel`). Calls and callbacks run on the manager's context.
public protocol ChannelStream: AnyObject {
    /// Starts delivering: `onRecord` for each LS1 record, `onClosed` once (nil: clean end of the stream; else why).
    func start(onRecord: @escaping ([UInt8]) -> Void, onClosed: @escaping (String?) -> Void)
    /// The channel handshake finished: LS1 accepts records up to max_record_bytes from now on.
    func handshakeFinished()
    /// Queues one record as an LS1 frame; false when refused (the stream then closes and reports `onClosed`).
    func send(_ record: [UInt8]) -> Bool
    /// Closes the stream; no callback follows.
    func close()
    /// Diagnostics only (e.g. the LE CoC MTU when the platform shows it); never key material.
    func describe() -> String?
    /// Frames queued in the stream and not yet fully written, the one being written included (FRAMING.md 7.7: a media
    /// sender waits while this is high instead of overflowing the stream). Bytes the platform already took are not
    /// counted.
    var pendingSends: Int { get }
}

public extension ChannelStream {
    func describe() -> String? { nil }
    var pendingSends: Int { 0 }
}

/// Sends one envelope body on the GATT control session (`LinkDriver.send(.control, fill)`); false when not READY.
public typealias ControlSender = ((inout SCv1_Envelope) -> Void) -> Bool

/// Why a channel ended, reported once through `ChannelHandler.channelClosed`.
public struct ChannelEnd: CustomStringConvertible, Sendable {
    public let reason: SCv1_L2capReleaseReason
    public let byPeer: Bool
    public let detail: String

    public var reasonName: String { releaseReasonName(reason) }
    public var description: String { "\(reasonName)\(byPeer ? " by peer" : "") (\(detail))" }
}

func releaseReasonName(_ r: SCv1_L2capReleaseReason) -> String {
    switch r {
    case .unspecified: return "UNSPECIFIED"
    case .notNeeded: return "NOT_NEEDED"
    case .expired: return "EXPIRED"
    case .openFailed: return "OPEN_FAILED"
    case .bindRefused: return "BIND_REFUSED"
    case .sessionEnded: return "SESSION_ENDED"
    case .UNRECOGNIZED(let n): return "UNRECOGNIZED(\(n))"
    }
}

/// The API other workstreams use (WS-A's media pump, later bulk sync): one channel of one purpose.
public protocol L2capChannel: AnyObject {
    var purpose: ChannelPurpose { get }
    var offerId: [UInt8] { get }
    /// True once the bind succeeded (gateway) or was sent (companion); `send` works only then.
    var bound: Bool { get }
    /// Seals `record` with the channel's own cipher state and queues it. False when the channel is not bound, the
    /// record cannot be sealed (larger than a Noise message) or the stream refused it (then the channel closes).
    @discardableResult func send(_ record: [UInt8]) -> Bool
    /// Ends the channel: `l2cap_release{NOT_NEEDED}` on control, then the stream closes. Idempotent.
    func release()
    /// The stream's `pendingSends` while the channel is bound, else 0 (FRAMING.md 7.7).
    var sendBacklog: Int { get }
}

public extension L2capChannel {
    var sendBacklog: Int { 0 }
}

/// Callbacks of one channel, on the manager's context.
public protocol ChannelHandler: AnyObject {
    func channelBound(_ channel: L2capChannel)
    func channelRecord(_ channel: L2capChannel, _ record: [UInt8])
    func channelClosed(_ channel: L2capChannel, _ end: ChannelEnd)
}

public extension ChannelHandler {
    func channelBound(_ channel: L2capChannel) {}
}

private func hexKey(_ id: [UInt8]) -> String { id.map { String(format: "%02x", $0) }.joined() }

/// First 4 bytes of an offer id, for log lines (an offer id is not a key).
func shortId(_ id: [UInt8]) -> String { hexKey(Array(id.prefix(4))) }

private func releaseBody(_ offerId: [UInt8], _ reason: SCv1_L2capReleaseReason) -> (inout SCv1_Envelope) -> Void {
    { e in
        var r = SCv1_L2capRelease()
        r.offerID = Data(offerId)
        r.reason = reason
        e.l2CapRelease = r
    }
}

/// The channel keyring over the control session's keyring: a channel handshake is the keyring's RECONNECT, i.e.
/// Noise KK with the pinned peer, over the channel prologue (LINK.md 5.3). Both apps' keyrings read the static private
/// key for each such handshake and zero their copy once the handshake object exists (D19 item 4); a RECONNECT has no
/// pairing-window side effect, and nothing here reports a channel failure to the keyring, so a failed channel is never
/// counted against a pairing window and never changes a pin. Nil (no pin, key unreadable) refuses the channel.
public final class ControlChannelKeyring: ChannelKeyring {
    private let control: NoiseKeyring
    public init(_ control: NoiseKeyring) { self.control = control }
    public func newChannelHandshake(initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        try control.newHandshake(mode: .reconnect, initiator: initiator, prologue: prologue)
    }
}

/// The bind envelope: EV1 with the control session's id, on the purpose's LF1 channel, sequence 1 of the channel.
enum ChannelEnvelopes {
    static func bind(sessionId: [UInt8], minor: Int, purpose: ChannelPurpose, bindOfferId: [UInt8], messageId: [UInt8],
                     sentMs: Int64) -> [UInt8]? {
        var e = SCv1_Envelope()
        e.protocolMajor = UInt32(ProtocolVersion.major)
        e.protocolMinor = UInt32(max(0, minor))
        e.messageID = Data(messageId)
        e.sessionID = Data(sessionId)
        e.direction = .companionToGateway
        e.channel = SCv1_Channel(rawValue: Int(purpose.channel.rawValue)) ?? .unspecified
        e.sequence = 1
        e.sentSessionMs = UInt64(max(0, sentMs))
        var b = SCv1_L2capBind()
        b.offerID = Data(bindOfferId)
        b.purpose = SCv1_L2capPurpose(rawValue: Int(purpose.rawValue)) ?? .unspecified
        e.l2CapBind = b
        return try? e.serializedBytes() as [UInt8]
    }
}

private func closeQuietly(_ s: SecureSession?) { s?.close() }

// MARK: - Gateway

/// The gateway's LE CoC listeners (Android `listenUsingInsecureL2capChannel`).
public protocol L2capServerPort: AnyObject {
    /// Opens one listener; the manager closes it when its offer is used, expires, is released or the session ends.
    func listen() -> Result<L2capServer, L2capPortError>
}

public struct L2capPortError: Error, Equatable, Sendable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// One listener with its stack-assigned PSM.
public protocol L2capServer: AnyObject {
    var psm: Int { get }
    /// Waits for one connection for at most `timeoutMs`; the server socket closes after that accept, whatever happened.
    /// Exactly one callback runs, on the manager's context, unless `close` was called first.
    func acceptOne(timeoutMs: Int64, onAccepted: @escaping (ChannelStream) -> Void, onFailed: @escaping (String) -> Void)
    func close()
}

public final class L2capGatewayChannels {
    public enum OpenResult {
        case offered(L2capChannel)
        case failed(String)
    }

    fileprivate enum State { case offered, handshake, awaitBind, bound, closed }

    fileprivate let clock: LinkClock
    fileprivate let keyring: ChannelKeyring
    private let servers: L2capServerPort
    fileprivate let control: ControlSender
    fileprivate let log: (String) -> Void
    fileprivate let book: L2capOfferBook
    fileprivate var sessionId: [UInt8]?
    private var minor = 0
    fileprivate var channels: [String: GatewayChannel] = [:]
    private var expiryTimer: LinkTimer?

    public init(clock: LinkClock, random: @escaping (Int) -> [UInt8], keyring: ChannelKeyring, servers: L2capServerPort,
                control: @escaping ControlSender, log: @escaping (String) -> Void = { _ in }) {
        self.clock = clock
        self.keyring = keyring
        self.servers = servers
        self.control = control
        self.log = log
        book = L2capOfferBook(now: { [unowned clock] in clock.nowMs() }, random: random)
    }

    /// A control session is running (between `startSession` and `endSession`).
    public var active: Bool { sessionId != nil }
    /// Listeners still open (each belongs to a live offer).
    public var openListeners: Int { channels.values.filter { $0.server != nil }.count }
    /// Channels not yet closed (offered, handshaking, waiting for the bind, bound).
    public var liveChannels: Int { channels.count }
    /// A bound channel exists: "in use" for session renewal (LINK.md 5.3). The gateway's driver does not renew.
    public func inUse() -> Bool { book.inUse() }

    /// The control session is READY with `controlSessionId` and the agreed protocol minor.
    public func startSession(controlSessionId: [UInt8], agreedMinor: Int) {
        precondition(controlSessionId.count == ProtocolLimits.sessionIdBytes, "control session id must be 16 bytes")
        if sessionId != nil { endSession() }
        sessionId = controlSessionId
        minor = agreedMinor
        book.startSession()
    }

    /// The control session ended: every listener and channel closes (SESSION_ENDED, no release: control is gone).
    public func endSession() {
        guard sessionId != nil else { return }
        expiryTimer?.cancel()
        expiryTimer = nil
        let all = Array(channels.values)
        for c in all { c.finish(ChannelEnd(reason: .sessionEnded, byPeer: false, detail: "control session ended"), sendRelease: false) }
        _ = book.endSession()
        channels.removeAll()
        sessionId = nil
    }

    /// Offers a channel of `purpose` valid for `validForMs`: opens one listener, records the offer and sends
    /// `l2cap_offer` on control. `handler` hears the bind, the records and the end.
    public func open(purpose: ChannelPurpose, validForMs: Int, handler: ChannelHandler) -> OpenResult {
        guard sessionId != nil else { return .failed("no control session") }
        guard minor >= CatalogueLimits.protocolMinor else { return .failed("agreed minor \(minor) has no l2cap_offer") }
        let server: L2capServer
        switch servers.listen() {
        case .success(let s): server = s
        case .failure(let e): return .failed("listen failed: \(e.reason)")
        }
        let offer: ChannelOffer
        switch book.open(purpose: Int(purpose.rawValue), psm: server.psm, validForMs: validForMs) {
        case .success(let o): offer = o
        case .failure(let r):
            server.close()
            return .failed("offer refused: \(r.rawValue)")
        }
        let c = GatewayChannel(owner: self, offer: offer, handler: handler, server: server)
        channels[hexKey(offer.offerId)] = c
        server.acceptOne(timeoutMs: Int64(validForMs),
                         onAccepted: { [weak c] s in if let c { c.accepted(s) } else { s.close() } },
                         onFailed: { [weak c] why in c?.listenerEnded(why) })
        let sent = control { e in
            var o = SCv1_L2capOffer()
            o.offerID = Data(offer.offerId)
            o.psm = UInt32(offer.psm)
            o.purpose = SCv1_L2capPurpose(rawValue: Int(purpose.rawValue)) ?? .unspecified
            o.validForMs = UInt32(validForMs)
            e.l2CapOffer = o
        }
        guard sent else {
            c.drop()
            return .failed("l2cap_offer not sent: control not ready")
        }
        log("L2CAP offer sent purpose=\(purpose.name.uppercased()) psm=\(offer.psm) valid_ms=\(validForMs) offer=\(shortId(offer.offerId))")
        armExpiry()
        return .offered(c)
    }

    /// `l2cap_*` bodies received on control; true when consumed here.
    @discardableResult
    public func receive(_ e: SCv1_Envelope) -> Bool {
        switch e.body {
        case .l2CapRelease(let r)?:
            let id = [UInt8](r.offerID)
            if let c = channels[hexKey(id)] {
                c.finish(ChannelEnd(reason: r.reason, byPeer: true, detail: "l2cap_release from the companion"), sendRelease: false)
            } else {
                log("L2CAP release from the companion for no live channel (offer=\(shortId(id)), \(releaseReasonName(r.reason))): ignored")
            }
        case .l2CapBind?: log("L2CAP bind on control ignored: a bind is the first record on its channel")
        case .l2CapOffer?: log("L2CAP offer from the companion ignored")
        default: return false
        }
        return true
    }

    fileprivate func armExpiry() {
        expiryTimer?.cancel()
        expiryTimer = nil
        guard let next = book.nextExpiry() else { return }
        expiryTimer = clock.schedule(afterMs: max(0, next - clock.nowMs())) { [weak self] in self?.onExpiry() }
    }

    private func onExpiry() {
        expiryTimer = nil
        guard sessionId != nil else { return }
        for o in book.expire() {
            channels[hexKey(o.offerId)]?.finish(
                ChannelEnd(reason: .expired, byPeer: false, detail: "offer expired before the bind"), sendRelease: true)
        }
        armExpiry()
    }
}

final class GatewayChannel: L2capChannel {
    private weak var owner: L2capGatewayChannels?
    private let offer: ChannelOffer
    private let handler: ChannelHandler
    fileprivate var server: L2capServer?
    private var state = L2capGatewayChannels.State.offered
    private var stream: ChannelStream?
    private var handshake: ChannelHandshake?
    private var session: SecureSession?
    private var receiver: EnvelopeReceiver?

    fileprivate init(owner: L2capGatewayChannels, offer: ChannelOffer, handler: ChannelHandler, server: L2capServer) {
        self.owner = owner
        self.offer = offer
        self.handler = handler
        self.server = server
    }

    var purpose: ChannelPurpose { offer.purpose }
    var offerId: [UInt8] { offer.offerId }
    var bound: Bool { state == .bound }
    var sendBacklog: Int { state == .bound ? stream?.pendingSends ?? 0 : 0 }
    private var key: String { hexKey(offer.offerId) }

    fileprivate func accepted(_ s: ChannelStream) {
        guard state == .offered, let owner, let sid = owner.sessionId else { return s.close() }
        server = nil // the adapter closed the server socket after its one accept
        stream = s
        state = .handshake
        owner.log("L2CAP channel accepted purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId))\(s.describe().map { " \($0)" } ?? "")")
        s.start(onRecord: { [weak self] r in self?.streamRecord(r) }, onClosed: { [weak self] why in self?.streamClosed(why) })
        let h = ChannelAuthenticator(keyring: owner.keyring).start(
            initiator: false, controlSessionId: sid, offerId: offer.offerId, purpose: Int(purpose.rawValue),
            send: { [weak s] m in _ = s?.send(m) }, done: { [weak self] r in self?.handshakeDone(r) })
        if state == .handshake { handshake = h } else { h.cancel() }
    }

    fileprivate func listenerEnded(_ why: String) {
        guard state == .offered, let owner else { return }
        server = nil
        let expired = offerExpired(now: owner.clock.nowMs(), start: offer.openedAt, validForMs: offer.validForMs)
        finish(ChannelEnd(reason: expired ? .expired : .openFailed, byPeer: false,
                          detail: "listener ended without a channel: \(why)"), sendRelease: true)
    }

    private func handshakeDone(_ r: ChannelHandshakeResult) {
        handshake = nil
        guard state == .handshake else {
            if case .success(let s) = r { s.close() }
            return
        }
        switch r {
        case .success(let s):
            guard let owner, let sid = owner.sessionId, let rx = try? EnvelopeReceiver(localRole: .androidGateway, sessionID: sid) else {
                return s.close()
            }
            session = s
            stream?.handshakeFinished()
            receiver = rx
            state = .awaitBind
            owner.log("L2CAP channel handshake done purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId))")
        case .failure(let why):
            fail(.openFailed, "channel handshake failed: \(why)")
        }
    }

    private func streamRecord(_ r: [UInt8]) {
        switch state {
        case .handshake: handshake?.onRecord(r)
        case .awaitBind: bindRecord(r)
        case .bound:
            guard let plain = session?.open(r) else { return fail(.openFailed, "record failed authentication") }
            handler.channelRecord(self, plain)
        case .offered, .closed: break
        }
    }

    private func bindRecord(_ r: [UInt8]) {
        guard let owner else { return }
        guard let plain = session?.open(r) else { return refuseBind("first record failed authentication") }
        guard var rx = receiver else { return refuseBind("no receiver") }
        let verdict = rx.accept(arrivalChannel: Int(purpose.channel.rawValue), payload: plain)
        receiver = rx
        let e: SCv1_Envelope
        switch verdict {
        case .accepted(let env): e = env
        case .rejectedMessage(let reason, let field, _): return refuseBind("first record rejected: EV1 \(reason.rawValue) \(field)")
        case .rejectedFatal(let reason): return refuseBind("first record rejected: EV1 \(reason.rawValue)")
        }
        guard case .l2CapBind(let b)? = e.body else {
            return refuseBind("first record is \(e.body.map { String(describing: $0).prefix(24) } ?? "empty"), not l2cap_bind")
        }
        switch owner.book.bind(channelOfferId: offer.offerId, offerId: [UInt8](b.offerID), purpose: b.purpose.rawValue) {
        case .success:
            state = .bound
            owner.log("L2CAP channel bound purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId))")
            owner.armExpiry()
            handler.channelBound(self)
        case .failure(let refusal):
            finish(ChannelEnd(reason: refusal.releaseReason, byPeer: false, detail: "bind refused: \(refusal.rawValue)"),
                   sendRelease: true)
        }
    }

    /// A first record that is not a valid bind uses the offer up (single use) and refuses the channel.
    private func refuseBind(_ detail: String) { fail(.bindRefused, detail) }

    private func streamClosed(_ why: String?) {
        guard state != .closed else { return }
        stream = nil
        fail(.openFailed, "stream ended without l2cap_release: \(why ?? "clean end")")
    }

    private func fail(_ reason: SCv1_L2capReleaseReason, _ detail: String) {
        finish(ChannelEnd(reason: reason, byPeer: false, detail: detail), sendRelease: true)
    }

    @discardableResult
    func send(_ record: [UInt8]) -> Bool {
        guard state == .bound, let sealed = session?.seal(record) else { return false }
        guard stream?.send(sealed) == true else {
            fail(.openFailed, "send refused by the stream")
            return false
        }
        return true
    }

    func release() {
        guard state != .closed else { return }
        finish(ChannelEnd(reason: .notNeeded, byPeer: false, detail: "released"), sendRelease: true)
    }

    /// Cleanup of an offer that was never sent (no callback: `open` reports the failure).
    fileprivate func drop() {
        state = .closed
        owner?.channels[key] = nil
        server?.close()
        server = nil
        owner?.book.release(offerId: offer.offerId)
    }

    fileprivate func finish(_ end: ChannelEnd, sendRelease: Bool) {
        guard state != .closed else { return }
        state = .closed
        let live = owner?.sessionId != nil
        owner?.channels[key] = nil
        handshake?.cancel()
        handshake = nil
        server?.close()
        server = nil
        if live { owner?.book.release(offerId: offer.offerId) }
        if sendRelease && live { _ = owner?.control(releaseBody(offer.offerId, end.reason)) }
        stream?.close()
        stream = nil
        closeQuietly(session)
        session = nil
        receiver = nil
        owner?.log("L2CAP channel closed purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId)) \(end)\(sendRelease && live ? " (l2cap_release sent)" : "")")
        handler.channelClosed(self, end)
    }
}

// MARK: - Companion

/// The companion's way to open an L2CAP channel on the control link's peripheral (`CBPeripheral.openL2CAPChannel`).
public protocol L2capConnectPort: AnyObject {
    /// Opens a channel to `psm`; `done` runs once on the manager's context with the stream, or nil and why. After
    /// `cancel` on the attempt a channel that opens anyway is closed by the port and `done` does not run.
    func connect(psm: Int, done: @escaping (ChannelStream?, String?) -> Void) -> ConnectAttempt
}

public protocol ConnectAttempt: AnyObject {
    func cancel()
}

public final class L2capCompanionChannels {
    fileprivate enum State { case connecting, handshake, bound, closed }

    fileprivate let clock: LinkClock
    fileprivate let random: (Int) -> [UInt8]
    fileprivate let keyring: ChannelKeyring
    fileprivate let connector: L2capConnectPort
    fileprivate let control: ControlSender
    fileprivate let log: (String) -> Void
    fileprivate let check: L2capOfferCheck
    private var acceptors: [ChannelPurpose: (ReceivedOffer) -> ChannelHandler?] = [:]
    fileprivate var sessionId: [UInt8]?
    fileprivate var minor = 0
    fileprivate var sessionStartMs: Int64 = 0
    fileprivate var channels: [String: CompanionChannel] = [:]
    fileprivate var testPrologueOfferId: [UInt8]?

    /// The app is in front. While false no channel is opened or kept (ADR-0008 decision 7: no keepalive), except a kept
    /// MEDIA channel (`keepInBackground`).
    public private(set) var foreground = true
    /// Purposes whose channel is kept, and whose offer is accepted, while the app is in the background: MEDIA at most.
    private var keptInBackgroundPurposes: Set<ChannelPurpose> = []

    public init(clock: LinkClock, random: @escaping (Int) -> [UInt8], keyring: ChannelKeyring, connector: L2capConnectPort,
                control: @escaping ControlSender, log: @escaping (String) -> Void = { _ in }) {
        self.clock = clock
        self.random = random
        self.keyring = keyring
        self.connector = connector
        self.control = control
        self.log = log
        check = L2capOfferCheck(now: { [unowned clock] in clock.nowMs() })
    }

    public var liveChannels: Int { channels.count }
    /// A channel from a taken offer is open (LINK.md 5.3): the companion's renewal policy defers while true.
    public func inUse() -> Bool { check.inUse() }

    /// Accept offers of `purpose`: `acceptor` returns the handler of the new channel, or nil to decline
    /// (`l2cap_release{NOT_NEEDED}`). Without an acceptor every offer of the purpose is declined.
    public func setAcceptor(_ purpose: ChannelPurpose, _ acceptor: ((ReceivedOffer) -> ChannelHandler?)?) {
        acceptors[purpose] = acceptor
    }

    /// The app went to the background (false) or came to the front (true). Going back releases every channel except a
    /// channel of a purpose kept by `keepInBackground`.
    public func setForeground(_ inFront: Bool) {
        foreground = inFront
        guard !inFront else { return }
        for c in Array(channels.values) where !keptInBackgroundPurposes.contains(c.purpose) {
            c.finish(ChannelEnd(reason: .notNeeded, byPeer: false, detail: "app in the background"), sendRelease: true)
        }
    }

    /// ADR-0008 decision 7, amendment of 2026-12-04: while `keep` is true the channel of `purpose` is kept, and an offer
    /// of it accepted, while the app is in the background. Only `.media` can be kept (false for any other purpose, which
    /// changes nothing): the iPhone app sets it while a CallKit call is up, so the call's audio survives a locked screen,
    /// and clears it when the call ends. Clearing it in the background releases that channel at once.
    @discardableResult
    public func keepInBackground(_ purpose: ChannelPurpose, _ keep: Bool) -> Bool {
        guard purpose == .media else { return false }
        if keep {
            keptInBackgroundPurposes.insert(purpose)
            return true
        }
        keptInBackgroundPurposes.remove(purpose)
        if !foreground {
            for c in Array(channels.values) where c.purpose == purpose {
                c.finish(ChannelEnd(reason: .notNeeded, byPeer: false, detail: "app in the background"), sendRelease: true)
            }
        }
        return true
    }

    /// Whether a channel of `purpose` is kept in the background now (`keepInBackground`).
    public func keptInBackground(_ purpose: ChannelPurpose) -> Bool { keptInBackgroundPurposes.contains(purpose) }

    /// Debug probe only (lk1-l2cap-run.sh, "stale offer"): the next channel handshake and bind name `offerId` instead
    /// of the offer taken, so the gateway must refuse the channel at message 1. Never used outside the debug probe.
    public func useOfferIdOnceForTest(_ offerId: [UInt8]) { testPrologueOfferId = offerId }

    public func startSession(controlSessionId: [UInt8], agreedMinor: Int) {
        precondition(controlSessionId.count == ProtocolLimits.sessionIdBytes, "control session id must be 16 bytes")
        if sessionId != nil { endSession() }
        sessionId = controlSessionId
        minor = agreedMinor
        sessionStartMs = clock.nowMs()
        check.startSession()
    }

    public func endSession() {
        guard sessionId != nil else { return }
        for c in Array(channels.values) {
            c.finish(ChannelEnd(reason: .sessionEnded, byPeer: false, detail: "control session ended"), sendRelease: false)
        }
        channels.removeAll()
        check.endSession()
        sessionId = nil
    }

    /// `l2cap_*` bodies received on control; true when consumed here.
    @discardableResult
    public func receive(_ e: SCv1_Envelope) -> Bool {
        switch e.body {
        case .l2CapOffer(let o)?: onOffer(o)
        case .l2CapRelease(let r)?:
            let id = [UInt8](r.offerID)
            if let c = channels[hexKey(id)] {
                c.finish(ChannelEnd(reason: r.reason, byPeer: true, detail: "l2cap_release from the gateway"), sendRelease: false)
            } else if check.release(offerId: id) {
                log("L2CAP offer=\(shortId(id)) released by the gateway before use (\(releaseReasonName(r.reason)))")
            } else {
                log("L2CAP release from the gateway for no live channel (offer=\(shortId(id)), \(releaseReasonName(r.reason))): ignored")
            }
        case .l2CapBind?: log("L2CAP bind from the gateway ignored")
        default: return false
        }
        return true
    }

    private func onOffer(_ o: SCv1_L2capOffer) {
        let id = [UInt8](o.offerID)
        let offer: ReceivedOffer
        switch check.receive(offerId: id, psm: Int(o.psm), purpose: o.purpose.rawValue, validForMs: Int(o.validForMs)) {
        case .success(let r): offer = r
        case .failure(let rejection): return log("L2CAP offer rejected: \(rejection.rawValue)")
        }
        log("L2CAP offer received purpose=\(offer.purpose.name.uppercased()) psm=\(offer.psm) valid_ms=\(offer.validForMs) offer=\(shortId(id))")
        var declined: String?
        if !foreground && !keptInBackgroundPurposes.contains(offer.purpose) {
            declined = "app in the background"
        } else if channels.values.contains(where: { $0.purpose == offer.purpose }) {
            declined = "a channel of this purpose is open"
        } else if acceptors[offer.purpose] == nil {
            declined = "no user of this purpose"
        }
        let handler = declined == nil ? acceptors[offer.purpose]?(offer) : nil
        guard let handler else {
            check.release(offerId: id)
            _ = control(releaseBody(id, .notNeeded))
            return log("L2CAP offer=\(shortId(id)) declined: \(declined ?? "the user declined") (l2cap_release NOT_NEEDED sent)")
        }
        switch check.take(offerId: id) {
        case .success(let taken):
            let c = CompanionChannel(owner: self, offer: taken, handler: handler)
            channels[hexKey(id)] = c
            c.connect()
        case .failure(let refusal):
            log("L2CAP offer=\(shortId(id)) not used: \(refusal.rawValue)")
        }
    }
}

final class CompanionChannel: L2capChannel {
    private weak var owner: L2capCompanionChannels?
    private let offer: ReceivedOffer
    private let handler: ChannelHandler
    private var state = L2capCompanionChannels.State.connecting
    private var attempt: ConnectAttempt?
    private var deadline: LinkTimer?
    private var stream: ChannelStream?
    private var handshake: ChannelHandshake?
    private var session: SecureSession?

    fileprivate init(owner: L2capCompanionChannels, offer: ReceivedOffer, handler: ChannelHandler) {
        self.owner = owner
        self.offer = offer
        self.handler = handler
    }

    var purpose: ChannelPurpose { offer.purpose }
    var offerId: [UInt8] { offer.offerId }
    var bound: Bool { state == .bound }
    var sendBacklog: Int { state == .bound ? stream?.pendingSends ?? 0 : 0 }
    private var key: String { hexKey(offer.offerId) }

    fileprivate func connect() {
        guard let owner else { return }
        // Connect, handshake and bind before the offer dies on this side's clock.
        deadline = owner.clock.schedule(afterMs: max(0, offer.deadline - owner.clock.nowMs())) { [weak self] in
            guard let self else { return }
            self.deadline = nil
            if self.state != .bound { self.fail(.expired, "offer expired before the bind") }
        }
        owner.log("L2CAP opening channel purpose=\(purpose.name.uppercased()) psm=\(offer.psm) offer=\(shortId(offerId))")
        let a = owner.connector.connect(psm: offer.psm) { [weak self] s, why in
            if let self { self.opened(s, why) } else { s?.close() }
        }
        if state == .connecting { attempt = a } else { a.cancel() }
    }

    private func opened(_ s: ChannelStream?, _ why: String?) {
        attempt = nil
        guard state == .connecting else { s?.close(); return }
        guard let s else { return fail(.openFailed, "open failed: \(why ?? "no channel")") }
        guard let owner, let sid = owner.sessionId else { return s.close() }
        stream = s
        state = .handshake
        owner.log("L2CAP channel open purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId))\(s.describe().map { " \($0)" } ?? "")")
        s.start(onRecord: { [weak self] r in self?.streamRecord(r) }, onClosed: { [weak self] w in self?.streamClosed(w) })
        let named = owner.testPrologueOfferId
        owner.testPrologueOfferId = nil
        if let named { owner.log("L2CAP debug probe: this handshake names offer=\(shortId(named)) (stale), not the offer taken") }
        let bindId = named ?? offer.offerId
        let h = ChannelAuthenticator(keyring: owner.keyring).start(
            initiator: true, controlSessionId: sid, offerId: bindId, purpose: Int(purpose.rawValue),
            send: { [weak s] m in _ = s?.send(m) }, done: { [weak self] r in self?.handshakeDone(r, bindId) })
        if state == .handshake { handshake = h } else { h.cancel() }
    }

    private func handshakeDone(_ r: ChannelHandshakeResult, _ bindOfferId: [UInt8]) {
        handshake = nil
        guard state == .handshake else {
            if case .success(let s) = r { s.close() }
            return
        }
        switch r {
        case .failure(let why):
            fail(.openFailed, "channel handshake failed: \(why)")
        case .success(let s):
            guard let owner, let sid = owner.sessionId, let st = stream else { return s.close() }
            session = s
            st.handshakeFinished()
            guard let bind = ChannelEnvelopes.bind(
                sessionId: sid, minor: owner.minor, purpose: purpose, bindOfferId: bindOfferId,
                messageId: owner.random(ProtocolLimits.messageIdBytes), sentMs: owner.clock.nowMs() - owner.sessionStartMs),
                let sealed = s.seal(bind), st.send(sealed) else {
                return fail(.openFailed, "bind not sent")
            }
            state = .bound
            deadline?.cancel()
            deadline = nil
            owner.log("L2CAP channel handshake done, bind sent purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId))")
            handler.channelBound(self)
        }
    }

    private func streamRecord(_ r: [UInt8]) {
        switch state {
        case .handshake: handshake?.onRecord(r)
        case .bound:
            guard let plain = session?.open(r) else { return fail(.openFailed, "record failed authentication") }
            handler.channelRecord(self, plain)
        case .connecting, .closed: break
        }
    }

    private func streamClosed(_ why: String?) {
        guard state != .closed else { return }
        stream = nil
        fail(.openFailed, "stream ended without l2cap_release: \(why ?? "clean end")")
    }

    private func fail(_ reason: SCv1_L2capReleaseReason, _ detail: String) {
        finish(ChannelEnd(reason: reason, byPeer: false, detail: detail), sendRelease: true)
    }

    @discardableResult
    func send(_ record: [UInt8]) -> Bool {
        guard state == .bound, let sealed = session?.seal(record) else { return false }
        guard stream?.send(sealed) == true else {
            fail(.openFailed, "send refused by the stream")
            return false
        }
        return true
    }

    func release() {
        guard state != .closed else { return }
        finish(ChannelEnd(reason: .notNeeded, byPeer: false, detail: "released"), sendRelease: true)
    }

    fileprivate func finish(_ end: ChannelEnd, sendRelease: Bool) {
        guard state != .closed else { return }
        state = .closed
        let live = owner?.sessionId != nil
        owner?.channels[key] = nil
        deadline?.cancel()
        deadline = nil
        attempt?.cancel()
        attempt = nil
        handshake?.cancel()
        handshake = nil
        if live { owner?.check.release(offerId: offer.offerId) }
        if sendRelease && live { _ = owner?.control(releaseBody(offer.offerId, end.reason)) }
        stream?.close()
        stream = nil
        closeQuietly(session)
        session = nil
        owner?.log("L2CAP channel closed purpose=\(purpose.name.uppercased()) offer=\(shortId(offerId)) \(end)\(sendRelease && live ? " (l2cap_release sent)" : "")")
        handler.channelClosed(self, end)
    }
}
