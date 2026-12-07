import Foundation
import Testing
@testable import SimCompanionProtocol

// The channel managers of both sides against each other over in-memory fakes: a manual clock, one serialized context,
// LS1 byte pipes with real StreamFraming / StreamDeframer, a listener port that accepts once, and a control link that
// carries the l2cap_* bodies. The toy engine is not cryptography. Every failure path of ADR-0008 sections 2-6 has a
// case here; L2capChannelsTest.kt mirrors the same cases by name.

// MARK: - Fakes

private final class World: LinkClock {
    var now: Int64 = 1_000
    private var queue: [() -> Void] = []
    private var timers: [(at: Int64, seq: Int, task: () -> Void)] = []
    private var seq = 0

    private final class Timer: LinkTimer {
        let cancelIt: () -> Void
        init(_ c: @escaping () -> Void) { cancelIt = c }
        func cancel() { cancelIt() }
    }

    func nowMs() -> Int64 { now }

    func schedule(afterMs delayMs: Int64, _ task: @escaping () -> Void) -> LinkTimer {
        let s = seq
        seq += 1
        timers.append((now + delayMs, s, task))
        return Timer { [weak self] in self?.timers.removeAll { $0.seq == s } }
    }

    func post(_ task: @escaping () -> Void) { queue.append(task) }

    func drain() {
        var n = 0
        while !queue.isEmpty {
            queue.removeFirst()()
            n += 1
            precondition(n < 100_000, "runaway")
        }
    }

    func advance(_ ms: Int64) {
        let end = now + ms
        while true {
            drain()
            guard let next = timers.filter({ $0.at <= end }).min(by: { ($0.at, $0.seq) < ($1.at, $1.seq) }) else { break }
            timers.removeAll { $0.seq == next.seq }
            now = next.at
            next.task()
        }
        now = end
        drain()
    }
}

private final class PipeEnd: ChannelStream {
    let world: World
    weak var peer: PipeEnd?
    private let deframer = StreamDeframer()
    private var onRecord: (([UInt8]) -> Void)?
    private var onClosed: ((String?) -> Void)?
    private var early: [[UInt8]] = []
    private(set) var closed = false
    var held = false
    private var heldBytes: [[UInt8]] = []
    /// What the stream reports as frames not yet written (FRAMING.md 7.7), set by a test.
    var pending = 0
    var pendingSends: Int { pending }

    init(_ world: World) { self.world = world }

    func start(onRecord: @escaping ([UInt8]) -> Void, onClosed: @escaping (String?) -> Void) {
        self.onRecord = onRecord
        self.onClosed = onClosed
        let e = early
        early = []
        for b in e { receiveBytes(b) }
    }

    func handshakeFinished() { deframer.handshakeFinished() }

    func send(_ record: [UInt8]) -> Bool {
        guard !closed, let frame = try? StreamFraming.encode(record, limit: deframer.limit) else { return false }
        sendBytes(frame)
        return true
    }

    func sendBytes(_ bytes: [UInt8]) {
        guard !closed else { return }
        if held { heldBytes.append(bytes); return }
        let p = peer
        world.post { p?.receiveBytes(bytes) }
    }

    func releaseHeld() {
        held = false
        let b = heldBytes
        heldBytes = []
        for x in b { sendBytes(x) }
    }

    func endStream() { close() }

    func close() {
        guard !closed else { return }
        closed = true
        let p = peer
        world.post { p?.remoteEnded() }
    }

    func receiveBytes(_ bytes: [UInt8]) {
        guard !closed else { return }
        guard onRecord != nil else { early.append(bytes); return }
        if let e = deframer.feed(bytes, onRecord: { [weak self] r in
            if let self, !self.closed { self.onRecord?(r) }
        }), !closed {
            closed = true
            let p = peer
            world.post { p?.remoteEnded() }
            onClosed?("LS1 \(e.rawValue)")
        }
    }

    func remoteEnded() {
        guard !closed else { return }
        closed = true
        let e = deframer.end()
        onClosed?(e.map { "LS1 \($0.rawValue)" })
    }
}

private final class FakeServer: L2capServer {
    let world: World
    weak var ports: FakePorts?
    let psm: Int
    var open = true
    var onAccepted: ((ChannelStream) -> Void)?
    private var timer: LinkTimer?

    init(_ world: World, _ ports: FakePorts, _ psm: Int) {
        self.world = world
        self.ports = ports
        self.psm = psm
    }

    func acceptOne(timeoutMs: Int64, onAccepted: @escaping (ChannelStream) -> Void, onFailed: @escaping (String) -> Void) {
        self.onAccepted = onAccepted
        timer = world.schedule(afterMs: timeoutMs) { [weak self] in
            guard let self, self.open else { return }
            self.close()
            self.world.post { onFailed("accept timed out") }
        }
    }

    func close() {
        open = false
        onAccepted = nil
        timer?.cancel()
        ports?.servers[psm] = nil
    }

    func connectFrom(gatewayEnd: PipeEnd) {
        guard let ok = onAccepted else { return }
        close()
        world.post { ok(gatewayEnd) }
    }
}

private final class Attempt: ConnectAttempt {
    var cancelled = false
    func cancel() { cancelled = true }
}

private final class FakePorts: L2capServerPort, L2capConnectPort {
    let world: World
    var servers: [Int: FakeServer] = [:]
    var nextPsm = 0x80
    var listenFails = false
    var holdConnects = false
    var holdNewPipes = false
    var pipes: [(c: PipeEnd, g: PipeEnd)] = []
    var pending: [() -> Void] = []
    var listens = 0

    init(_ world: World) { self.world = world }

    var openServers: Int { servers.values.filter(\.open).count }

    func listen() -> Result<L2capServer, L2capPortError> {
        if listenFails { return .failure(L2capPortError("no adapter")) }
        listens += 1
        let s = FakeServer(world, self, nextPsm)
        nextPsm += 1
        servers[s.psm] = s
        return .success(s)
    }

    func connect(psm: Int, done: @escaping (ChannelStream?, String?) -> Void) -> ConnectAttempt {
        let a = Attempt()
        let go: () -> Void = { [unowned self] in
            guard let s = self.servers[psm], s.onAccepted != nil else {
                if !a.cancelled { self.world.post { done(nil, "no listener on psm \(psm)") } }
                return
            }
            let c = PipeEnd(self.world)
            let g = PipeEnd(self.world)
            c.peer = g
            g.peer = c
            c.held = self.holdNewPipes
            g.held = self.holdNewPipes
            self.pipes.append((c, g))
            s.connectFrom(gatewayEnd: g)
            self.world.post { if a.cancelled { c.close() } else { done(c, nil) } }
        }
        if holdConnects { pending.append(go) } else { world.post(go) }
        return a
    }
}

private final class Control {
    let world: World
    var deliver: ((SCv1_Envelope) -> Void)?
    var ready = true
    var sent: [SCv1_Envelope] = []

    init(_ world: World) { self.world = world }

    func send(_ fill: (inout SCv1_Envelope) -> Void) -> Bool {
        guard ready else { return false }
        var e = SCv1_Envelope()
        fill(&e)
        sent.append(e)
        let d = deliver
        world.post { d?(e) }
        return true
    }

    func releases() -> [String] {
        sent.compactMap { if case .l2CapRelease(let r)? = $0.body { return releaseReasonName(r.reason) } else { return nil } }
    }

    var offers: [SCv1_L2capOffer] { sent.compactMap { if case .l2CapOffer(let o)? = $0.body { return o } else { return nil } } }
}

/// The toy engine binds the prologue with an 8-bit tag only, which two offer ids can share; like Noise, message 1
/// must fail for any other prologue, so this wrapper also carries a 64-bit digest of it (still not cryptography).
private final class PrologueBoundEngine: NoiseHandshakeEngine {
    private let inner: NoiseHandshakeEngine
    private let digest: [UInt8]
    private let initiator: Bool
    private var first = true

    init(_ inner: NoiseHandshakeEngine, prologue: [UInt8], initiator: Bool) {
        self.inner = inner
        self.initiator = initiator
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in prologue { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        digest = (0..<8).map { UInt8(truncatingIfNeeded: h >> (8 * $0)) }
    }

    func writeMessage(_ payload: [UInt8]) throws -> [UInt8] {
        let m = try inner.writeMessage(payload)
        defer { first = false }
        return initiator && first ? digest + m : m
    }

    func readMessage(_ message: [UInt8]) throws -> [UInt8] {
        var m = message
        if !initiator && first {
            guard Array(m.prefix(8)) == digest else { throw ToyRejected() }
            m = Array(m.dropFirst(8))
        }
        first = false
        return try inner.readMessage(m)
    }

    func isFinished() -> Bool { inner.isFinished() }
    func handshakeHash() throws -> [UInt8] { try inner.handshakeHash() }
    func intoTransport() throws -> NoiseTransport { try inner.intoTransport() }
    func close() { inner.close() }
}

private final class CountingKeyring: ChannelKeyring {
    var secret: UInt8 = 7
    var unreadable = false
    var reads = 0
    func newChannelHandshake(initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        reads += 1
        if unreadable { return nil }
        let toy = ToyEngine(total: 2, initiator: initiator, secret: secret, psk: nil, prologue: prologue) {}
        return PrologueBoundEngine(toy, prologue: prologue, initiator: initiator)
    }
}

private final class Recorder: ChannelHandler {
    var records: [[UInt8]] = []
    var ends: [ChannelEnd] = []
    var boundCount = 0
    var channel: L2capChannel?
    var echo = false

    func channelBound(_ channel: L2capChannel) {
        boundCount += 1
        self.channel = channel
    }

    func channelRecord(_ channel: L2capChannel, _ record: [UInt8]) {
        records.append(record)
        if echo { channel.send(record) }
    }

    func channelClosed(_ channel: L2capChannel, _ end: ChannelEnd) { ends.append(end) }

    var end: ChannelEnd? { ends.count == 1 ? ends[0] : nil }
    var reason: String? { end?.reasonName }
    var detail: String { end?.detail ?? "" }
}

private let sid = [UInt8]((0..<16).map { UInt8(0x20 + $0) })

private final class Pair {
    let world = World()
    let ports: FakePorts
    let gControl: Control
    let cControl: Control
    let gKeys = CountingKeyring()
    let cKeys = CountingKeyring()
    var gateway: L2capGatewayChannels!
    var companion: L2capCompanionChannels!
    var log: [String] = []
    private var rnd = 0

    init(minor: Int = 1, companionSid: [UInt8] = sid, gatewayKeyring: ChannelKeyring? = nil,
         companionKeyring: ChannelKeyring? = nil) {
        ports = FakePorts(world)
        gControl = Control(world)
        cControl = Control(world)
        let random: (Int) -> [UInt8] = { [unowned self] n in
            (0..<n).map { _ in
                defer { self.rnd += 1 }
                return UInt8(truncatingIfNeeded: self.rnd)
            }
        }
        gateway = L2capGatewayChannels(clock: world, random: random, keyring: gatewayKeyring ?? gKeys, servers: ports,
                                       control: { [unowned self] f in self.gControl.send(f) },
                                       log: { [unowned self] l in self.log.append("G \(l)") })
        companion = L2capCompanionChannels(clock: world, random: random, keyring: companionKeyring ?? cKeys, connector: ports,
                                           control: { [unowned self] f in self.cControl.send(f) },
                                           log: { [unowned self] l in self.log.append("C \(l)") })
        gControl.deliver = { [unowned self] e in self.companion.receive(e) }
        cControl.deliver = { [unowned self] e in self.gateway.receive(e) }
        gateway.startSession(controlSessionId: sid, agreedMinor: minor)
        companion.startSession(controlSessionId: companionSid, agreedMinor: minor)
    }

    @discardableResult
    func openBulk(_ gh: Recorder, _ ch: Recorder?, validMs: Int = 10_000) -> L2capChannel {
        if let ch { companion.setAcceptor(.bulk) { _ in ch } }
        guard case .offered(let c) = gateway.open(purpose: .bulk, validForMs: validMs, handler: gh) else {
            Issue.record("open failed")
            fatalError()
        }
        world.drain()
        return c
    }

    @discardableResult
    func openMedia(_ gh: Recorder, _ ch: Recorder?, validMs: Int = 10_000) -> L2capChannel {
        if let ch { companion.setAcceptor(.media) { _ in ch } }
        guard case .offered(let c) = gateway.open(purpose: .media, validForMs: validMs, handler: gh) else {
            Issue.record("open failed")
            fatalError()
        }
        world.drain()
        return c
    }

    var allBodiesAreL2cap: Bool {
        (gControl.sent + cControl.sent).allSatisfy {
            switch $0.body {
            case .l2CapOffer?, .l2CapBind?, .l2CapRelease?: return true
            default: return false
            }
        }
    }
}

private func failedReason(_ r: L2capGatewayChannels.OpenResult) -> String? {
    if case .failed(let s) = r { return s }
    return nil
}

// MARK: - Tests

@Suite struct L2capChannelsTests {
    // ---- happy path ----

    @Test func offerBindTransferAndReleaseByTheGateway() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        let gch = p.openBulk(gh, ch)
        #expect(gch.bound)
        #expect(gh.boundCount == 1 && ch.boundCount == 1)
        #expect(p.ports.openServers == 0, "the listener closed after its one accept")
        #expect(p.gateway.inUse() && p.companion.inUse())
        let small: [UInt8] = [1, 2, 3]
        let big = [UInt8]((0..<60_000).map { UInt8($0 % 251) })
        #expect(ch.channel!.send(small))
        #expect(gch.send(big))
        p.world.drain()
        #expect(gh.records == [small])
        #expect(ch.records == [big])
        gch.release()
        p.world.drain()
        #expect(gh.reason == "NOT_NEEDED" && gh.end?.byPeer == false)
        #expect(ch.reason == "NOT_NEEDED" && ch.end?.byPeer == true)
        #expect(p.gControl.releases() == ["NOT_NEEDED"])
        #expect(!p.gateway.inUse() && !p.companion.inUse())
        #expect(p.gateway.liveChannels == 0 && p.companion.liveChannels == 0)
        #expect(p.gKeys.reads == 1 && p.cKeys.reads == 1, "each private key is read once for the channel handshake")
        #expect(!gch.send(small), "a released channel sends nothing")
    }

    @Test func releaseByTheCompanionClosesTheGatewaySide() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        ch.channel!.release()
        p.world.drain()
        #expect(gh.reason == "NOT_NEEDED" && gh.end?.byPeer == true)
        #expect(ch.reason == "NOT_NEEDED")
        #expect(p.cControl.releases() == ["NOT_NEEDED"])
        #expect(p.gControl.releases().isEmpty, "the gateway does not answer a release with another")
        #expect(!p.gateway.inUse())
    }

    @Test func theCompanionEchoesRecordsInOrder() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        ch.echo = true
        let gch = p.openBulk(gh, ch)
        let sizes = [1, 255, 256, 257, 4096, 65_000]
        for s in sizes { #expect(gch.send([UInt8]((0..<s).map { UInt8(truncatingIfNeeded: s + $0) }))) }
        p.world.drain()
        #expect(gh.records.map(\.count) == sizes)
    }

    @Test func eachChannelHandshakeReadsThePrivateKeyOnce() {
        let p = Pair()
        for _ in 1...3 {
            let gch = p.openBulk(Recorder(), Recorder())
            #expect(gch.bound)
            gch.release()
            p.world.drain()
        }
        #expect(p.gKeys.reads == 3 && p.cKeys.reads == 3)
    }

    @Test func theControlKeyringsRunTheChannelAsKkAndAFailureCountsNothing() {
        let gk = ToyNoiseKeyring(secret: 7)
        gk.pinned = true
        let ck = ToyNoiseKeyring(secret: 7)
        ck.pinned = true
        let p = Pair(gatewayKeyring: ControlChannelKeyring(gk), companionKeyring: ControlChannelKeyring(ck))
        let first = p.openBulk(Recorder(), Recorder())
        #expect(first.bound)
        let stale = first.offerId
        first.release()
        p.world.drain()
        p.companion.useOfferIdOnceForTest(stale)
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        // OPEN_FAILED at message 1; the toy's 8-bit prologue tag may let it through to the bind check instead.
        #expect(gh.boundCount == 0 && ["OPEN_FAILED", "BIND_REFUSED"].contains(gh.reason ?? ""))
        #expect(gk.modes.map(\.name) == ["RECONNECT", "RECONNECT"], "a channel handshake is the keyring's KK")
        #expect(ck.modes.map(\.name) == ["RECONNECT", "RECONNECT"])
        #expect(gk.failures.isEmpty && ck.failures.isEmpty, "a failed channel is not reported to the pairing keyring")
        #expect(gk.confirmations.isEmpty && gk.pinned && ck.pinned)
        #expect(ck.prologues.last == (try? ChannelPrologue.build(controlSessionId: sid, offerId: stale, purpose: 1).get()))
    }

    // ---- refusals and failures (ADR-0008 sections 2-6) ----

    @Test func aStaleOfferIsRefusedAtMessageOneAndControlIsUnaffected() {
        let p = Pair()
        let first = p.openBulk(Recorder(), Recorder())
        let staleId = first.offerId
        first.release()
        p.world.drain()
        p.companion.useOfferIdOnceForTest(staleId)
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        #expect(gh.boundCount == 0 && ch.boundCount == 0)
        #expect(gh.reason == "OPEN_FAILED")
        #expect(gh.detail.contains("channel handshake failed"), "\(gh.detail)")
        #expect(ch.end != nil, "the companion's channel ends too")
        #expect(!p.gateway.inUse() && !p.companion.inUse())
        #expect(p.ports.openServers == 0)
        #expect(p.allBodiesAreL2cap)
        #expect(p.openBulk(Recorder(), Recorder()).bound)
    }

    @Test func aChannelOfAnotherControlSessionFailsAtMessageOne() {
        let p = Pair(companionSid: [UInt8](repeating: 0x55, count: 16))
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        #expect(gh.boundCount == 0)
        #expect(gh.reason == "OPEN_FAILED" && gh.detail.contains("channel handshake failed"))
        #expect(ch.end != nil)
    }

    @Test func anotherKeyFailsTheHandshake() {
        let p = Pair()
        p.cKeys.secret = 9
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        #expect(gh.reason == "OPEN_FAILED" && gh.boundCount == 0)
    }

    @Test func anUnreadablePrivateKeyRefusesTheChannelOnly() {
        let p = Pair()
        p.gKeys.unreadable = true
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        #expect(gh.reason == "OPEN_FAILED")
        #expect(gh.detail.contains("no keys for CHANNEL"), "\(gh.detail)")
        #expect(ch.end != nil)
        #expect(p.gateway.active)
    }

    @Test func anOfferThatExpiresBeforeTheChannelOpensClosesItsListener() {
        let p = Pair()
        p.ports.holdConnects = true
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch, validMs: 3_000)
        #expect(p.ports.openServers == 1)
        p.world.advance(2_999)
        #expect(gh.end == nil)
        #expect(p.ports.openServers == 1, "the listener lives while the offer lives")
        p.world.advance(1)
        #expect(gh.reason == "EXPIRED")
        #expect(p.ports.openServers == 0, "no PSM stays open without an offer")
        #expect(p.gControl.releases().contains("EXPIRED"))
        #expect(ch.reason == "EXPIRED", "the companion expires the offer by its own clock")
        for f in p.ports.pending { f() }
        p.world.drain()
        #expect(ch.ends.count == 1)
    }

    @Test func anOfferThatExpiresDuringTheHandshakeEndsTheChannel() {
        let p = Pair()
        p.ports.holdNewPipes = true
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch, validMs: 2_000)
        #expect(p.ports.openServers == 0)
        p.world.advance(2_000)
        #expect(gh.reason == "EXPIRED" && ch.reason == "EXPIRED")
        #expect(gh.end?.byPeer == false, "the gateway expires the offer by its own clock, not only on the companion's release")
        #expect(p.gControl.releases().contains("EXPIRED"))
        #expect(gh.boundCount == 0)
        for (c, g) in p.ports.pipes { c.releaseHeld(); g.releaseHeld() }
        p.world.drain()
        #expect(gh.boundCount == 0)
        #expect(!p.gateway.inUse())
    }

    @Test func aUsedOfferCannotBeUsedAgain() {
        let p = Pair()
        let gch = p.openBulk(Recorder(), Recorder())
        #expect(gch.bound)
        let offerEnvelope = p.gControl.sent.first { if case .l2CapOffer? = $0.body { return true } else { return false } }!
        let before = p.ports.pipes.count
        p.companion.receive(offerEnvelope)
        p.world.drain()
        #expect(p.ports.pipes.count == before)
        #expect(p.log.contains { $0.contains("offer rejected: DUPLICATE_OFFER") })
        var result: String?
        _ = p.ports.connect(psm: Int(p.gControl.offers[0].psm)) { s, why in result = s == nil ? why : "stream" }
        p.world.drain()
        #expect(result?.hasPrefix("no listener") == true, "\(result ?? "nil")")
        #expect(gch.bound)
    }

    @Test func aSecondOfferForABusyPurposeIsRefused() {
        let p = Pair()
        p.openBulk(Recorder(), Recorder())
        #expect(failedReason(p.gateway.open(purpose: .bulk, validForMs: 5_000, handler: Recorder())) == "offer refused: PURPOSE_BUSY")
        #expect(p.ports.openServers == 0, "the refused offer's listener closed at once")
        guard case .offered = p.gateway.open(purpose: .media, validForMs: 5_000, handler: Recorder()) else {
            Issue.record("another purpose is free")
            return
        }
    }

    @Test func aBindForAnotherPurposeIsRefused() {
        rawBindCase(bindPurpose: .media, expect: "BIND_REFUSED", detail: "PURPOSE_MISMATCH")
    }

    @Test func aBindNamingAnotherOfferIsRefused() {
        rawBindCase(bindOfferId: [UInt8](repeating: 0x77, count: 16), expect: "BIND_REFUSED", detail: "OFFER_MISMATCH")
    }

    @Test func aFirstRecordThatIsNotABindIsRefused() {
        rawBindCase(body: { e in
            var s = SCv1_SyncRequest()
            s.dataset = .sms
            s.pageSize = 10
            e.syncRequest = s
        }, expect: "BIND_REFUSED", detail: "not l2cap_bind")
    }

    @Test func aFirstRecordWithABodyNotAllowedOnTheChannelIsRefused() {
        rawBindCase(body: { e in
            var ping = SCv1_Ping()
            ping.nonce = Data(repeating: 0, count: 8)
            e.ping = ping
        }, expect: "BIND_REFUSED", detail: "BODY_NOT_ALLOWED")
    }

    @Test func aFirstRecordOfAnotherSessionIdIsRefused() {
        rawBindCase(envelopeSid: [UInt8](repeating: 9, count: 16), expect: "BIND_REFUSED", detail: "SESSION_MISMATCH")
    }

    @Test func aFirstRecordOnTheWrongLf1ChannelIsRefused() {
        rawBindCase(channel: .media, expect: "BIND_REFUSED", detail: "BAD_CHANNEL")
    }

    @Test func aFirstRecordThatFailsAuthenticationIsRefused() {
        rawBindCase(raw: [0x55, 1, 2, 3], expect: "BIND_REFUSED", detail: "failed authentication")
    }

    @Test func aBindAfterExpiryIsRefused() {
        rawBindCase(delayMs: 5_000, validMs: 4_000, expect: "EXPIRED", detail: "bind refused: EXPIRED")
    }

    @Test func anLs1HeaderAboveTheHandshakeLimitEndsTheChannelOnly() {
        let p = Pair()
        let gh = Recorder()
        let raw = rawConnect(p, gh, handshake: false)
        raw.end.sendBytes([0, 0, 1, 1]) // 257 > 256 before the channel handshake
        p.world.drain()
        #expect(gh.reason == "OPEN_FAILED")
        #expect(gh.detail.contains("LS1 TOO_LONG"), "\(gh.detail)")
        #expect(p.gateway.active)
        #expect(p.gControl.releases() == ["OPEN_FAILED"])
    }

    @Test func anLs1HeaderAboveTheRecordLimitEndsABoundChannel() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        let n = UInt32(ProtocolLimits.maxRecordBytes + 1)
        p.ports.pipes[0].c.sendBytes([UInt8(n >> 24), UInt8((n >> 16) & 0xff), UInt8((n >> 8) & 0xff), UInt8(n & 0xff)])
        p.world.drain()
        #expect(gh.reason == "OPEN_FAILED" && gh.detail.contains("LS1 TOO_LONG"))
        #expect(ch.end != nil)
        #expect(!p.gateway.inUse())
    }

    @Test func aZeroLengthFrameEndsTheChannel() {
        let p = Pair()
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        p.ports.pipes[0].c.sendBytes([0, 0, 0, 0])
        p.world.drain()
        #expect(gh.detail.contains("LS1 ZERO_LENGTH"))
    }

    @Test func theStreamEndingInsideARecordEndsTheChannel() {
        let p = Pair()
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        let c = p.ports.pipes[0].c
        c.sendBytes([0, 0, 0, 10, 1, 2, 3])
        c.endStream()
        p.world.drain()
        #expect(gh.reason == "OPEN_FAILED")
        #expect(gh.detail.contains("LS1 TRUNCATED_RECORD"), "\(gh.detail)")
    }

    @Test func aStreamThatEndsWithoutAReleaseIsOpenFailed() {
        let p = Pair()
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        p.ports.pipes[0].c.endStream()
        p.world.drain()
        #expect(gh.reason == "OPEN_FAILED" && gh.detail.contains("clean end"))
    }

    @Test func aRecordThatFailsAuthenticationOnABoundChannelEndsIt() {
        let p = Pair()
        let gh = Recorder()
        p.openBulk(gh, Recorder())
        _ = p.ports.pipes[0].c.send([0x55, 1]) // not sealed by the channel's cipher state
        p.world.drain()
        #expect(gh.reason == "OPEN_FAILED" && gh.detail.contains("failed authentication"))
        #expect(p.gateway.active, "control is never ended by a channel failure")
    }

    @Test func theEndOfTheControlSessionEndsEveryChannel() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        p.ports.holdConnects = true
        let mh = Recorder()
        guard case .offered = p.gateway.open(purpose: .media, validForMs: 10_000, handler: mh) else {
            Issue.record("media offer")
            return
        }
        #expect(p.ports.openServers == 1)
        let before = p.gControl.sent.count + p.cControl.sent.count
        p.gateway.endSession()
        p.companion.endSession()
        p.world.drain()
        #expect(gh.reason == "SESSION_ENDED" && mh.reason == "SESSION_ENDED" && ch.reason == "SESSION_ENDED")
        #expect(p.gControl.sent.count + p.cControl.sent.count == before, "nothing is sent on a control session that ended")
        #expect(p.ports.openServers == 0)
        #expect(!p.gateway.inUse() && !p.companion.inUse())
        #expect(failedReason(p.gateway.open(purpose: .bulk, validForMs: 1_000, handler: Recorder())) == "no control session")
        p.world.advance(20_000)
        #expect(gh.ends.count == 1 && mh.ends.count == 1)
    }

    @Test func anOfferWithoutAUserIsDeclined() {
        let p = Pair()
        let gh = Recorder()
        p.openBulk(gh, nil)
        #expect(gh.reason == "NOT_NEEDED" && gh.end?.byPeer == true)
        #expect(p.ports.openServers == 0)
        #expect(p.ports.pipes.isEmpty)
    }

    @Test func noChannelIsOpenedOrKeptInTheBackground() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        p.companion.setForeground(false)
        p.world.drain()
        #expect(ch.reason == "NOT_NEEDED")
        #expect(gh.reason == "NOT_NEEDED" && gh.end?.byPeer == true)
        let gh2 = Recorder(), ch2 = Recorder()
        p.openBulk(gh2, ch2)
        #expect(ch2.boundCount == 0)
        #expect(p.ports.pipes.count == 1, "no channel opened in the background")
        #expect(gh2.reason == "NOT_NEEDED")
        p.companion.setForeground(true)
        #expect(p.openBulk(Recorder(), Recorder()).bound)
    }

    // MARK: background exemption (ADR-0008 decision 7, amendment 2026-12-04)

    @Test func aKeptMediaChannelSurvivesTheBackground() {
        let p = Pair()
        #expect(p.companion.keepInBackground(.media, true))
        let mg = Recorder(), mc = Recorder(), bg = Recorder(), bc = Recorder()
        let media = p.openMedia(mg, mc)
        p.openBulk(bg, bc)
        #expect(media.bound)
        p.companion.setForeground(false)
        p.world.drain()
        // BULK goes, MEDIA stays and still carries records both ways.
        #expect(bc.reason == "NOT_NEEDED" && bg.reason == "NOT_NEEDED")
        #expect(mc.ends.isEmpty && mg.ends.isEmpty, "the kept MEDIA channel is not released")
        #expect(media.send([7]))
        #expect(mc.channel?.send([8, 9]) == true)
        p.world.drain()
        #expect(mc.records == [[7]])
        #expect(mg.records == [[8, 9]])
        #expect(p.companion.inUse())
        // The call ends while the app is still in the background: the MEDIA channel is released at once.
        #expect(p.companion.keepInBackground(.media, false))
        p.world.drain()
        #expect(mc.reason == "NOT_NEEDED")
        #expect(mg.reason == "NOT_NEEDED" && mg.end?.byPeer == true)
        #expect(!p.companion.inUse())
        #expect(p.companion.liveChannels == 0)
    }

    @Test func inTheBackgroundOnlyAKeptMediaOfferIsAccepted() {
        let p = Pair()
        p.companion.setForeground(false)
        // Not kept: a MEDIA offer is declined like any other.
        let g1 = Recorder(), c1 = Recorder()
        p.openMedia(g1, c1)
        #expect(c1.boundCount == 0)
        #expect(g1.reason == "NOT_NEEDED")
        // Kept: the MEDIA offer is accepted and bound in the background; a BULK offer is still declined.
        p.companion.keepInBackground(.media, true)
        let g2 = Recorder(), c2 = Recorder()
        #expect(p.openMedia(g2, c2).bound)
        #expect(c2.boundCount == 1)
        let g3 = Recorder(), c3 = Recorder()
        p.openBulk(g3, c3)
        #expect(c3.boundCount == 0)
        #expect(g3.reason == "NOT_NEEDED")
        #expect(p.log.contains { $0.contains("declined: app in the background") })
    }

    @Test func onlyMediaCanBeKeptInTheBackground() {
        let p = Pair()
        #expect(!p.companion.keepInBackground(.bulk, true))
        #expect(!p.companion.keptInBackground(.bulk))
        let gh = Recorder(), ch = Recorder()
        p.openBulk(gh, ch)
        p.companion.setForeground(false)
        p.world.drain()
        #expect(ch.reason == "NOT_NEEDED" && gh.reason == "NOT_NEEDED")
    }

    @Test func clearingTheKeepInFrontReleasesNothing() {
        let p = Pair()
        p.companion.keepInBackground(.media, true)
        #expect(p.companion.keptInBackground(.media))
        let mg = Recorder(), mc = Recorder()
        p.openMedia(mg, mc)
        p.companion.keepInBackground(.media, false)
        p.world.drain()
        #expect(!p.companion.keptInBackground(.media))
        #expect(mc.ends.isEmpty && mg.ends.isEmpty, "in front a channel lives on without the keep flag")
        // Without the flag, going to the background now releases it.
        p.companion.setForeground(false)
        p.world.drain()
        #expect(mc.reason == "NOT_NEEDED")
    }

    @Test func theCompanionDeclinesASecondChannelOfTheSamePurpose() {
        let p = Pair()
        p.openBulk(Recorder(), Recorder())
        var e = SCv1_Envelope()
        var o = SCv1_L2capOffer()
        o.offerID = Data(repeating: 0x44, count: 16)
        o.psm = 0x90
        o.purpose = .bulk
        o.validForMs = 5_000
        e.l2CapOffer = o
        p.companion.receive(e)
        p.world.drain()
        #expect(p.log.contains { $0.contains("declined: a channel of this purpose is open") })
    }

    @Test func openFailsWithoutCatalogueMinorListenerOrControl() {
        let p0 = Pair(minor: 0)
        #expect(failedReason(p0.gateway.open(purpose: .bulk, validForMs: 1_000, handler: Recorder()))?.contains("minor 0") == true)
        #expect(p0.ports.listens == 0)
        let p1 = Pair()
        p1.ports.listenFails = true
        #expect(failedReason(p1.gateway.open(purpose: .bulk, validForMs: 1_000, handler: Recorder()))?.contains("listen failed") == true)
        let p2 = Pair()
        p2.gControl.ready = false
        let gh = Recorder()
        #expect(failedReason(p2.gateway.open(purpose: .bulk, validForMs: 1_000, handler: gh)) != nil)
        #expect(p2.ports.openServers == 0, "no listener without its offer")
        #expect(gh.ends.isEmpty)
        p2.world.advance(5_000)
        #expect(gh.ends.isEmpty)
    }

    @Test func aCompanionConnectThatFailsReleasesTheOffer() {
        let p = Pair()
        let gh = Recorder(), ch = Recorder()
        p.companion.setAcceptor(.bulk) { _ in ch }
        p.ports.holdConnects = true
        _ = p.gateway.open(purpose: .bulk, validForMs: 10_000, handler: gh)
        p.world.drain()
        for s in Array(p.ports.servers.values) { s.close() }
        for f in p.ports.pending { f() }
        p.world.drain()
        #expect(ch.reason == "OPEN_FAILED" && ch.detail.contains("open failed"))
        #expect(p.cControl.releases().contains("OPEN_FAILED"))
        #expect(!p.companion.inUse())
    }

    /// FRAMING.md 7.7: a media sender reads the channel's send backlog; it is the stream's pending count while the
    /// channel is bound and 0 otherwise (offered, in the handshake, closed), on both sides.
    @Test func sendBacklogForwardsTheStreamsPendingCountOnlyWhileBound() {
        let p = Pair()
        p.ports.holdNewPipes = true
        let gh = Recorder(), ch = Recorder()
        p.companion.setAcceptor(.media) { _ in ch }
        guard case .offered(let gch) = p.gateway.open(purpose: .media, validForMs: 10_000, handler: gh) else {
            Issue.record("open failed")
            return
        }
        #expect(gch.sendBacklog == 0, "offered")
        p.world.drain()
        let pipe = p.ports.pipes[0]
        pipe.g.pending = 3
        pipe.c.pending = 2
        #expect(!gch.bound && gch.sendBacklog == 0, "the handshake is held: not bound yet")
        pipe.c.releaseHeld()
        pipe.g.releaseHeld()
        p.world.drain()
        #expect(gch.bound && gch.sendBacklog == 3)
        #expect(ch.channel?.bound == true && ch.channel?.sendBacklog == 2)
        pipe.g.pending = 0
        #expect(gch.sendBacklog == 0)
        gch.release()
        p.world.drain()
        pipe.c.pending = 5
        #expect(gch.sendBacklog == 0 && ch.channel?.sendBacklog == 0, "a closed channel has no backlog")
    }

    // ---- a companion written by hand, for the gateway's bind checks ----

    private final class RawPeer {
        let end: PipeEnd
        var session: SecureSession?
        var handshake: ChannelHandshake?
        init(_ end: PipeEnd) { self.end = end }
    }

    private func rawConnect(_ p: Pair, _ gh: Recorder, validMs: Int = 10_000, handshake: Bool = true) -> RawPeer {
        p.companion.endSession() // the hand-written peer below plays the companion
        guard case .offered(let ch) = p.gateway.open(purpose: .bulk, validForMs: validMs, handler: gh) else {
            Issue.record("open")
            fatalError()
        }
        p.world.drain()
        var stream: PipeEnd?
        _ = p.ports.connect(psm: Int(p.gControl.offers.last!.psm)) { s, _ in stream = s as? PipeEnd }
        p.world.drain()
        let peer = RawPeer(stream!)
        guard handshake else {
            peer.end.start(onRecord: { _ in }, onClosed: { _ in })
            return peer
        }
        peer.end.start(onRecord: { [unowned peer] r in peer.handshake?.onRecord(r) }, onClosed: { _ in })
        peer.handshake = ChannelAuthenticator(keyring: CountingKeyring()).start(
            initiator: true, controlSessionId: sid, offerId: ch.offerId, purpose: 1,
            send: { [unowned peer] m in _ = peer.end.send(m) },
            done: { [unowned peer] r in
                if case .success(let s) = r {
                    peer.session = s
                    peer.end.handshakeFinished()
                }
            })
        p.world.drain()
        #expect(peer.session != nil)
        return peer
    }

    private func rawBindCase(bindPurpose: SCv1_L2capPurpose = .bulk, bindOfferId: [UInt8]? = nil,
                             envelopeSid: [UInt8] = sid, channel: SCv1_Channel = .bulk,
                             body: ((inout SCv1_Envelope) -> Void)? = nil, raw: [UInt8]? = nil,
                             delayMs: Int64 = 0, validMs: Int = 10_000, expect: String, detail: String) {
        let p = Pair()
        let gh = Recorder()
        let peer = rawConnect(p, gh, validMs: validMs)
        let offerId = p.gControl.offers.last!.offerID
        if delayMs > 0 { p.world.now += delayMs } // the bind arrives after the validity, before the timer runs
        let record: [UInt8]
        if let raw {
            record = raw
        } else {
            var e = SCv1_Envelope()
            e.protocolMajor = UInt32(ProtocolVersion.major)
            e.protocolMinor = 1
            e.messageID = Data(repeating: 3, count: 16)
            e.sessionID = Data(envelopeSid)
            e.direction = .companionToGateway
            e.channel = channel
            e.sequence = 1
            if let body {
                body(&e)
            } else {
                var b = SCv1_L2capBind()
                b.offerID = bindOfferId.map { Data($0) } ?? offerId
                b.purpose = bindPurpose
                e.l2CapBind = b
            }
            record = peer.session!.seal(try! e.serializedBytes() as [UInt8])!
        }
        _ = peer.end.send(record)
        p.world.drain()
        #expect(gh.boundCount == 0)
        #expect(gh.reason == expect, "\(gh.end.map { "\($0)" } ?? "nil")")
        #expect(gh.detail.contains(detail), "\(gh.detail)")
        #expect(p.gControl.releases().contains(expect))
        #expect(peer.end.closed, "the refused channel is closed")
        #expect(!p.gateway.inUse())
        #expect(p.gateway.active, "control is never ended by a channel failure")
        #expect(p.ports.openServers == 0)
    }
}
