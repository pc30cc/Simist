import Foundation
import SimCompanionCommands
import Testing
@testable import SimCompanionProtocol

// LK1 driver (LINK.md sections 5 and 9) over an in-memory transport with a virtual clock.
// Mirrors LinkDriverTest.kt.

private final class FakeClock: LinkClock {
    private final class Entry: LinkTimer {
        let due: Int64
        let order: Int
        let task: () -> Void
        var cancelled = false
        init(due: Int64, order: Int, task: @escaping () -> Void) { self.due = due; self.order = order; self.task = task }
        func cancel() { cancelled = true }
    }

    var now: Int64 = 0
    private var order = 0
    private var entries: [Entry] = []

    func nowMs() -> Int64 { now }
    func schedule(afterMs delayMs: Int64, _ task: @escaping () -> Void) -> LinkTimer {
        let e = Entry(due: now + delayMs, order: order, task: task)
        order += 1
        entries.append(e)
        return e
    }

    /// Run every timer due within `ms`, in time order, calling `between` after each.
    func advance(_ ms: Int64, between: () -> Void = {}) {
        let end = now + ms
        while true {
            let due = entries.filter { !$0.cancelled && $0.due <= end }
            guard let next = due.min(by: { ($0.due, $0.order) < ($1.due, $1.order) }) else { break }
            entries.removeAll { $0 === next }
            now = max(now, next.due)   // an overdue timer (after jump) runs late, at the current time
            next.task()
            between()
        }
        now = end
    }

    /// Time passes while nothing runs: the whole process was paused (SIGSTOP, suspension).
    func jump(_ ms: Int64) { now += ms }
}

private final class Net {
    var pending: [() -> Void] = []
    /// Units vanish: the connection stays up while nothing gets through (device run, TEST_RESULTS #82).
    var blackHole = false
    /// Delivery pauses; units wait, in order, until it ends.
    var stalled = false
    /// Units are delivered inside send(): a peer's records can queue up while its driver is busy.
    var synchronous = false
    func pump() {
        var guardCount = 0
        while !stalled && !pending.isEmpty {
            guardCount += 1
            precondition(guardCount < 100_000, "network did not settle")
            pending.removeFirst()()
        }
    }
}

private final class PipeEnd: UnitTransport {
    let maxUnitBytes = 182
    private let net: Net
    weak var peer: PipeEnd?
    private var handler: (([UInt8]) -> Void)?
    var closed = false
    var sentUnits = 0
    /// Every unit sent, in order (a superseded connection's units can be sent again in a test).
    var log: [[UInt8]] = []

    init(_ net: Net) { self.net = net }

    func send(_ unit: [UInt8]) {
        precondition(!closed, "send on a closed transport")
        sentUnits += 1
        log.append(unit)
        if net.blackHole { return }
        guard let p = peer else { return }
        if net.synchronous && !net.stalled {
            if !p.closed { p.handler?(unit) }
            return
        }
        net.pending.append { if !p.closed { p.handler?(unit) } }
    }

    func onReceive(_ handler: @escaping ([UInt8]) -> Void) { self.handler = handler }
    func close() { closed = true }

    static func pair(_ net: Net) -> (PipeEnd, PipeEnd) {
        let a = PipeEnd(net)
        let b = PipeEnd(net)
        a.peer = b
        b.peer = a
        return (a, b)
    }
}

private final class Recorder: LinkDriverListener {
    var states: [LinkState] = []
    var indications: [LinkIndication?] = []
    var ready: NegotiationOutcome?
    var readyCount = 0
    var peerCapabilities: [SCv1_CapabilityReport] = []
    var authenticated: Bool?
    var envelopes: [SCv1_Envelope] = []
    var diagnostics: [String] = []
    /// Pairing codes and READYs in call order: "code NNNNNN" / "ready".
    var readyAndCodes: [String] = []
    /// Called after each state change, inside the driver's input (as LinkSessionModel's status handler is).
    var onState: ((LinkState) -> Void)?

    func linkStatus(_ state: LinkState, indication: LinkIndication?) {
        states.append(state)
        indications.append(indication)
        onState?(state)
    }
    func linkReady(_ agreed: NegotiationOutcome, peerCapabilities: [SCv1_CapabilityReport], authenticated: Bool) {
        ready = agreed
        readyCount += 1
        self.peerCapabilities = peerCapabilities
        self.authenticated = authenticated
        readyAndCodes.append("ready")
    }
    func linkPairingCode(_ code: String) { readyAndCodes.append("code \(code)") }
    func linkEnvelope(_ envelope: SCv1_Envelope) { envelopes.append(envelope) }
    func linkDiagnostic(_ line: String) { diagnostics.append(line) }
}

/// Deterministic randomness (SplitMix64) so jitter and message ids repeat across runs.
private func seededRandom(_ seed: UInt64) -> LinkRandom {
    var s = seed
    func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    return LinkRandom(unit: { Double(next() >> 11) / Double(1 << 53) },
                      bytes: { n in (0..<n).map { _ in UInt8(truncatingIfNeeded: next()) } })
}

private final class FakePort: LinkPort {
    var onStart: () -> Void = {}
    var onStop: () -> Void = {}
    /// The start delay of the connect (0: at once).
    var onOpen: (Int64) -> Void = { _ in }
    var onClose: () -> Void = {}
    /// The window of the peer passed over (`LinkPort.excludeLastPeer(forMs:)`).
    var onExclude: (Int64) -> Void = { _ in }
    var onReadmit: () -> Void = {}
    /// `LinkPort.lastPeer`: nil, as a port that cannot tell peers apart, unless a world sets it.
    var peer: () -> AnyHashable? = { nil }
    var erased = 0
    func startDiscovery() { onStart() }
    func stopDiscovery() { onStop() }
    func openConnection() { onOpen(0) }
    func openConnection(startDelayMs: Int64) { onOpen(startDelayMs) }
    func closeConnection() { onClose() }
    var lastPeer: AnyHashable? { peer() }
    func excludeLastPeer(forMs: Int64) { onExclude(forMs) }
    func readmitExcludedPeers() { onReadmit() }
    func eraseTrust() { erased += 1 }
}

/// Gateway (peripheral) and companion (central) drivers over one simulated BLE world.
private final class World {
    let clock = FakeClock()
    /// The gateway's clock: `clock` unless the world was made with a separate one (two phones, one asleep).
    let gwClock: FakeClock
    let net = Net()
    var advertising = false
    var scanning = false
    var reportedThisScan = false
    var reachable = true
    /// The gateway's disconnect request is ignored: the radio link stays up (on the phones, TEST_RESULTS #106).
    var gatewayDisconnectIgnored = false
    var gwEnd: PipeEnd?
    var coEnd: PipeEnd?
    /// The gateway driver's end of every connection it was given, in order: what it handed to its transport.
    var gwEnds: [PipeEnd] = []
    /// At each of the gateway's `closeConnection` calls: how many gateway diagnostics had been logged before it.
    var gwCloseAt: [Int] = []
    var advertiseStarts = 0
    /// The gateway does not answer connects yet: `openConnection` leaves a pending connect (`answerConnect` ends it).
    var connectsWait = false
    /// The companion asked to connect and the connect neither completed, failed nor was cancelled.
    var connectPending = false
    /// The companion asked to connect before its scan reported the gateway: as the iPhone's transport does, it connects
    /// to the first gateway the scan reports (a refreshed pending connect); until then no connect is pending.
    var connectAsked = false
    /// The start delays of the companion's connects issued with one (`LinkPort.openConnection(startDelayMs:)`).
    var startDelays: [Int64] = []
    /// Connects that reached the gateway, whether they then failed or not, and when (the gateway's clock).
    var connects = 0
    var connectTimes: [Int64] = []
    /// The current connect: a delayed start of a connect cancelled or re-issued since does nothing.
    private var connectToken = 0
    /// The pending connect's link is up; service discovery and subscribing have not finished.
    var linkUpPending = false
    /// The companion's `closeConnection` calls.
    var coCloses = 0
    /// The companion's `openConnection` calls.
    var coOpens = 0
    /// The gateway advertises, but every connect to it fails (a GATT server in a bad state, a disconnect at once).
    var connectsFail = false
    /// The gateway reports link up at the central's connection, before the central subscribes, as GatewayLinkSession
    /// does since EV-B04-BG-3 F12 (here: at the companion's link up, else right before the connection), and a central
    /// that goes before subscribing after that as a failed connect.
    var gatewayReportsLinkUp = false
    /// The gateway was told of the pending connect's link up (it has not subscribed yet).
    private var gwLinkUpTold = false
    /// Instead of the gateway's driver, the LT1 echo test answers each connect: every unit comes back as it was sent
    /// (EV-B04-BG-2 B12), so a companion's Noise handshake reads its own message 1 and rejects it.
    var echoGateway = false
    /// Instead of the gateway's driver, a connection that never answers: the companion's handshake times out.
    var silentGateway = false
    /// Connections to the echo or silent gateway, or to the stray responder.
    var echoes = 0
    /// A second peripheral that advertises the service, next to the gateway or instead of it: any responder that sends
    /// every unit back (the LT1 echo test of an unpaired gateway, a hostile peer: anything that advertises the public
    /// service UUID, review round 6). A scan reports it before the gateway (unless `portScanRules`).
    var strayAdvertising = false
    /// Connections to the stray responder.
    var strayConnects = 0
    /// The identity (iOS: the CoreBluetooth identifier, derived from the over-the-air address) the stray advertises with
    /// now: "stray" unless a test changes it (a new address, or the paired gateway's own address: review round 7).
    var strayIdentity: () -> String = { "stray" }
    /// The peers the companion's port passes over (`LinkPort.excludeLastPeer(forMs:)`), each until its window ends, as
    /// the iPhone's port keeps them.
    private var passedOver = CentralLinkRules.PassedOver<String>()
    /// Every identity the companion has been connected to.
    private var linkedIdentities: Set<String> = []
    /// The identities passed over now ("gateway", "stray", or another identity of the stray).
    var excluded: Set<String> { linkedIdentities.filter { passedOver.contains($0, nowMs: clock.now) } }
    /// The peer the current scan reported (held, or connected to at once at its report): its identity, and whether that
    /// identity is the stray's.
    private var target: (id: String, stray: Bool) = ("gateway", false)
    /// The identity of the companion's last connection.
    private(set) var lastLinked: String?
    /// The identities the current scan has reported, passed over or not: iOS reports a peripheral once per scan.
    private var reportedIDs: Set<String> = []
    /// The scan follows the iPhone's port in full (review round 7): it runs next to a held peer and a pending connect
    /// (`CentralLinkPort.stopDiscovery`), reports every peer once, the gateway first, and each report does what
    /// `CentralLinkRules.scanResult` says (a newer report replaces a held peer or a pending connect, which keeps the rest
    /// of its start delay). Otherwise a scan reports one peer and ends with the driver's `stopDiscovery`.
    var portScanRules = false
    /// Peripherals iOS restored with a connect pending (ADR-0009 decision 3), each to a peripheral that is gone: the port
    /// takes the first over when it starts looking, and each such connect fails at once. The port carries out
    /// `CentralLinkRules.restoredConnectEnded` as the iPhone's transport does (EV-B04-BG-3 F12).
    var restoredFailing = 0
    /// The restored connects that ended before link up.
    private(set) var restoredEnded = 0
    /// The pending connect is a restored one (`restoredFailing`).
    private var restoredConnect = false
    /// The Bluetooth stack ignores connect start delays: a connect issued with one starts at once.
    var startDelaysIgnored = false
    let gwRec = Recorder()
    let coRec = Recorder()
    let gwPort = FakePort()
    let coPort = FakePort()
    let gwCaps: [SCv1_CapabilityReport] = {
        var r = SCv1_CapabilityReport()
        r.id = .localTransport
        r.state = .prerequisitesPresent
        return [r]
    }()
    var gateway: LinkDriver!
    var companion: LinkDriver!

    init(gwAuth: LinkAuthenticator = DevelopmentNoAuthentication(),
         coAuth: LinkAuthenticator = DevelopmentNoAuthentication(),
         coRenewal: SessionRenewalPolicy? = nil, separateGatewayClock: Bool = false) {
        let caps = gwCaps
        gwClock = separateGatewayClock ? FakeClock() : clock
        gateway = LinkDriver(localRole: .androidGateway, port: gwPort, clock: gwClock,
                             authenticator: gwAuth, appVersion: "0.1.0 (1)",
                             capabilities: { caps }, random: seededRandom(7), restartDiscoveryWhenIdle: true,
                             listener: gwRec)
        companion = LinkDriver(localRole: .iosCompanion, port: coPort, clock: clock,
                               authenticator: coAuth, appVersion: "0.1.0 (1)",
                               random: seededRandom(8), sessionRenewal: coRenewal, listener: coRec)
        gwPort.onStart = { [unowned self] in self.advertising = true; self.advertiseStarts += 1 }
        gwPort.onStop = { [unowned self] in self.advertising = false }
        gwPort.onClose = { [unowned self] in
            self.gwCloseAt.append(self.gwRec.diagnostics.count)
            guard !self.gatewayDisconnectIgnored else { return }
            if self.gwLinkUpTold { // the gateway drops a central that has not subscribed: the companion's link goes
                self.gwLinkUpTold = false
                self.connectPending = false
                self.linkUpPending = false
                self.connectToken += 1
                self.scanning = false // the iPhone's transport ends its scan with a failed connect
                self.net.pending.append { [unowned self] in self.companion.connectFailed() }
            }
            self.breakLink(fromGateway: true)
        }
        // A new scan (the iPhone's transport stops a running scan first): it reports the gateway again.
        coPort.onStart = { [unowned self] in
            self.scanning = true
            self.reportedThisScan = false
            self.connectAsked = false
            self.reportedIDs = []
            if self.restoredFailing > 0 { self.adoptRestored() } // the iPhone's transport takes one over at once
        }
        // As the iPhone's port with `portScanRules`: a transport that holds a peer or connects keeps its scan.
        coPort.onStop = { [unowned self] in if !(self.portScanRules && (self.reportedThisScan || self.connectPending)) { self.scanning = false } }
        coPort.onOpen = { [unowned self] delay in self.issueConnect(delay) }
        coPort.onClose = { [unowned self] in
            self.coCloses += 1
            if self.gwLinkUpTold { // the central goes before it subscribed: a failed connect for the gateway
                self.gwLinkUpTold = false
                self.net.pending.append { [unowned self] in self.gateway.connectFailed() }
            }
            self.connectToken += 1
            self.connectPending = false // a pending connect is cancelled, a link that is up is dropped
            self.connectAsked = false
            self.linkUpPending = false
            self.scanning = false // and, as the iPhone's transport does, its scan ends with it
            self.breakLink(fromGateway: false)
        }
        // As the iPhone's port: the peer of the last connection, by its identity, for its window; readmitted peers are
        // reported again (a scan that only looks starts again: `BLECentralTransport.rescan`).
        coPort.peer = { [unowned self] in self.lastLinked.map { AnyHashable($0) } }
        coPort.onExclude = { [unowned self] forMs in
            if let p = self.lastLinked { self.passedOver.passOver(p, forMs: forMs, nowMs: self.clock.now) }
        }
        coPort.onReadmit = { [unowned self] in
            self.passedOver.readmitAll()
            if self.scanning && !self.reportedThisScan { self.reportedIDs = [] }
        }
    }

    /// The peers that advertise now, in the order a scan reports them: the stray first, then the gateway (with
    /// `portScanRules` the gateway first, so that the stray's report replaces it).
    private var advertisingPeers: [(id: String, stray: Bool)] {
        let gateway: [(id: String, stray: Bool)] = advertising && reachable ? [("gateway", false)] : []
        let stray: [(id: String, stray: Bool)] = strayAdvertising ? [(strayIdentity(), true)] : []
        return portScanRules ? gateway + stray : stray + gateway
    }

    /// One scan report, if one is due; false when none is. A peer passed over is reported and ignored
    /// (`CentralLinkRules.scanResult`, `excluded`): this scan does not report it again, also once its window has ended.
    private func scanReport() -> Bool {
        guard scanning, gwEnd == nil, portScanRules ? !linkUpPending : !reportedThisScan,
              let p = advertisingPeers.first(where: { !reportedIDs.contains($0.id) }) else { return false }
        reportedIDs.insert(p.id)
        let passed = passedOver.contains(p.id, nowMs: clock.now)
        guard portScanRules else {
            if passed { return true }
            reportedThisScan = true
            target = p
            if connectAsked { // the transport connects to it at once and does not report it
                connectAsked = false
                pendConnect(0)
            } else {
                companion.peerFound()
            }
            return true
        }
        let stage: CentralLinkRules.Stage = connectPending ? .connectPending : (reportedThisScan ? .found : .looking)
        switch CentralLinkRules.scanResult(at: stage, samePeripheral: reportedThisScan && p.id == target.id,
                                           connectAsked: connectAsked, excluded: passed) {
        case .connect:
            target = p
            reportedThisScan = true
            connectAsked = false
            pendConnect(0)
        case .holdForConnect:
            target = p
            reportedThisScan = true
            companion.peerFound()
        case .replaceHeld, .replacePendingConnect:
            target = p // a pending connect's delayed start stays: the replacement keeps the rest of the delay
        case .keep, .ignore:
            break
        }
        return true
    }

    /// The companion's `openConnection`: to the gateway its scan reported, or else to the first one it reports.
    private func issueConnect(_ startDelayMs: Int64) {
        coOpens += 1
        if startDelayMs > 0 { startDelays.append(startDelayMs) }
        guard reportedThisScan else {
            connectAsked = true
            return
        }
        pendConnect(startDelayMs)
    }

    /// A pending connect. A start delay is timed by the Bluetooth stack, not by the iPhone's process: here by the
    /// gateway's clock, which runs while the iPhone's is frozen. Reported to the driver as the iPhone's port does
    /// (`connectStarted`).
    private func pendConnect(_ startDelayMs: Int64) {
        connectPending = true
        companion.connectStarted(startDelayMs: startDelayMs)
        connectToken += 1
        let token = connectToken
        if connectsWait { return }
        if startDelayMs > 0 && !startDelaysIgnored {
            _ = gwClock.schedule(afterMs: startDelayMs) { [unowned self] in
                if token == self.connectToken { self.net.pending.append { [unowned self] in self.connect() } }
            }
        } else {
            net.pending.append { [unowned self] in self.connect() }
        }
    }

    private func connect() {
        guard connectPending else { return } // cancelled meanwhile
        connectPending = false
        linkUpPending = false
        connectToken += 1
        connects += 1
        connectTimes.append(gwClock.now)
        let stray = target.stray
        guard stray ? strayAdvertising : (reachable && advertising), !connectsFail else {
            scanning = false // the iPhone's transport ends its scan with a failed connect
            if gwLinkUpTold {
                gwLinkUpTold = false
                gateway.connectFailed()
            }
            companion.connectFailed()
            return
        }
        lastLinked = target.id
        linkedIdentities.insert(target.id)
        if portScanRules { scanning = false } // the link is up: the iPhone's transport ends its scan
        let (g, c) = PipeEnd.pair(net)
        gwEnd = g
        coEnd = c
        if stray || echoGateway || silentGateway {
            echoes += 1
            if stray { strayConnects += 1 }
            if stray || echoGateway { g.onReceive { [weak g] unit in g?.send(unit) } }
            companion.connected(c)
            return
        }
        // The gateway is told of the central's connection (if not at its link up), then of its subscription, just before
        // the central is told.
        if gatewayReportsLinkUp && !gwLinkUpTold { gateway.linkUp() }
        gwLinkUpTold = false
        gwEnds.append(g)
        gateway.connected(g)
        companion.connected(c)
    }

    /// The port holds a connect the driver did not ask for (on the iPhone: a restored pending connect taken over).
    func portConnectsByItself() { connectPending = true }

    /// The port takes a restored pending connect over (`restoredFailing`): reported as found while the driver has not
    /// asked for a connect, else as issued (`CentralLinkPort.phase`). It fails at once.
    private func adoptRestored() {
        restoredFailing -= 1
        restoredConnect = true
        connectPending = true
        connectToken += 1
        let token = connectToken
        if connectAsked { companion.connectStarted(startDelayMs: 0) } else { companion.peerFound() }
        net.pending.append { [unowned self] in self.restoredConnectFails(token) }
    }

    /// As `BLECentralTransport.restoredConnectEnded`: the next restored peripheral, or a new scan whose report the
    /// driver's pending ask connects to at once; only `.fail` reports a failed connect.
    private func restoredConnectFails(_ token: Int) {
        guard token == connectToken, connectPending, restoredConnect else { return }
        connectPending = false
        restoredConnect = false
        switch CentralLinkRules.restoredConnectEnded(restored: true, linkWasUp: false, anotherRestored: restoredFailing > 0) {
        case .adoptNextRestored:
            restoredEnded += 1
            adoptRestored()
        case .rescan:
            restoredEnded += 1
            scanning = true // a new scan: it reports the gateway again
            reportedThisScan = false
            reportedIDs = []
        case .fail:
            scanning = false
            companion.connectFailed()
        }
    }

    /// The pending connect's link comes up (CoreBluetooth `didConnect`); service discovery has not finished.
    func linkUpNow() {
        guard connectPending else { Issue.record("no pending connect"); return } // a failure, not a crash
        linkUpPending = true
        companion.linkUp()
        if gatewayReportsLinkUp && !target.stray && !echoGateway && !silentGateway && !gwLinkUpTold {
            gwLinkUpTold = true // the gateway sees the central's connection now (GattServerTransport STATE_CONNECTED)
            gateway.linkUp()
        }
    }

    /// The gateway answers the pending connect: link up (unless `linkUpFirst` is false), then the connection.
    func answerConnect(linkUpFirst: Bool = true) {
        if linkUpFirst && !linkUpPending { linkUpNow() }
        connect()
    }

    /// The companion waits on something that can wake it: a scan that can still report a peer (one the port does not pass
    /// over), a pending connect (also one with a start delay), or a connection. A scan that has reported the gateway
    /// cannot wake it for that gateway again (a background scan reports a peripheral once).
    var centralHasWork: Bool { (scanning && !reportedThisScan) || connectPending || linkUpPending || coEnd != nil }

    func breakLink(fromGateway: Bool) {
        guard let g = gwEnd, let c = coEnd else { return }
        gwEnd = nil
        coEnd = nil
        if fromGateway {
            net.pending.append { [unowned self] in self.companion.linkLost(c) }
        } else {
            net.pending.append { [unowned self] in self.gateway.linkLost(g) }
        }
    }

    func radioLoss() {
        guard let g = gwEnd, let c = coEnd else { return }
        gwEnd = nil
        coEnd = nil
        g.close()
        c.close()
        gateway.linkLost(g)
        companion.linkLost(c)
    }

    func settle() {
        var guardCount = 0
        while true {
            guardCount += 1
            precondition(guardCount < 10_000, "world did not settle")
            net.pump()
            if scanReport() { continue }
            if net.pending.isEmpty || net.stalled { return }
        }
    }

    func advance(_ ms: Int64) { clock.advance(ms) { settle() } }

    static func ready() -> World {
        let w = World()
        w.gateway.start()
        w.companion.start()
        w.settle()
        return w
    }
}

private func synthetic(_ seq: UInt32) -> (inout SCv1_Envelope) -> Void {
    { e in
        e.protocolMinor = 1
        var b = SCv1_SyntheticEvent()
        b.seq = seq
        b.sentSessionMs = UInt64(seq) * 1_000
        e.syntheticEvent = b
    }
}

private func ping(_ nonce: String) -> (inout SCv1_Envelope) -> Void {
    { e in
        var p = SCv1_Ping()
        p.nonce = Data(nonce.utf8)
        e.ping = p
    }
}

/// The companion's pending-connect refreshes so far (LINK.md 5.1 "Pending work").
private func refreshCount(_ w: World) -> Int { w.coRec.diagnostics.filter { $0.hasPrefix("pending connect refreshed") }.count }

struct LinkDriverTests {
    @Test func bothRolesReachReadyThroughNV1() {
        let w = World.ready()
        let path: [LinkState] = [.discovering, .connecting, .authenticating, .negotiating, .ready]
        #expect(w.coRec.states == path)
        #expect(w.gwRec.states == path)
        // Both builds advertise minor 1 (the catalogue, MESSAGES.md; WS-C wired both apps).
        #expect(ProtocolVersion.minor == 1)
        #expect(w.coRec.ready == .agreed(major: 1, minor: 1, sendMaxRecordBytes: UInt32(ProtocolLimits.maxRecordBytes),
                                         receiveMaxRecordBytes: UInt32(ProtocolLimits.maxRecordBytes)))
        #expect(w.coRec.peerCapabilities == w.gwCaps)
        #expect(w.coRec.authenticated == false, "DevelopmentNoAuthentication is never an authenticated session")
        #expect(w.gwRec.authenticated == false)
        #expect(w.coRec.diagnostics.contains { $0.contains("UNAUTHENTICATED") })
        #expect(!w.advertising)
        #expect(!w.scanning)
    }

    @Test func readyCarriesApplicationEnvelopesAndAnswersPing() {
        let w = World.ready()
        #expect(w.companion.send(.control) { e in
            var h = SCv1_Heartbeat()
            h.sentSessionMs = 5
            e.heartbeat = h
        })
        #expect(w.companion.send(.control, ping("n1")))
        w.settle()
        #expect(w.gwRec.envelopes.isEmpty, "Heartbeat (liveness) and Ping are the driver's, not the app's")
        let pong = w.coRec.envelopes.first
        #expect(w.coRec.envelopes.count == 1)
        #expect(pong?.pong.nonce == Data("n1".utf8))
        #expect(pong?.direction == .gatewayToCompanion)
        #expect(pong?.sequence == 4, "Hello, Capabilities, Ready, then Pong")
    }

    @Test func manyPingsAreAnsweredInOrderAndBulkBodiesAreRefusedPerMessage() {
        let w = World.ready()
        for i in 0..<50 { #expect(w.companion.send(.control, ping("n\(i)"))) }
        w.settle()
        #expect(w.coRec.envelopes.map { String(decoding: $0.pong.nonce, as: UTF8.self) } == (0..<50).map { "n\($0)" })
        #expect(w.companion.send(.bulk, ping("b")))
        w.settle()
        #expect(w.coRec.envelopes.count == 50)
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.diagnostics.contains { $0.contains("BODY_NOT_ALLOWED") })
    }

    // MARK: Liveness (LINK.md 5.1, ADR-0009 decision 4): idle silence is never a failure; probes are bounded

    @Test func anIdleSessionStaysReadyForTenMinutesWithoutRecords() {
        // A suspended iPhone app sends nothing (EV-B04-LIFE-1): the gateway must not end a healthy LE link for that.
        let w = World.ready()
        let gwBefore = w.gwEnd!.sentUnits
        let coBefore = w.coEnd!.sentUnits
        w.advance(600_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(!w.coRec.states.contains(.degraded) && !w.gwRec.states.contains(.degraded))
        #expect(w.gwEnd!.sentUnits == gwBefore, "no heartbeat, no ping: nobody requires one")
        #expect(w.coEnd!.sentUnits == coBefore)
        #expect(w.coRec.readyCount == 1)
        #expect(!w.gwRec.diagnostics.contains { $0.contains("quality dropped") })
    }

    @Test func anUnansweredProbeDegradesThenReconnects() {
        let w = World.ready()
        w.net.blackHole = true
        w.gateway.probe()
        w.advance(Int64(LinkPolicy.probeReplyMs - 1))
        #expect(w.gateway.state == .ready, "the Pong is not late yet")
        w.advance(1)
        #expect(w.gateway.state == .degraded)
        #expect(w.gwRec.diagnostics.contains("no Pong within \(LinkPolicy.probeReplyMs) ms: link quality dropped"))
        #expect(w.gwRec.indications.last == LinkIndication.degraded)
        #expect(w.companion.state == .ready, "the companion judges nothing it did not ask for")
        w.advance(Int64(LinkPolicy.degradedGraceMs))
        #expect(w.gwRec.states.contains(.reconnecting))
        w.net.blackHole = false
        w.radioLoss() // the companion learns of the loss from the LE link (here: the radio drops it)
        w.advance(30_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.readyCount == 2)
        #expect(w.coRec.readyCount == 2)
    }

    @Test func anAcknowledgedEventThatIsAnsweredStaysReady() {
        let w = World.ready()
        for seq in 1...3 {
            #expect(w.gateway.sendAcknowledged(.control, synthetic(UInt32(seq))))
            w.settle()
            w.advance(300_000) // long silences between events
        }
        #expect(w.coRec.envelopes.map(\.syntheticEvent.seq) == [1, 2, 3], "each event reached the app once")
        #expect(w.gwRec.envelopes.isEmpty, "the probes' Pongs are consumed by the driver")
        #expect(w.gateway.state == .ready)
        #expect(w.companion.state == .ready)
        #expect(!w.gwRec.states.contains(.degraded))
        #expect(w.gwRec.readyCount == 1)
    }

    @Test func anAcknowledgedEventThatIsNotAnsweredDegrades() {
        let w = World.ready()
        w.net.blackHole = true
        #expect(w.gateway.sendAcknowledged(.control, synthetic(1)))
        w.advance(Int64(LinkPolicy.probeReplyMs))
        #expect(w.gateway.state == .degraded)
        w.advance(Int64(LinkPolicy.degradedGraceMs))
        #expect(w.gateway.state == .reconnecting)
    }

    @Test func anAcknowledgedEventIsNotSentBeforeReady() {
        let w = World()
        #expect(!w.gateway.sendAcknowledged(.control, synthetic(1)))
    }

    @Test func aStalledLinkRecoversWithoutReconnecting() {
        let w = World.ready()
        w.net.stalled = true
        w.gateway.probe()
        w.advance(Int64(LinkPolicy.probeReplyMs + 1_000))
        #expect(w.gateway.state == .degraded)
        w.net.stalled = false
        w.settle()
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.readyCount == 1, "the same session continues")
        #expect(w.gwRec.diagnostics.contains("record received: link quality recovered"))
        #expect(w.coRec.envelopes.isEmpty && w.gwRec.envelopes.isEmpty, "probe Pongs are consumed by the driver")
        w.advance(60_000)
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.readyCount == 1)
    }

    @Test func aLateTimerAfterASuspensionDoesNotDegrade() {
        // TEST_RESULTS #87: a paused process's overdue check ran before the peer's queued records. A probe deadline
        // that runs late gives the Pong a new window instead of counting the pause as a failure.
        let w = World.ready()
        w.net.stalled = true
        w.gateway.probe()
        w.clock.jump(Int64(LinkPolicy.probeReplyMs + 10_000))
        w.advance(0) // the overdue deadline runs first, the Pong still queued
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.diagnostics.contains { $0.hasPrefix("probe deadline ran") })
        w.net.stalled = false
        w.settle()
        w.advance(60_000)
        #expect(w.gateway.state == .ready)
        #expect(w.companion.state == .ready)
        #expect(w.gwRec.readyCount == 1)
        #expect(!w.gwRec.diagnostics.contains { $0.contains("quality dropped") })
    }

    @Test func aLateProbeDeadlineStillCatchesADeadPeer() {
        let w = World.ready()
        w.net.blackHole = true
        w.gateway.probe()
        w.clock.jump(Int64(LinkPolicy.probeReplyMs + 10_000))
        w.advance(0)
        #expect(w.gateway.state == .ready)
        w.advance(Int64(LinkPolicy.probeReplyMs))
        #expect(w.gateway.state == .degraded)
        w.advance(Int64(LinkPolicy.degradedGraceMs))
        #expect(w.gateway.state == .reconnecting)
    }

    @Test func aLateGraceTimerAfterASuspensionWaitsForThePeer() {
        let w = World.ready()
        w.net.stalled = true
        w.gateway.probe()
        w.advance(Int64(LinkPolicy.probeReplyMs))
        #expect(w.gateway.state == .degraded)
        w.clock.jump(Int64(LinkPolicy.degradedGraceMs + 10_000))
        w.advance(0)
        #expect(w.gateway.state == .degraded, "a grace that ran out while this side was paused is extended")
        #expect(w.gwRec.diagnostics.contains { $0.hasPrefix("DEGRADED timer ran") })
        w.net.stalled = false
        w.settle()
        #expect(w.gateway.state == .ready)
        #expect(w.gwRec.readyCount == 1)
    }

    @Test func aLateReconnectAttemptTimerDoesNotUseUpTheAttempts() {
        // ADR-0009 decision 5: suspended time is never counted as failed attempts.
        let w = World.ready()
        w.reachable = false
        w.radioLoss()
        w.advance(1_000) // attempt 1 is running: scanning, nothing found
        #expect(w.companion.state == .reconnecting)
        for _ in 0..<10 {
            w.clock.jump(Int64(LinkPolicy.connectTimeoutMs + 60_000))
            w.advance(0)
        }
        #expect(w.companion.state == .reconnecting)
        #expect(w.coRec.diagnostics.contains { $0.contains("timer ran") && $0.hasSuffix("the attempt continues") })
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("reconnect attempt 2/") }, "still the first attempt")
        w.reachable = true
        w.advance(30_000)
        #expect(w.companion.state == .ready)
    }

    @Test func aRecordOfAnOlderConnectionIsDroppedAfterAReconnect() {
        // Epoch guard (LINK.md 3): a reconnected link never accepts what an older connection carries.
        let w = World.ready()
        let oldGw = w.gwEnd!
        let oldCo = w.coEnd!
        let before = oldGw.log.count
        #expect(w.gateway.send(.control, synthetic(7)))
        let eventUnits = Array(oldGw.log.dropFirst(before))
        w.settle()
        #expect(w.coRec.envelopes.count == 1)
        w.radioLoss()
        w.advance(1_000)
        #expect(w.companion.state == .ready)
        // The old connection delivers its record once more (a late callback of a superseded transport).
        oldGw.closed = false
        oldCo.closed = false
        for u in eventUnits { oldGw.send(u) }
        w.settle()
        #expect(w.coRec.envelopes.count == 1, "nothing of the old connection reaches the app")
        #expect(w.companion.state == .ready)
        #expect(w.coRec.readyCount == 2)
    }

    @Test func aNewConnectionAlwaysRunsANewHandshake() {
        // ADR-0009 decision 3 / 4: a restored or reconnected BLE link is never a valid session.
        let gwAuth = CountingClose()
        let coAuth = CountingClose()
        let w = World(gwAuth: gwAuth, coAuth: coAuth)
        w.gateway.start()
        w.companion.start()
        w.settle()
        for _ in 0..<3 {
            w.radioLoss()
            w.advance(30_000)
            #expect(w.companion.state == .ready)
            #expect(w.gateway.state == .ready)
        }
        // Every READY came from its own handshake (a refused connection may add one more), and every older session's
        // keys were freed once.
        #expect(w.coRec.readyCount == 4 && w.gwRec.readyCount == 4)
        #expect(coAuth.made >= 4 && gwAuth.made >= 4)
        #expect(coAuth.closes == Array(1..<coAuth.made), "each old session's keys were freed")
        let made = coAuth.made
        // A connection that turns up while a session runs (e.g. a restored peripheral) is closed, not adopted.
        let stray = PipeEnd(w.net)
        w.companion.connected(stray)
        w.settle()
        #expect(stray.closed)
        #expect(coAuth.made == made)
        #expect(w.companion.state == .ready)
    }

    @Test func sendBeforeReadyIsRefused() {
        let w = World()
        #expect(!w.companion.send(.control, ping("x")))
    }

    @Test func radioLossReconnectsWithAFreshSession() {
        let w = World.ready()
        w.radioLoss()
        #expect(w.companion.state == .reconnecting)
        #expect(w.gateway.state == .reconnecting)
        w.advance(1_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(w.coRec.readyCount == 2)
        #expect(w.gwRec.readyCount == 2)
        #expect(w.companion.send(.control, ping("x")))
        w.settle()
        #expect(w.coRec.envelopes.last?.sequence == 4)
    }

    @Test func gatewayUserDisconnectStopsTheCompanion() {
        let w = World.ready()
        w.gateway.stop()
        w.settle()
        #expect(w.companion.state == .disconnected)
        #expect(w.gateway.state == .disconnected)
        #expect(!w.advertising)
    }

    @Test func closeSessionEndsTheSessionOnBothSidesEvenWhenTheRadioLinkStays() {
        let w = World.ready()
        w.gatewayDisconnectIgnored = true
        let old = w.gwEnd!
        w.gateway.closeSession()
        w.settle()
        // The gateway stopped using the old connection at once; its Close told the companion, which dropped the
        // session instead of keeping it alive with Pings that the gateway would no longer answer.
        #expect(old.closed)
        #expect(w.gwRec.diagnostics.contains("session closed by this side"))
        #expect(w.coRec.diagnostics.contains { $0.contains("peer closed: shutdown") })
        #expect(w.companion.state == .reconnecting)
        // A fresh session follows (here the world authenticates nobody; with Noise the gateway decides, PAIRING.md 8).
        w.advance(1_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(w.coRec.readyCount == 2)
        #expect(w.gwRec.readyCount == 2)
    }

    @Test func closeSessionWithoutAConnectionDoesNothing() {
        let w = World()
        w.gateway.start()
        w.settle()
        w.gateway.closeSession()
        w.settle()
        #expect(w.gateway.state == .discovering)
        #expect(!w.gwRec.diagnostics.contains("session closed by this side"))
    }

    @Test func companionUserDisconnectLeavesTheGatewayAdvertising() {
        let w = World.ready()
        w.companion.stop()
        w.settle()
        #expect(w.companion.state == .disconnected)
        #expect(w.gateway.state == .discovering)
        #expect(w.advertising)
        #expect(w.gwRec.diagnostics.contains { $0.contains("userDisconnect") })
    }

    @Test func reconnectGivesUpAfterSixAttemptsAndTheGatewayKeepsWaiting() {
        let w = World.ready()
        w.reachable = false
        w.radioLoss()
        w.advance(6 * (20_000 + 10_000))
        #expect(w.companion.state == .disconnected)
        let tries = w.coRec.diagnostics.filter { $0.hasPrefix("reconnect attempt") && $0.contains(" in ") }.count
        #expect(tries == LinkPolicy.reconnectMaxAttempts)
        #expect(w.gwRec.states.contains(.disconnected))
        #expect(w.gateway.state == .discovering, "restartDiscoveryWhenIdle re-advertises after exhaustion")
        w.reachable = true
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
    }

    @Test func discoveryTimeoutStopsTheCompanionButNotTheGateway() {
        let w = World()
        w.companion.start()
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs))
        #expect(w.companion.state == .disconnected)
        #expect(!w.scanning)
        w.gateway.start()
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) * 3)
        #expect(w.gateway.state == .discovering)
        #expect(w.advertiseStarts == 4)
    }

    @Test func staleLinkLossFromAnOlderConnectionIsIgnored() {
        let w = World.ready()
        let old = w.coEnd!
        w.radioLoss()
        w.advance(1_000)
        #expect(w.companion.state == .ready)
        w.companion.linkLost(old)
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(w.coRec.diagnostics.contains { $0.contains("superseded") })
    }

    @Test func revokeErasesTrustAndIsTerminal() {
        let w = World.ready()
        w.gateway.revoke()
        w.settle()
        #expect(w.gateway.state == .revoked)
        #expect(w.gwPort.erased == 1)
        #expect(w.companion.state == .reconnecting)
    }

    @Test func backoffDoublesUpToTheCapWithBoundedJitter() {
        #expect((1...8).map { ReconnectBackoff.delayMs(attempt: $0, unitRandom: 0.5) }
                == [500, 1_000, 2_000, 4_000, 8_000, 16_000, 16_000, 16_000])
        #expect(ReconnectBackoff.delayMs(attempt: 1, unitRandom: 0.0) == 375)
        #expect(ReconnectBackoff.delayMs(attempt: 1, unitRandom: 1.0) == 625)
        #expect(ReconnectBackoff.delayMs(attempt: 6, unitRandom: 1.0) == 20_000)
        #expect(ReconnectBackoff.delayMs(attempt: 1000, unitRandom: 0.5) == 16_000)
    }
    // MARK: Pending work of the central (LINK.md 5.1 "Pending work"; EV-B04-BG-1 B9)

    @Test func aPendingConnectHasNoDeadlineBeforeTheLinkIsUp() {
        // B9: CONNECTING's timer, armed on entry, fired about 9.7 s late and moved the driver to RECONNECTING; it cancelled
        // nothing, and the connect stayed pending without completing until the owner opened the app (at least
        // about 20 s, most likely about 38 s).
        let w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .connecting)
        #expect(w.connectPending)
        w.advance(10 * 60_000) // ten minutes in which the gateway does not answer
        w.clock.jump(Int64(LinkPolicy.connectTimeoutMs) + 60_000) // and a suspension
        w.advance(0)
        #expect(w.companion.state == .connecting, "waiting for the peer is not a failure")
        #expect(w.connectPending, "a connect is still pending")
        #expect(w.coRec.states == [.discovering, .connecting])
        #expect(!w.coRec.diagnostics.contains { $0.contains("on timeout") })
        // It was only re-issued, once per discovery window (aStuckPendingConnectIsRefreshedNotFailed).
        #expect(refreshCount(w) >= 20)
        #expect(w.coCloses == refreshCount(w), "each cancel was a refresh, none a failure")
        // The gateway answers: link up, service discovery and subscribing, then a new handshake.
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("link up: service discovery and subscribing within") })
        #expect(w.coRec.states == [.discovering, .connecting, .authenticating, .negotiating, .ready])
    }

    @Test func gattSetupAfterLinkUpStillTimesOut() {
        let w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.linkUpNow() // the link is up; service discovery never finishes
        w.settle()
        w.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(w.companion.state == .connecting)
        w.reachable = false // the back-off's scan finds nothing at first
        w.advance(1)
        #expect(w.companion.state == .reconnecting)
        #expect(w.coRec.diagnostics.contains("CONNECTING -> RECONNECTING on timeout"))
        #expect(!w.connectPending && !w.linkUpPending && w.coCloses == 1, "the stalled link was dropped")
        #expect(w.scanning, "the back-off keeps the scan running")
        // After a failed connection the back-off is a pause: the scan finds the gateway, and the connect is pending at once
        // with a start delay until the back-off ends, timed by the Bluetooth stack (a pending connect can wake the iPhone).
        w.reachable = true
        w.settle()
        #expect(w.connectPending)
        #expect(w.coRec.diagnostics.last?.hasPrefix(
            "reconnect attempt 1: peer found during the back-off after 1 failed connection(s): connecting, the connect starts when the back-off ends, in ") == true)
        #expect(w.startDelays.count == 1 && (375...625).contains(w.startDelays.first ?? 0), "attempt 1's back-off: \(w.startDelays)")
        let opens = w.coOpens
        w.advance(1_000) // attempt 1's back-off is at most 625 ms
        #expect(w.connectPending && w.coOpens == opens, "the same connect: the back-off's timer began nothing")
        // In an attempt the limit is bounded too, and a late limit is not extended: it bounds an exchange in flight.
        w.linkUpNow()
        w.settle()
        w.clock.jump(Int64(LinkPolicy.gattSetupTimeoutMs) + 10_000)
        w.reachable = false
        w.advance(0)
        #expect(w.coRec.diagnostics.contains { $0.hasSuffix(": service discovery and subscribing timed out") })
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: GATT setup limit fired 10000 ms late"), "said once (option E)")
        #expect(w.companion.state == .reconnecting)
        #expect(!w.connectPending && !w.linkUpPending && w.coCloses == 2)
        #expect(w.scanning)
        // The handshake phases keep their own timeouts (silentPeerTimesOutIntoReconnect, the Noise tests).
    }

    @Test func theCentralNeverWaitsWithNothingPending() {
        let w = World()
        // As LinkSessionModel does for the stored pairing: DISCONNECTED starts discovery again.
        w.coRec.onState = { [unowned w] s in if s == .disconnected { w.companion.start() } }
        var gaps: [String] = []
        func check(_ step: String) {
            let s = w.companion.state
            if (s == .discovering || s == .connecting || s == .reconnecting) && !w.centralHasWork {
                gaps.append("\(step): \(s.rawValue) at \(w.clock.now) ms")
            }
        }
        func run(_ ms: Int64, _ step: String) {
            w.clock.advance(ms) { w.settle(); check(step) }
            check(step)
        }
        // DISCOVERING with no gateway, through discovery timeouts and a suspension.
        w.companion.start()
        w.settle()
        check("start")
        run(Int64(LinkPolicy.discoveryTimeoutMs) * 2 + 1_000, "discovering")
        w.clock.jump(120_000)
        run(0, "discovering after a jump")
        // CONNECTING: the gateway appears and does not answer the connect (it is re-issued meanwhile).
        w.connectsWait = true
        w.gateway.start()
        w.settle()
        #expect(w.companion.state == .connecting)
        run(5 * 60_000, "connect pending")
        // Link up, then service discovery stalls: the connect limit ends it; the paced back-off's attempt connects.
        w.linkUpNow()
        run(Int64(LinkPolicy.gattSetupTimeoutMs) + 1_000, "gatt stall")
        #expect(w.companion.state == .reconnecting)
        // A connect that fails (the gateway went out of range at that moment).
        w.reachable = false
        w.answerConnect(linkUpFirst: false)
        w.settle()
        check("connect failed")
        // Attempts that find nothing, suspensions, exhausted attempts, DISCONNECTED and discovery again.
        for i in 0..<12 {
            run(7_000, "attempts \(i)")
            if i % 3 == 0 {
                w.clock.jump(45_000)
                run(0, "jump \(i)")
            }
        }
        #expect(w.coRec.states.contains(.disconnected), "attempts were exhausted at least once")
        // The gateway is back and answers: READY.
        w.reachable = true
        w.connectsWait = false
        run(60_000, "back")
        #expect(w.companion.state == .ready)
        #expect(gaps.isEmpty, "waited with nothing pending: \(gaps)")
        // A stop while a connect is pending leaves nothing pending.
        w.coRec.onState = nil
        w.connectsWait = true
        w.radioLoss()
        w.gateway.stop() // the gateway advertises again at once (a restart of its session)
        w.gateway.start()
        w.settle()
        #expect(w.connectPending, "the back-off's scan found the gateway: a connect is pending")
        w.companion.stop()
        w.settle()
        #expect(!w.connectPending && !w.scanning)
    }

    @Test func aDiscoveryDuringBackoffStartsTheNextAttempt() {
        let w = World.ready()
        w.reachable = false
        w.radioLoss()
        var guardSteps = 0
        while !w.coRec.diagnostics.contains(where: { $0.hasPrefix("reconnect attempt 3/") }) {
            guardSteps += 1
            if guardSteps >= 1_000 { Issue.record("attempt 3 was never scheduled"); return }
            w.advance(100)
        }
        #expect(w.companion.state == .reconnecting)
        #expect(w.scanning, "the back-off scans")
        let t0 = w.clock.now
        w.gateway.stop() // the gateway advertises again (here: a restart of its session)
        w.gateway.start()
        w.reachable = true
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(w.clock.now == t0, "no timer was needed")
        #expect(w.coRec.diagnostics.contains("reconnect attempt 3: peer found during the back-off, the attempt starts now"))
        w.advance(60_000)
        #expect(w.companion.state == .ready)
        #expect(w.coRec.readyCount == 2, "the back-off timer started no second attempt")
    }

    @Test func aGatewayWhoseConnectsFailIsStillPaced() {
        // The gateway advertises, but every connect to it fails: after a failed connection a discovery during the
        // back-off does not skip it, so the attempts stay paced, also across rounds (DISCONNECTED, discovery again).
        let w = World()
        w.connectsFail = true
        var rounds = 0
        w.coRec.onState = { [unowned w] s in
            // As LinkSessionModel does for the stored pairing; bounded, so that a driver without pacing still settles.
            guard s == .disconnected, w.coOpens < 400 else { return }
            rounds += 1
            w.companion.start()
        }
        w.gateway.start()
        w.companion.start()
        w.settle()
        let minutes: Int64 = 5
        w.advance(minutes * 60_000)
        let quickestRoundMs = (1...LinkPolicy.reconnectMaxAttempts)
            .map { ReconnectBackoff.delayMs(attempt: $0, unitRandom: 0) }.reduce(0, +)
        let connectsPerRound = 1 + LinkPolicy.reconnectMaxAttempts
        let pacedMax = (Int(minutes * 60_000 / quickestRoundMs) + 1) * connectsPerRound
        #expect(rounds >= 2, "the attempts were used up and discovery ran again")
        #expect(w.coOpens >= rounds * connectsPerRound)
        #expect(w.coOpens <= pacedMax, "\(w.coOpens) connects in \(minutes) min; paced, at most \(pacedMax)")
        #expect(w.connects <= pacedMax, "\(w.connects) connects reached the gateway in \(minutes) min; at most \(pacedMax)")
        #expect(w.coRec.diagnostics.contains { $0.contains("connecting, the connect starts when the back-off ends, in ") })
        #expect(!w.coRec.diagnostics.contains { $0.hasSuffix("peer found during the back-off, the attempt starts now") })
        #expect(w.startDelays.count >= rounds && w.startDelays.allSatisfy { (1...20_000).contains($0) },
                "each paced connect waits its back-off")
    }

    @Test func aConnectThatFailsInAnAttemptPacesTheNextOne() {
        // After a lost session the first discovery during the back-off starts the attempt at once; once a connect of
        // an attempt has failed, the next back-off is a pause, although the gateway is in sight: the next connect is
        // pending at once (it can wake a suspended iPhone), and the Bluetooth stack starts it when the back-off ends.
        let w = World.ready()
        let opens = w.coOpens
        let connects = w.connects
        w.connectsFail = true
        w.radioLoss()
        w.gateway.stop() // the gateway advertises again at once (a restart of its session)
        w.gateway.start()
        w.settle()
        let failedAt = w.clock.now
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: peer found during the back-off, the attempt starts now"))
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: connect failed"))
        let paced = w.coRec.diagnostics.last ?? ""
        #expect(paced.hasPrefix(
            "reconnect attempt 2: peer found during the back-off after 1 failed connection(s): connecting, the connect starts when the back-off ends, in "),
            "\(paced)")
        guard w.startDelays.count == 1, let delay = w.startDelays.first else {
            Issue.record("one paced connect expected: \(w.startDelays)")
            return
        }
        #expect((750...1_250).contains(delay), "attempt 2's back-off: \(delay) ms")
        #expect(paced.hasSuffix(", in \(delay) ms"), "\(paced)")
        #expect(w.coOpens == opens + 2 && w.connectPending && w.connects == connects + 1, "pending, not started yet")
        w.connectsFail = false
        w.advance(delay - 1)
        #expect(w.connects == connects + 1, "the connect does not start before the back-off ends")
        w.advance(1)
        #expect(w.connectTimes.last == failedAt + delay, "it starts when the back-off ends")
        #expect(w.coOpens == opens + 2)
        #expect(w.companion.state == .ready && w.gateway.state == .ready)
    }

    @Test func aFrozenClockAfterAFailedConnectStillReconnects() {
        // After a connect that failed once the gateway was found, the next connect is paced. The iPhone may sleep then:
        // its clock stops, so no timer of its driver fires, and its scan has already reported the gateway once. The
        // paced connect is pending at once, and the Bluetooth stack starts it (here: on the gateway's clock).
        let w = World(separateGatewayClock: true)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        w.connectsFail = true // the gateway's session restarts, and connects to it fail for a while
        w.radioLoss()
        w.gateway.stop()
        w.gateway.start()
        w.settle() // attempt 1 starts at once on the discovery and its connect fails; attempt 2's scan finds the gateway
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: connect failed"))
        #expect(w.connectPending && w.centralHasWork, "attempt 2's paced connect is pending")
        w.connectsFail = false
        let frozen = w.clock.now
        w.gwClock.advance(10 * 60_000) { w.settle() }
        #expect(w.companion.state == .ready, "the paced connect completed while the iPhone's clock stood still")
        #expect(w.gateway.state == .ready)
        #expect(w.clock.now == frozen)
        #expect(w.coRec.readyCount == 2)

        // Five failed connects with the iPhone awake, then attempt 6's long pause (12-20 s): the iPhone runs ~10 s after
        // its last Bluetooth event and is suspended before the back-off ends; the gateway is fine by then.
        let v = World(separateGatewayClock: true)
        v.gateway.start()
        v.companion.start()
        v.settle()
        v.connectsFail = true
        v.radioLoss()
        v.gateway.stop()
        v.gateway.start()
        v.settle()
        func bothAwake(_ ms: Int64) {
            var left = ms
            while left > 0 {
                v.clock.advance(50) { v.settle() }
                v.gwClock.advance(50) { v.settle() }
                left -= 50
            }
        }
        var steps = 0
        while !v.coRec.diagnostics.contains(where: {
            $0.hasPrefix("reconnect attempt 6: peer found during the back-off after 5 failed connection(s)") }) {
            steps += 1
            if steps >= 10_000 { Issue.record("attempt 6 was never paced"); return }
            bothAwake(50)
        }
        #expect(v.connectPending && (v.startDelays.last ?? 0) >= 12_000, "attempt 6's paced connect: \(v.startDelays)")
        v.connectsFail = false
        let opens = v.coOpens
        bothAwake(10_000) // the ~10 s the iPhone runs after a Bluetooth event: the back-off has not ended yet
        #expect(v.companion.state == .reconnecting)
        let suspendedAt = v.clock.now
        v.gwClock.advance(60 * 60_000) { v.settle() } // suspended; the gateway goes on
        #expect(v.companion.state == .ready, "the paced connect completed while the iPhone was suspended")
        #expect(v.clock.now == suspendedAt)
        #expect(v.coOpens == opens, "no new connect was needed: the pending one completed")
    }

    @Test func aPacedConnectIsReissuedAtOnceWhenTheAppComesToTheFront() {
        // The owner opens the app during the pause after a failed connect: the paced connect is re-issued at once, without
        // the rest of its delay (refreshPendingConnect, as on willEnterForeground).
        let w = World.ready()
        w.connectsFail = true
        w.radioLoss()
        w.gateway.stop()
        w.gateway.start()
        w.settle()
        #expect(w.connectPending && w.startDelays.count == 1)
        let connects = w.connects
        w.connectsFail = false
        w.companion.refreshPendingConnect()
        w.settle()
        #expect(w.coRec.diagnostics.contains("pending connect refreshed (asked by the app): scanning and connecting again, not a failure"))
        #expect(w.companion.state == .ready, "re-issued without the delay")
        #expect(w.connects == connects + 1)
        w.advance(60_000)
        #expect(w.connects == connects + 1, "the cancelled delayed start started nothing")
        #expect(w.companion.state == .ready)
    }

    @Test func anAttemptStartedByItsTimerHasNoDeadlineOnceThePeerIsFound() {
        let w = World.ready()
        w.reachable = false
        w.radioLoss()
        w.advance(1_000) // attempt 1's back-off (at most 625 ms) ends: the attempt scans and finds nothing yet
        #expect(w.companion.state == .reconnecting)
        w.connectsWait = true
        w.reachable = true
        w.settle() // the attempt's scan finds the gateway: a pending connect
        #expect(w.connectPending)
        #expect(!w.coRec.diagnostics.contains { $0.contains("during the back-off") }, "the timer began this attempt")
        let closes = w.coCloses
        w.advance(Int64(LinkPolicy.connectTimeoutMs) + 5_000) // past the attempt's scan window
        w.clock.jump(5_000) // and a suspension, all within one discovery window
        w.advance(0)
        #expect(w.companion.state == .reconnecting)
        #expect(w.connectPending && w.coCloses == closes, "the connect is still pending")
        #expect(!w.coRec.diagnostics.contains { $0.hasSuffix(": attempt timed out") })
        // After a discovery window it is re-issued: not a failure, the same attempt.
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs))
        #expect(refreshCount(w) == 1 && w.coCloses == closes + 1 && w.connectPending)
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("reconnect attempt 2/") })
        // The gateway answers (it advertises again for that).
        w.gateway.stop()
        w.gateway.start()
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .ready && w.gateway.state == .ready)
    }

    @Test func aStuckPendingConnectIsRefreshedNotFailed() {
        // B9: a connect stayed pending at least about 20 s (most likely about 38 s) while the gateway
        // advertised; a new one completed 0.26 s after the app was opened. A pending connect is re-issued when the app
        // comes to the front, and after a discovery window.
        let w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .connecting)
        w.companion.refreshPendingConnect() // the app came to the front
        w.settle()
        #expect(w.coRec.diagnostics.contains("pending connect refreshed (asked by the app): scanning and connecting again, not a failure"))
        #expect(w.coCloses == 1 && w.connectPending && w.scanning && w.companion.state == .connecting)
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) - 1)
        #expect(w.coCloses == 1)
        w.advance(1)
        #expect(w.coCloses == 2 && w.connectPending, "re-issued after a discovery window without link up")
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("pending connect refreshed (no link up within") })
        #expect(w.coRec.states == [.discovering, .connecting], "neither a failure nor an attempt")
        // Once the link is up there is nothing to re-issue: the GATT setup limit runs instead.
        w.linkUpNow()
        w.settle()
        w.companion.refreshPendingConnect()
        w.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(w.coCloses == 2)
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .ready)
        w.companion.refreshPendingConnect() // READY: nothing to re-issue
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs))
        #expect(w.coCloses == 2 && w.companion.state == .ready)
    }

    @Test func anOverdueRefreshLetsAQueuedLinkUpGoFirst() {
        // The app is suspended past the refresh's due time while the gateway accepts the pending connect: the didConnect
        // that wakes the app can be queued behind the overdue refresh timer. The refresh waits one turn, so the link up
        // goes first and the completed connection is kept; with nothing queued behind it, it refreshes in that turn.
        let pause = Int64(LinkPolicy.discoveryTimeoutMs + LinkPolicy.checkIntervalMs) + 1_000
        let w = World(separateGatewayClock: true)
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .connecting && w.connectPending)
        w.clock.jump(pause)
        var answered = false
        w.clock.advance(0) { // the overdue timer runs, then what CoreBluetooth queued behind it
            if !answered && w.connectPending && w.coRec.diagnostics.contains(where: { $0.hasPrefix("refresh timer ran") }) {
                answered = true
                w.answerConnect()
            }
            w.settle()
        }
        #expect(w.coRec.diagnostics.contains("refresh timer ran 6000 ms late: this side was paused, a link up queued behind it goes first"))
        #expect(answered && refreshCount(w) == 0 && w.coCloses == 0, "the completed connection was not cancelled")
        #expect(w.companion.state == .ready && w.connects == 1)

        let v = World(separateGatewayClock: true)
        v.connectsWait = true
        v.gateway.start()
        v.companion.start()
        v.settle()
        v.clock.jump(pause)
        v.clock.advance(0) { v.settle() }
        #expect(refreshCount(v) == 1 && v.coCloses == 1 && v.connectPending, "refreshed in the same wake, not a new wait")
        #expect(v.clock.now == pause && v.companion.state == .connecting)
    }

    @Test func aScanReportThatWakesTheAppStartsAConnectTheRefreshKeeps() {
        // Round 4 of the review: after a refresh the iPhone's new transport only scans, and issues the connect at its
        // scan's first report. That report can come late and wake the app with the refresh timer overdue, queued after the
        // timer or before it. The refresh window counts from the connect the port issued (connectStarted), so the
        // refresh neither cancels that connect one turn later nor at once, in either order.
        for reportFirst in [false, true] {
            let w = World(separateGatewayClock: true)
            w.connectsWait = true
            w.gateway.start()
            w.companion.start()
            w.settle()
            #expect(w.companion.state == .connecting && w.connectPending)
            w.reachable = false // the new scan does not report the gateway yet
            w.advance(Int64(LinkPolicy.discoveryTimeoutMs))
            #expect(refreshCount(w) == 1 && w.connectAsked && !w.connectPending, "refreshed: the new transport only scans")
            w.clock.jump(Int64(LinkPolicy.discoveryTimeoutMs) + 10_000) // suspended: the refresh timer is 10 s overdue
            var reported = false
            func report() { // the scan's first report: the transport connects at once (connectsWait: no answer yet)
                if !reported {
                    reported = true
                    w.reachable = true
                    w.settle()
                }
            }
            if reportFirst { report() }
            w.clock.advance(0) { report() } // the overdue timer first: the report was queued behind it
            #expect(reported && w.connectPending, "report first \(reportFirst): the connect issued at the report")
            #expect(refreshCount(w) == 1 && w.coCloses == 1, "report first \(reportFirst): not cancelled by the refresh")
            #expect(w.coRec.diagnostics.contains { $0.hasPrefix("refresh timer ran") } == !reportFirst,
                    "the overdue timer ran only when it was queued first")
            w.answerConnect()
            w.settle()
            #expect(w.companion.state == .ready && w.gateway.state == .ready && w.connects == 1)
        }
    }

    @Test func aConnectIssuedLateInTheWindowGetsAWholeWindow() {
        // Round 4: the scan reports 29.5 s after a refresh while the app runs; the connect it starts is not refreshed
        // 0.5 s later, but one discovery window after it started (after its start delay, for a connect that keeps the
        // rest of one when it replaces a paced connect).
        let w = World(separateGatewayClock: true)
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.reachable = false
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs)) // refreshed; the new scan has not reported yet
        #expect(refreshCount(w) == 1 && w.connectAsked)
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) - 500)
        w.reachable = true
        w.settle() // the scan reports: the connect starts
        #expect(w.connectPending && refreshCount(w) == 1)
        w.advance(1_000) // the window armed at the refresh would have ended 0.5 s after the connect started
        #expect(refreshCount(w) == 1 && w.coCloses == 1 && w.connectPending, "a connect 0.5 s old is not refreshed")
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) - 1_001)
        #expect(refreshCount(w) == 1)
        w.advance(1)
        #expect(refreshCount(w) == 2 && w.connectPending, "refreshed one discovery window after the connect started")
        // A connect that replaces the pending one and keeps 10 s of a start delay: its window starts after the delay.
        w.companion.connectStarted(startDelayMs: 10_000)
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) + 10_000 - 1)
        #expect(refreshCount(w) == 2, "not before its start delay and one window")
        w.advance(1)
        #expect(refreshCount(w) == 3)
        // Without a pending connect a report changes nothing.
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .ready)
        w.companion.connectStarted(startDelayMs: 0)
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs) * 2)
        #expect(refreshCount(w) == 3 && w.companion.state == .ready)
    }

    @Test func aRefreshTimerAtMostFiveSecondsLateLetsAQueuedLinkUpGoFirst() {
        // Round 4: the driver's clock (iOS: uptime) stops while the phone sleeps, so a timer that ran on time or at most
        // check_interval_ms late says nothing about a suspension: the didConnect that woke the app can still be queued
        // behind it. Every timer-driven refresh waits one turn, so the link up goes first and the connection is kept.
        for late: Int64 in [0, 1, 3_000, Int64(LinkPolicy.checkIntervalMs)] {
            let w = World(separateGatewayClock: true)
            w.connectsWait = true
            w.gateway.start()
            w.companion.start()
            w.settle()
            w.clock.jump(Int64(LinkPolicy.discoveryTimeoutMs) + late)
            var answered = false
            w.clock.advance(0) { // the refresh timer runs, then what CoreBluetooth queued behind it
                if !answered && w.connectPending {
                    answered = true
                    w.answerConnect()
                }
                w.settle()
            }
            #expect(answered && refreshCount(w) == 0 && w.coCloses == 0, "\(late) ms late: the completed connection was kept")
            #expect(w.companion.state == .ready && w.connects == 1)
            #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("refresh timer ran") }, "\(late) ms late is not logged as a pause")
        }
    }

    @Test func aLinkUpOutsideAPendingConnectStartsTheGattLimit() {
        // A link the port brought up by itself (on the iPhone: a restored pending connect taken over) during the
        // back-off starts the attempt; while an attempt still scans it ends the scan window. The GATT limit applies.
        let w = World.ready()
        w.reachable = false
        w.radioLoss()
        #expect(w.companion.state == .reconnecting)
        w.portConnectsByItself()
        w.linkUpNow()
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: link up during the back-off, the attempt starts now"))
        #expect(w.coRec.diagnostics.last == "link up: service discovery and subscribing within \(LinkPolicy.gattSetupTimeoutMs) ms")
        w.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(!w.coRec.diagnostics.contains { $0.hasSuffix("timed out") }, "the back-off timer began nothing")
        w.advance(1)
        #expect(w.coRec.diagnostics.contains("reconnect attempt 1: service discovery and subscribing timed out"))
        #expect(w.scanning && !w.connectPending && !w.linkUpPending, "dropped; the next back-off scans")
        // Attempt 2 begins with its timer and scans; a link up now ends its scan window.
        w.advance(2_000) // attempt 2's back-off is at most 1 250 ms
        w.portConnectsByItself()
        w.linkUpNow()
        w.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("reconnect attempt 2: ") })
        w.advance(1)
        #expect(w.coRec.diagnostics.contains("reconnect attempt 2: service discovery and subscribing timed out"))
        #expect(!w.coRec.diagnostics.contains("reconnect attempt 2: attempt timed out"))
        #expect(w.companion.state == .reconnecting && w.scanning)
    }

    @Test func aConnectFailureOutsideAnAttemptLooksAgain() {
        // The port's connect failed and took its scan with it (on the iPhone: a held gateway or a pending connect lost
        // with a Bluetooth reset): the central scans again, in DISCOVERING and in the back-off alike.
        let w = World()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .discovering && w.scanning)
        w.scanning = false
        w.companion.connectFailed()
        #expect(w.coRec.diagnostics.contains("connect failure in DISCOVERING: looking again"))
        #expect(w.companion.state == .discovering && w.scanning)
        w.gateway.start()
        w.settle()
        #expect(w.companion.state == .ready)
        w.reachable = false
        w.radioLoss()
        w.scanning = false
        w.companion.connectFailed()
        #expect(w.coRec.diagnostics.contains("connect failure in RECONNECTING: looking again"))
        #expect(w.companion.state == .reconnecting && w.scanning)
        #expect(!w.coRec.diagnostics.contains { $0.contains("the attempt starts now") }, "the back-off goes on")
        w.reachable = true
        w.advance(30_000)
        #expect(w.companion.state == .ready)
    }

    @Test func aConnectThePortStartedItselfRunsANewHandshake() {
        // On the iPhone a restored pending connect is taken over by the session's first transport and reported as
        // found: CONNECTING with no deadline, and once it completes a new handshake runs (never a restored session).
        let w = World()
        w.connectsWait = true
        w.companion.start()
        w.settle()
        w.portConnectsByItself()
        w.companion.peerFound()
        w.settle()
        #expect(w.companion.state == .connecting && w.connectPending)
        w.advance(Int64(LinkPolicy.connectTimeoutMs) * 2)
        #expect(w.companion.state == .connecting, "no deadline before the link is up")
        w.gateway.start()
        w.answerConnect()
        w.settle()
        #expect(w.coRec.states == [.discovering, .connecting, .authenticating, .negotiating, .ready])
        #expect(w.coRec.diagnostics.contains("CONNECTING -> AUTHENTICATING on connected"), "a new handshake ran")
        // Reported by its link up alone: link up stands for peerFound, and the GATT setup limit runs.
        let v = World()
        v.connectsWait = true
        v.companion.start()
        v.settle()
        v.portConnectsByItself()
        v.linkUpNow()
        #expect(v.companion.state == .connecting)
        v.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(v.companion.state == .connecting)
        v.advance(1)
        #expect(v.coRec.diagnostics.contains("CONNECTING -> RECONNECTING on timeout"))
    }

    @Test func aFrozenClockStillReconnectsOnAScanResult() {
        // The iPhone sleeps: its clock stops, so no timer of its driver fires. The gateway's clock goes on.
        let w = World(separateGatewayClock: true)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        w.reachable = false
        w.radioLoss()
        w.settle()
        let frozen = w.clock.now
        w.gwClock.advance(5_000) { w.settle() }
        #expect(w.companion.state == .reconnecting)
        w.reachable = true
        w.gwClock.advance(60_000) { w.settle() }
        #expect(w.companion.state == .ready, "a scan result alone brought the link back")
        #expect(w.gateway.state == .ready)
        #expect(w.clock.now == frozen)
        #expect(w.coRec.readyCount == 2)
    }

    @Test func aPeripheralReportsLinkUpAtTheCentralsConnection() {
        // The gateway reports link up at the central's connection, before it subscribes (GatewayLinkSession, EV-B04-BG-3
        // F12). While DISCOVERING it changes nothing: peerFound comes with the subscription, as before, with nothing of
        // the central's wording.
        let w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        let before = w.gwRec.diagnostics.count
        w.gateway.linkUp() // a central connected and went before subscribing, while DISCOVERING
        w.gateway.connectFailed()
        #expect(w.gwRec.states == [.discovering])
        #expect(w.gwRec.diagnostics.count == before, "nothing logged while DISCOVERING")
        w.companion.start()
        w.settle()
        #expect(w.gwRec.states == [.discovering, .connecting, .authenticating, .negotiating, .ready])
        #expect(w.gwRec.diagnostics.contains("DISCOVERING -> CONNECTING on peerFound"))
        w.radioLoss()
        w.advance(1_000)
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        // During the gateway's back-off a central's connection starts the attempt at once; the attempt then waits at
        // most gatt_setup for the subscription.
        w.radioLoss()
        #expect(w.gateway.state == .reconnecting)
        w.gateway.linkUp()
        #expect(w.gwRec.diagnostics.contains("reconnect attempt 1: central connected during the back-off, the attempt starts now"))
        #expect(w.gwRec.diagnostics.contains("central connected: it must subscribe within 20000 ms"))
        w.gateway.linkUp()
        #expect(w.gwRec.diagnostics.last == "central connected again in RECONNECTING: ignored")
        w.reachable = false // this central never subscribes, and the companion cannot reach the gateway meanwhile
        w.advance(Int64(LinkPolicy.gattSetupTimeoutMs) - 1)
        #expect(!w.gwRec.diagnostics.contains { $0.hasSuffix("the central did not subscribe in time") })
        w.advance(1)
        #expect(w.gwRec.diagnostics.contains("reconnect attempt 1: the central did not subscribe in time"))
        // A subscription that comes after its attempt ended is closed (B(4): only an attempt takes a connection). The
        // gateway session gives it without a new link up: the driver closed that connection itself (CentralLinkUp).
        let (late, _) = PipeEnd.pair(w.net)
        w.gateway.connected(late)
        #expect(w.gwRec.diagnostics.last == "connection in RECONNECTING: closed")
        w.reachable = true
        w.advance(30_000)
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        #expect(!w.gwRec.diagnostics.contains { $0.contains("link up") }, "no central wording on the peripheral")
    }

    @Test func aCentralThatConnectsDuringThePeripheralsBackOffIsUsed() {
        // EV-B04-BG-3 B9 #1 connection 8: the iPhone's connection reached the gateway during its back-off and was closed
        // at the subscription ("connection in RECONNECTING: closed"). Now its link up starts the attempt at once.
        let w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready)
        w.radioLoss()
        #expect(w.gateway.state == .reconnecting)
        w.advertising = true // a connect that reaches the gateway in its back-off (no time passes)
        w.settle()
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        #expect(w.gwRec.diagnostics.contains("reconnect attempt 1: central connected during the back-off, the attempt starts now"))
        #expect(w.gwRec.diagnostics.contains("RECONNECTING -> AUTHENTICATING on reconnectSucceeded"))
        #expect(!w.gwRec.diagnostics.contains { $0.hasPrefix("connection in RECONNECTING") })
    }

    @Test func thePeripheralsAttemptCountsFromTheCentralsConnection() {
        // EV-B04-BG-3 B9 #1 connections 5 and 6: the gateway's attempt window ran from the attempt's start, so a slow
        // central had 3.5 s and 2.0 s left after it connected. Now the central's connection bounds it by gatt_setup.
        let w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.connectsWait = true
        w.radioLoss()
        w.advance(2_000) // the gateway's back-off (at most 625 ms) is over: it advertises; the companion's connect waits
        #expect(w.connectPending)
        w.advance(7_000) // 9 s: just inside the gateway's 10 s scan window
        w.linkUpNow()
        #expect(w.gwRec.diagnostics.contains("central connected: it must subscribe within 20000 ms"))
        w.advance(15_000) // slow service discovery and subscribing, inside gatt_setup
        w.answerConnect()
        w.settle()
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        #expect(!w.gwRec.diagnostics.contains { $0.hasSuffix("attempt timed out") || $0.hasSuffix("did not subscribe in time") })
    }

    @Test func aCentralThatGoesBeforeSubscribingEndsThePeripheralsAttempt() {
        let w = World()
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.connectsWait = true
        w.radioLoss()
        w.advance(2_000)
        w.linkUpNow()
        let attempt = w.gwRec.diagnostics.last { $0.hasPrefix("reconnect attempt ") && $0.hasSuffix(" ms") }
        w.companion.stop() // the companion drops its connect after the link came up: the central goes
        w.settle()
        #expect(w.gwRec.diagnostics.contains { $0.hasSuffix(": the central disconnected before subscribing") })
        #expect(w.gateway.state == .reconnecting)
        #expect(w.gwRec.diagnostics.last { $0.hasPrefix("reconnect attempt ") } != attempt, "the gateway backs off for its next attempt")
    }

    @Test func aRestoredPendingConnectThatEndsBeforeLinkUpIsNotAFailedConnection() {
        // The rule (CentralLinkRules.restoredConnectEnded; iOS only).
        #expect(CentralLinkRules.restoredConnectEnded(restored: true, linkWasUp: false, anotherRestored: true) == .adoptNextRestored)
        #expect(CentralLinkRules.restoredConnectEnded(restored: true, linkWasUp: false, anotherRestored: false) == .rescan)
        for another in [true, false] {
            #expect(CentralLinkRules.restoredConnectEnded(restored: true, linkWasUp: true, anotherRestored: another) == .fail)
            #expect(CentralLinkRules.restoredConnectEnded(restored: false, linkWasUp: false, anotherRestored: another) == .fail)
            #expect(CentralLinkRules.restoredConnectEnded(restored: false, linkWasUp: true, anotherRestored: another) == .fail)
        }
        // EV-B04-BG-3 B9 #1: after the iPhone restart the restored pending connects failed and each counted as a failed
        // connection, so later connects went out paced, with start delays iOS refused. Now the driver stays in
        // CONNECTING: both restored connects end, a new scan reports the gateway, and its connect goes out at once.
        let w = World()
        w.restoredFailing = 2
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.restoredEnded == 2)
        #expect(w.companion.state == .ready && w.gateway.state == .ready)
        #expect(w.coRec.states == [.discovering, .connecting, .authenticating, .negotiating, .ready])
        #expect(w.startDelays.isEmpty, "no paced connect")
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("reconnect attempt") })
    }

    @Test func aRestoredPendingConnectIsKeptAndAConnectionIsDropped() {
        // ADR-0009 decision 3 as amended (CentralLinkRules; iOS only). SharedCentral only carries these out.
        for session in [true, false] {
            // A connection no transport of this process made, at launch or when a kept pending connect completes
            // before a transport took it over: dropped, so that a new connection and a new handshake follow.
            #expect(CentralLinkRules.restored(.connected, sessionWillRun: session) == .dropConnection)
            #expect(CentralLinkRules.restored(.disconnected, sessionWillRun: session) == .offerForConnect)
            #expect(CentralLinkRules.restored(.disconnecting, sessionWillRun: session) == .offerForConnect)
        }
        // A pending connect is kept for the session's next transport, and cancelled when no session will run.
        #expect(CentralLinkRules.restored(.connecting, sessionWillRun: true) == .keepPendingConnect)
        #expect(CentralLinkRules.restored(.connecting, sessionWillRun: false) == .cancelPendingConnect)
        // The restored scan goes on only with a session, or while a transport of this process scans.
        #expect(CentralLinkRules.restoredScanContinues(sessionWillRun: true, transportScanning: false))
        #expect(CentralLinkRules.restoredScanContinues(sessionWillRun: false, transportScanning: true))
        #expect(!CentralLinkRules.restoredScanContinues(sessionWillRun: false, transportScanning: false))
        // Every state other than powered on forgets the restored peripherals not yet taken over, `unknown` included:
        // the same states in which a transport's held gateway, pending connect or link counts as gone (review round 6).
        for state in CentralLinkRules.ManagerState.allCases {
            #expect(CentralLinkRules.forgetsRestored(in: state) == (state != .poweredOn), "\(state)")
        }
        #expect(CentralLinkRules.forgetsRestored(in: .unknown), "unknown is below powered on, like for bluetoothNotOn")
    }

    @Test func aPeripheralIsPassedOverUntilItsWindowEnds() {
        // Review round 7: the identifier is not authenticated, so no peripheral stays passed over until a person acts.
        var p = CentralLinkRules.PassedOver<String>()
        #expect(!p.contains("a", nowMs: 0) && p.count(nowMs: 0) == 0)
        p.passOver("a", forMs: 300_000, nowMs: 1_000)
        #expect(p.contains("a", nowMs: 1_000) && p.contains("a", nowMs: 300_999) && !p.contains("a", nowMs: 301_000))
        #expect(!p.contains("b", nowMs: 1_000) && p.count(nowMs: 1_000) == 1 && p.count(nowMs: 301_000) == 0)
        p.passOver("a", forMs: 300_000, nowMs: 301_000) // passed over again: a new window
        p.passOver("b", forMs: 300_000, nowMs: 302_000)
        #expect(p.contains("a", nowMs: 600_999) && !p.contains("a", nowMs: 601_000) && p.count(nowMs: 601_000) == 1)
        #expect(p.readmitAll() == 2 && !p.contains("b", nowMs: 302_000) && p.readmitAll() == 0, "a reset readmits every one")
    }

    @Test func aScanResultReplacesAPendingConnectUntilTheLinkIsUp() {
        // The session's transport holds what its scan finds until the driver asks (the back-off paces connects); the
        // LT1 link test asks at once.
        #expect(CentralLinkRules.scanResult(at: .looking, samePeripheral: false, connectAsked: false) == .holdForConnect)
        #expect(CentralLinkRules.scanResult(at: .looking, samePeripheral: false, connectAsked: true) == .connect)
        #expect(CentralLinkRules.scanResult(at: .found, samePeripheral: true, connectAsked: false) == .keep)
        #expect(CentralLinkRules.scanResult(at: .found, samePeripheral: false, connectAsked: false) == .replaceHeld)
        #expect(CentralLinkRules.scanResult(at: .connectPending, samePeripheral: false, connectAsked: true) == .replacePendingConnect)
        #expect(CentralLinkRules.scanResult(at: .connectPending, samePeripheral: true, connectAsked: true) == .keep)
        #expect(CentralLinkRules.scanResult(at: .linkUp, samePeripheral: false, connectAsked: true) == .ignore)
        // A peripheral the port passes over after rejected session setups: never held, connected to or a replacement.
        for stage in [CentralLinkRules.Stage.looking, .found, .connectPending, .linkUp] {
            for asked in [false, true] {
                #expect(CentralLinkRules.scanResult(at: stage, samePeripheral: false, connectAsked: asked, excluded: true) == .ignore,
                        "\(stage) \(asked)")
            }
        }
        #expect(CentralLinkRules.connectsOnOpen(at: .found), "openConnection connects the held gateway")
        #expect(!CentralLinkRules.connectsOnOpen(at: .looking), "or else the first one the scan reports")
        #expect(!CentralLinkRules.connectsOnOpen(at: .connectPending) && !CentralLinkRules.connectsOnOpen(at: .linkUp))
        #expect(!CentralLinkRules.connectsOnOpen(at: nil))
        #expect(CentralLinkRules.scanRuns(at: .looking) && CentralLinkRules.scanRuns(at: .found))
        #expect(CentralLinkRules.scanRuns(at: .connectPending), "the scan runs next to a pending connect")
        #expect(!CentralLinkRules.scanRuns(at: .linkUp), "and stops when the link is up")
    }

    @Test func aReplacementConnectKeepsThePacingOfTheConnectItReplaces() {
        // A scan result for another peripheral (the gateway's new address) while a paced connect waits for the back-off
        // to end: the new connect starts when the replaced one would have, not at once (LINK.md 5.1 "Pending work").
        #expect(CentralLinkRules.replacementStartDelayMs(startsAtMs: 10_425, nowMs: 10_000) == 425)
        #expect(CentralLinkRules.replacementStartDelayMs(startsAtMs: 10_000, nowMs: 10_000) == 0, "its delay is over")
        #expect(CentralLinkRules.replacementStartDelayMs(startsAtMs: 9_000, nowMs: 10_000) == 0)
        #expect(CentralLinkRules.replacementStartDelayMs(startsAtMs: 0, nowMs: 10_000) == 0, "it had no delay")
    }

    @Test func aBluetoothResetEndsAPendingConnectOrLink() {
        // Off, resetting, unknown: a held gateway, a pending connect or a link is gone with no other callback, so the
        // transport fails and the driver learns of it; a transport that only scans waits for Bluetooth.
        #expect(CentralLinkRules.bluetoothNotOn(at: .found) == .endPendingWork)
        #expect(CentralLinkRules.bluetoothNotOn(at: .connectPending) == .endPendingWork)
        #expect(CentralLinkRules.bluetoothNotOn(at: .linkUp) == .endPendingWork)
        #expect(CentralLinkRules.bluetoothNotOn(at: .looking) == .waitForBluetooth)
        #expect(CentralLinkRules.bluetoothNotOn(at: nil) == .waitForBluetooth)
        // The driver's side: the failed pending connect of CONNECTING is a failed connection, and the back-off scans.
        let w = World()
        w.connectsWait = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .connecting)
        w.reachable = false
        w.connectPending = false // the transport failed with the radio: nothing of it is left
        w.scanning = false
        w.companion.connectFailed()
        w.settle()
        #expect(w.companion.state == .reconnecting)
        #expect(w.scanning, "the back-off's scan runs")
    }

}

// MARK: NV1 and EV1 failures against a scripted peer

/// A gateway driver connected to a scripted companion that speaks raw records. `restartDiscoveryWhenIdle` as the app
/// runs its gateway (GatewayLinkSession) when true.
private final class Scripted {
    let clock = FakeClock()
    let net: Net
    let rec = Recorder()
    let port = FakePort()
    var driver: LinkDriver!
    let g: PipeEnd
    let c: PipeEnd
    let peer: RecordLink
    var received: [SCv1_Envelope] = []
    /// The driver's `closeConnection` calls.
    var closes = 0
    private var seq: UInt64 = 0

    init(restartDiscoveryWhenIdle: Bool = false) {
        let n = Net()
        let pair = PipeEnd.pair(n)
        net = n
        g = pair.0
        c = pair.1
        peer = RecordLink(transport: pair.1)
        driver = LinkDriver(localRole: .androidGateway, port: port, clock: clock,
                            authenticator: DevelopmentNoAuthentication(), appVersion: "0.1.0 (1)",
                            random: seededRandom(3), restartDiscoveryWhenIdle: restartDiscoveryWhenIdle, listener: rec)
        port.onClose = { [unowned self] in self.closes += 1 }
        peer.onRecord = { [unowned self] _, bytes in self.received.append(try! SCv1_Envelope(serializedBytes: bytes)) }
        driver.start()
        driver.connected(g)
        net.pump()
    }

    func send(_ fill: (inout SCv1_Envelope) -> Void) {
        seq += 1
        var e = SCv1_Envelope()
        e.protocolMajor = 1
        e.messageID = Data((0..<16).map { UInt8(truncatingIfNeeded: Int(seq) &* 31 &+ $0) })
        e.sessionID = Data(DevelopmentNoAuthentication.sessionID)
        e.direction = .companionToGateway
        e.channel = .control
        e.sequence = seq
        fill(&e)
        try! peer.send(.control, e.serializedBytes())
        net.pump()
    }

    func hello(min: UInt32 = 1, max: UInt32 = 1, minor: UInt32 = 0) {
        send { e in
            var h = SCv1_Hello()
            h.role = .iosCompanion
            h.minProtocolMajor = min
            h.maxProtocolMajor = max
            h.maxProtocolMinor = minor
            h.appVersion = "9.9"
            h.maxRecordBytes = 4096
            e.hello = h
        }
    }

    func ready() { send { $0.ready = SCv1_Ready() } }
}

struct LinkDriverNegotiationTests {
    @Test func gatewaySendsHelloFirstWithItsOffer() {
        let s = Scripted()
        #expect(s.driver.state == .negotiating)
        #expect(s.received.count == 1)
        let hello = s.received[0]
        #expect(hello.sequence == 1)
        #expect(hello.hello.role == .androidGateway)
        #expect(hello.hello.maxRecordBytes == UInt32(ProtocolLimits.maxRecordBytes))
        #expect(hello.hello.appVersion == "0.1.0 (1)")
        #expect(hello.sessionID == Data(DevelopmentNoAuthentication.sessionID))
    }

    @Test func agreedLimitIsThePeersReceiveLimit() {
        let s = Scripted()
        s.hello()
        s.ready()
        #expect(s.driver.state == .ready)
        if case .some(.agreed(_, _, let sendMax, _)) = s.rec.ready { #expect(sendMax == 4096) } else { Issue.record("not agreed") }
        #expect(s.received.count == 3)
        let before = s.received.count
        #expect(!s.driver.send(.control) { e in
            var p = SCv1_Ping()
            p.nonce = Data(count: 5_000)
            e.ping = p
        })
        s.net.pump()
        #expect(s.received.count == before)
        #expect(s.rec.diagnostics.contains { $0.contains("exceeds the peer's limit of 4096 B") })
    }

    @Test func incompatibleMajorIsClosedWithProtocolError() {
        let s = Scripted()
        s.hello(min: 2, max: 2)
        #expect(s.driver.state == .disconnected)
        #expect(s.received.last?.close.reason == .protocolError)
        #expect(s.rec.diagnostics.contains { $0.contains("NV1 rejected: LOCAL_TOO_OLD") })
        #expect(s.g.closed)
    }

    @Test func readyBeforeHelloIsAProtocolFailure() {
        let s = Scripted()
        s.ready()
        #expect(s.driver.state == .disconnected)
        #expect(s.received.last?.close.reason == .protocolError)
    }

    @Test func applicationMessageBeforeReadyIsAProtocolFailure() {
        let s = Scripted()
        s.hello()
        s.send(ping("p"))
        #expect(s.driver.state == .disconnected)
    }

    @Test func ev1ViolationWhileNegotiatingFailsTheSession() {
        let s = Scripted()
        s.send { e in
            e.sessionID = Data(repeating: 1, count: 16)
            var h = SCv1_Hello()
            h.role = .iosCompanion
            h.minProtocolMajor = 1
            h.maxProtocolMajor = 1
            h.appVersion = "1"
            h.maxRecordBytes = 4096
            e.hello = h
        }
        #expect(s.driver.state == .disconnected)
        #expect(s.rec.diagnostics.contains { $0.hasPrefix("protocol failure: EV1") })
    }

    /// A peer that sends nothing in NEGOTIATING: the gateway's negotiate timeout is transient (RECONNECTING, the jittered
    /// reconnect back-off), not a definitive failure. This is also where a replay of a recorded KK message 1 alone
    /// leaves the gateway (ADR-0005 item 7, R23, pre-existing and not changed): it completes the KK responder (the
    /// authenticator part: NoiseLinkAuthenticatorTest.aReplayedReconnectMessage1CompletesTheResponderButNothingOpens,
    /// Kotlin :securesession), and if the replayer then sends nothing, the gateway, run as the app runs it, leaves
    /// NEGOTIATING at exactly the negotiate timeout (15 000 ms since EV-B04-BG-3 F12, 5 000 ms before) for RECONNECTING,
    /// drops the connection once and does not announce its idle pause (LINK.md 6). Not covered here: any further
    /// replayed or forged record fails to open, a definitive NEGOTIATE failure (the sealed Close(PROTOCOL_ERROR), then
    /// the idle pause). Mirrors the Kotlin test.
    @Test func silentPeerTimesOutIntoReconnect() {
        let s = Scripted(restartDiscoveryWhenIdle: true)
        s.clock.advance(Int64(LinkPolicy.negotiateTimeoutMs) - 1)
        #expect(s.driver.state == .negotiating)
        #expect(s.closes == 0)
        s.clock.advance(1)
        #expect(s.driver.state == .reconnecting)
        #expect(s.g.closed, "the timed-out connection is dropped")
        #expect(s.closes == 1, "closeConnection once")
        #expect(s.rec.diagnostics.contains("NEGOTIATING -> RECONNECTING on timeout"), "\(s.rec.diagnostics)")
        #expect(s.rec.diagnostics.last?.hasPrefix("reconnect attempt 1/\(LinkPolicy.reconnectMaxAttempts) in ") == true,
                "\(s.rec.diagnostics.last ?? "")")
        s.clock.advance(10 * 60_000) // the reconnect back-off, its exhaustion and the discovery that follows
        #expect(!s.rec.diagnostics.contains { $0.hasPrefix("waiting for a new connection in ") }, "no idle pause: \(s.rec.diagnostics)")
    }

    @Test func boundedTimersThatFireLateSayHowLateOncePerFiring() {
        // EV-B04-BG-3 F12 option E: a bounded exchange timer (here NEGOTIATING and an attempt's GATT setup limit) and the
        // back-off timer say how late they fired, once per firing, from 1 s late on. What they do is unchanged (a late
        // limit still ends its exchange), and the pause rule's words are not used.
        let s = Scripted()
        s.clock.jump(Int64(LinkPolicy.negotiateTimeoutMs) + 3_000)
        s.clock.advance(0)
        #expect(s.driver.state == .reconnecting, "a late limit still ends the exchange")
        #expect(s.rec.diagnostics.filter { $0 == "NEGOTIATING limit fired 3000 ms late" }.count == 1, "\(s.rec.diagnostics)")
        s.clock.jump(10_000) // attempt 1's back-off is at most 625 ms
        s.clock.advance(0)
        let prefix = "reconnect attempt 1: back-off timer fired "
        let backoff = s.rec.diagnostics.filter { $0.hasPrefix(prefix) }
        #expect(backoff.count == 1, "\(s.rec.diagnostics)")
        let backoffLate = backoff.first.flatMap { Int64($0.dropFirst(prefix.count).dropLast(" ms late".count)) } ?? -1
        #expect((9_375...10_000).contains(backoffLate), "\(backoff)")
        s.driver.linkUp() // a central connected: the attempt's GATT setup limit runs
        s.clock.jump(Int64(LinkPolicy.gattSetupTimeoutMs) + 2_000)
        s.clock.advance(0)
        #expect(s.rec.diagnostics.filter { $0 == "reconnect attempt 1: GATT setup limit fired 2000 ms late" }.count == 1)
        #expect(s.rec.diagnostics.contains("reconnect attempt 1: the central did not subscribe in time"))
        #expect(s.rec.diagnostics.filter { $0.contains(" fired ") && $0.hasSuffix(" ms late") }.count == 3, "\(s.rec.diagnostics)")
        #expect(!s.rec.diagnostics.contains { $0.contains("this side was paused") })
        // On time, or less than 1 s late: no line.
        let t = Scripted()
        t.clock.jump(Int64(LinkPolicy.negotiateTimeoutMs) + 999)
        t.clock.advance(0)
        #expect(t.driver.state == .reconnecting)
        t.clock.advance(1_000)
        t.driver.linkUp()
        t.clock.advance(Int64(LinkPolicy.gattSetupTimeoutMs))
        #expect(t.rec.diagnostics.contains("reconnect attempt 1: the central did not subscribe in time"))
        #expect(!t.rec.diagnostics.contains { $0.contains(" fired ") }, "\(t.rec.diagnostics)")
    }

    @Test func ev1MessageRejectionAfterReadyIsIgnored() {
        let s = Scripted()
        s.hello()
        s.ready()
        s.send { e in
            var p = SCv1_Pong()
            p.nonce = Data("q".utf8)
            e.pong = p
        }
        #expect(s.driver.state == .ready)
        #expect(s.rec.envelopes.isEmpty)
    }

    @Test func malformedRecordAfterReadyReconnects() throws {
        let s = Scripted()
        s.hello()
        s.ready()
        try s.peer.send(.control, [0x7F, 0x01])
        s.net.pump()
        #expect(s.driver.state == .reconnecting)
    }

    @Test func handshakeFailureIsDefinitive() {
        struct Failing: LinkAuthenticator {
            final class H: LinkHandshake {
                func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
                func cancel() {}
            }
            func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
                       done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
                done(.failure("wrong peer"))
                return H()
            }
        }
        let rec = Recorder()
        let net = Net()
        let d = LinkDriver(localRole: .androidGateway, port: FakePort(), clock: FakeClock(), authenticator: Failing(),
                           appVersion: "1", listener: rec)
        let (g, _) = PipeEnd.pair(net)
        d.start()
        d.connected(g)
        #expect(d.state == .disconnected)
        #expect(rec.diagnostics.contains { $0.contains("handshake failed: wrong peer") })
    }
}

// Noise authenticator (ADR-0005 candidate A) with a stand-in engine. Mirrors the Kotlin tests.

private final class RefusingSeal: LinkAuthenticator {
    var sealCalls = 0
    private final class Idle: LinkHandshake {
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
        func cancel() {}
    }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        done(.success(SecureSession(sessionID: DevelopmentNoAuthentication.sessionID, authenticated: true,
                                    seal: { [unowned self] _ in self.sealCalls += 1; return nil }, open: { $0 })))
        return Idle()
    }
}

/// Counts the sessions it makes and the ones the driver closes (ADR-0005 item 5).
private final class CountingClose: LinkAuthenticator {
    var made = 0
    var closes: [Int] = []
    private final class Idle: LinkHandshake {
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
        func cancel() {}
    }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        made += 1
        let n = made
        done(.success(SecureSession(sessionID: DevelopmentNoAuthentication.sessionID, authenticated: true,
                                    seal: { $0 }, open: { $0 }, close: { [unowned self] in self.closes.append(n) })))
        return Idle()
    }
}

/// Sessions whose records carry a counter that `open` checks, as Noise transport nonces do: a replayed record fails to
/// open. Each session (handshake) starts its counters at 0.
private final class NonceAuth: LinkAuthenticator {
    var made = 0
    private final class Idle: LinkHandshake {
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
        func cancel() {}
    }
    private final class Counters { var sent: UInt64 = 0; var expected: UInt64 = 0 }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        made += 1
        let c = Counters()
        done(.success(SecureSession(
            sessionID: DevelopmentNoAuthentication.sessionID, authenticated: true,
            seal: { p in
                defer { c.sent += 1 }
                return withUnsafeBytes(of: c.sent.bigEndian) { [UInt8]($0) } + p
            },
            open: { r in
                guard r.count >= 8 else { return nil }
                let n = r[0..<8].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                guard n == c.expected else { return nil }
                c.expected += 1
                return Array(r[8...])
            })))
        return Idle()
    }
}

struct ReplayProbeTests {
    @Test func aReplayedRecordIsRefusedAndNothingIsDeliveredTwice() {
        // GATES.md G1 open item 2: what the debug replay probe shows on the phones.
        let gwAuth = NonceAuth()
        let w = World(gwAuth: gwAuth, coAuth: NonceAuth())
        w.companion.replayLastRecordForTest() // no session: nothing to replay
        w.settle()
        #expect(w.coRec.diagnostics.contains("replay probe: no record sent in this session yet"))
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(w.companion.send(.control, ping("r1")))
        w.settle()
        w.companion.replayLastRecordForTest()
        w.settle()
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("replay probe: the last sealed record (") })
        #expect(w.gwRec.diagnostics.contains("protocol failure: record failed authentication"), "\(w.gwRec.diagnostics)")
        w.advance(10_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(gwAuth.made == 2, "a new handshake made the new session")
        #expect(w.coRec.envelopes.filter { $0.pong.nonce == Data("r1".utf8) }.count == 1, "answered once")
    }
}

struct NoiseLinkDriverTests {
    private func noiseWorld(gw gwSecret: UInt8 = 7, co coSecret: UInt8 = 7) -> (World, ToyNoiseKeyring, ToyNoiseKeyring) {
        let gw = ToyNoiseKeyring(secret: gwSecret)
        let co = ToyNoiseKeyring(secret: coSecret)
        return (World(gwAuth: NoiseLinkAuthenticator(keyring: gw), coAuth: NoiseLinkAuthenticator(keyring: co)), gw, co)
    }

    @Test func noiseAuthenticatorReachesReadyWithAnAuthenticatedSession() {
        let (w, gw, co) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready)
        #expect(w.companion.state == .ready)
        #expect(w.coRec.authenticated == true)
        #expect(w.gwRec.authenticated == true)
        #expect(co.modes == [.pairing])
        #expect(gw.modes == [.pairing])
        #expect(!w.coRec.diagnostics.contains { $0.contains("UNAUTHENTICATED") })
    }

    @Test func aSessionRecordRightBehindTheLastHandshakeMessageIsNotLost() {
        let (w, _, _) = noiseWorld()
        w.net.synchronous = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready, "\(w.gwRec.diagnostics)")
        #expect(w.companion.state == .ready)
    }

    /// (pause ms, failure number) of every pause the gateway announced.
    private func gatewayPauses(_ w: World) -> [(Int64, Int)] {
        w.gwRec.diagnostics.compactMap { line in
            guard line.hasPrefix("waiting for a new connection in ") else { return nil }
            let words = line.split(separator: " ")
            guard words.count >= 10, let ms = Int64(words[6]), let n = Int(words[9]) else { return nil }
            return (ms, n)
        }
    }

    @Test func aFailedHandshakeLeavesTheGatewayWaitingForAFreshConnection() {
        let (w, _, co) = noiseWorld(gw: 7, co: 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .disconnected, "the failed connection is dropped")
        #expect(gatewayPauses(w).map { $0.0 } == [500] && gatewayPauses(w).map { $0.1 } == [1])
        #expect(w.advertiseStarts == 1)
        w.advance(499)
        #expect(w.advertiseStarts == 1, "not before the pause is over")
        w.advance(1)
        #expect(w.advertiseStarts == 2, "advertising again after 500 ms")

        // The companion keeps reconnecting; every attempt fails at the gateway with fresh state, and the gateway's
        // pause doubles each time up to the backoff cap.
        w.advance(6 * 30_000)
        #expect(w.companion.state == .disconnected)
        let pauses = gatewayPauses(w)
        #expect(pauses.count >= 3, "\(pauses)")
        for (i, p) in pauses.enumerated() {
            #expect(p.1 == i + 1)
            #expect(p.0 == min(Int64(LinkPolicy.reconnectMaxBackoffMs), Int64(LinkPolicy.reconnectBaseBackoffMs) << Int64(i)))
        }
        #expect(w.gwRec.readyCount == 0)
        #expect(w.gateway.state == .discovering, "still waiting for its companion")

        // The right companion is served, and READY resets the count.
        co.secret = 7
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready)
        #expect(w.companion.state == .ready)
        co.secret = 9
        w.radioLoss()
        w.advance(30_000)
        let after = gatewayPauses(w)
        #expect(after.count > pauses.count && after[pauses.count].0 == 500 && after[pauses.count].1 == 1,
                "the count starts again after READY: \(after)")
    }

    @Test func stopDuringThePauseAfterAFailureKeepsTheGatewayStopped() {
        let (w, _, _) = noiseWorld(gw: 7, co: 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.companion.stop()
        w.gateway.stop()
        w.advance(60_000)
        #expect(w.advertiseStarts == 1)
        #expect(w.gateway.state == .disconnected)
    }

    // MARK: The idle pause ends early only from the gateway's own UI (ADR-0005 amendment 2026-12-06, item 5)

    /// The companion (other keys) connects to the advertising gateway once and is refused there: the gateway's next
    /// failure in a row. Its own reconnects are stopped right after, so every failure comes from a call of this.
    private func connectAndBeRefused(_ w: World) {
        #expect(w.advertising, "the gateway advertises")
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .disconnected, "refused")
        w.companion.stop()
        w.settle()
    }

    /// The gateway's pauses as "ms/n" (pause ms, failure number), for whole-list comparisons.
    private func pauseList(_ w: World) -> [String] { gatewayPauses(w).map { "\($0.0)/\($0.1)" } }

    /// A gateway refused three times in a row, now in its 2000 ms pause.
    private func gatewayInItsThirdPause() -> World {
        let (w, _, _) = noiseWorld(gw: 7, co: 8)
        w.gateway.start()
        w.settle()
        connectAndBeRefused(w)
        w.advance(500)
        connectAndBeRefused(w)
        w.advance(1_000)
        connectAndBeRefused(w)
        #expect(pauseList(w) == ["500/1", "1000/2", "2000/3"])
        return w
    }

    /// The gateway's Pair opened a pairing window (MainActivity -> LinkTestController -> GatewayLinkSession on Android,
    /// the only caller): the pause ends at once, the gateway advertises again, and the failure count starts again.
    @Test func theGatewayEndsItsIdlePauseWhenAPairingWindowOpens() {
        let w = gatewayInItsThirdPause()
        let starts = w.advertiseStarts
        w.advance(1_000) // halfway through the 2000 ms pause
        #expect(w.advertiseStarts == starts)
        #expect(w.gateway.state == .disconnected)
        let lines = w.gwRec.diagnostics.count

        w.gateway.resumeDiscoveryNow("pairing window opened")
        w.settle()
        #expect(w.gateway.state == .discovering, "advertising again at once")
        #expect(w.advertiseStarts == starts + 1)
        #expect(Array(w.gwRec.diagnostics.dropFirst(lines)) == [
            "idle pause ended (pairing window opened) after 3 failure(s) in a row",
            "DISCONNECTED -> DISCOVERING on startDiscovery",
        ])
        w.advance(1_000) // the end of the cancelled pause: nothing more happens
        #expect(w.advertiseStarts == starts + 1)
        #expect(w.gateway.state == .discovering)

        // The count started again: the next refusal pauses 500 ms (failure 1 in a row), not 4000 ms.
        connectAndBeRefused(w)
        #expect(pauseList(w) == ["500/1", "1000/2", "2000/3", "500/1"])
    }

    /// Outside a pending pause nothing happens, the failure count included: a gateway not started, advertising, after a
    /// pause ended at its own timer, stopped during a pause, or READY; the companion, which has no idle pause.
    @Test func resumeDiscoveryNowOutsideAPauseDoesNothing() {
        let (w, _, co) = noiseWorld(gw: 7, co: 8)
        func nothingHappens(_ what: String, _ driver: LinkDriver, _ rec: Recorder) {
            let state = driver.state
            let lines = rec.diagnostics.count
            let starts = w.advertiseStarts
            let scanning = w.scanning
            driver.resumeDiscoveryNow("pairing window opened")
            w.settle()
            #expect(driver.state == state, "\(what)")
            #expect(Array(rec.diagnostics.dropFirst(lines)) == [], "\(what)")
            #expect(w.advertiseStarts == starts, "\(what)")
            #expect(w.scanning == scanning, "\(what)")
        }
        nothingHappens("a gateway not started", w.gateway, w.gwRec)
        w.gateway.start()
        w.settle()
        nothingHappens("an advertising gateway", w.gateway, w.gwRec)
        connectAndBeRefused(w)
        w.advance(500)
        #expect(w.gateway.state == .discovering)
        nothingHappens("after the pause ended at its own timer", w.gateway, w.gwRec)
        connectAndBeRefused(w)
        #expect(pauseList(w) == ["500/1", "1000/2"], "the count was kept")
        w.gateway.stop()
        w.settle()
        nothingHappens("a gateway stopped during its pause", w.gateway, w.gwRec)
        w.advance(60_000)
        #expect(w.gateway.state == .disconnected, "still stopped")
        nothingHappens("the companion, stopped", w.companion, w.coRec)

        co.secret = 7
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready)
        #expect(w.companion.state == .ready)
        nothingHappens("a READY gateway", w.gateway, w.gwRec)
        nothingHappens("a READY companion", w.companion, w.coRec)
    }

    /// No peer event, timer or transport callback ends the pause early, and none resets the count: during the gateway's
    /// 2000 ms pause the refused connection's late loss, a central connecting again (link up, then the connection, which
    /// is closed, and a record on it that reaches nobody), a failed connect, a scan report, and the companion's own
    /// reconnects and timers running meanwhile. The pause runs its full time, and the failure that follows it is the
    /// fourth in a row (4000 ms).
    @Test func aPeerCannotEndTheIdlePause() {
        let w = gatewayInItsThirdPause()
        let starts = w.advertiseStarts
        if let refused = w.gwEnds.last { w.gateway.linkLost(refused) }
        w.gateway.linkUp()
        let (g, c) = PipeEnd.pair(w.net)
        w.gateway.connected(g)
        w.settle()
        #expect(g.closed, "a connection during the pause is closed")
        c.send([0x10, 0, 0, 0, 1, 0x55])
        w.gateway.connectFailed()
        w.gateway.peerFound()
        w.companion.start() // its scan finds nothing while the gateway does not advertise; its timers run
        w.settle()
        w.advance(1_999)
        #expect(w.advertiseStarts == starts, "the pause runs its full 2000 ms")
        #expect(w.gateway.state == .disconnected)
        w.advance(1)
        #expect(w.advertiseStarts == starts + 1, "advertising again at the pause's end")
        // The companion, still searching, connects at once and is refused: the fourth failure in a row.
        #expect(pauseList(w) == ["500/1", "1000/2", "2000/3", "4000/4"])
        #expect(!w.gwRec.diagnostics.contains { $0.hasPrefix("idle pause ended") }, "\(w.gwRec.diagnostics)")
    }

    @Test func theReportingKeyringNamesEachHandshake() throws {
        var lines: [String] = []
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ReportingNoiseKeyring(ToyNoiseKeyring(secret: 7)) { lines.append("gw \($0)") }),
                      coAuth: NoiseLinkAuthenticator(keyring: ReportingNoiseKeyring(ToyNoiseKeyring(secret: 7)) { lines.append("co \($0)") }))
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.radioLoss()
        w.advance(30_000)
        #expect(w.companion.state == .ready)
        let opened = ": first record from the peer opened"
        #expect(lines == ["co Noise PAIRING as initiator", "gw Noise PAIRING as responder",
                          "gw Noise PAIRING confirmed as responder\(opened)", "co Noise PAIRING confirmed as initiator\(opened)",
                          // KK: the gateway writes the last handshake message, so its first record reaches the companion first.
                          "co Noise RECONNECT as initiator", "gw Noise RECONNECT as responder",
                          "co Noise RECONNECT confirmed as initiator\(opened)", "gw Noise RECONNECT confirmed as responder\(opened)"])
        final class NoKeys: NoiseKeyring {
            func initiatorMode() -> NoiseMode { .pairing }
            func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? { nil }
            func pairingBinding() -> [UInt8]? { nil }
        }
        let none = ReportingNoiseKeyring(NoKeys()) { lines.append($0) }
        #expect(try none.newHandshake(mode: .reconnect, initiator: false, prologue: []) == nil)
        #expect(lines.last == "Noise RECONNECT as responder: no keys for it")
    }

    @Test func theReportingKeyringTimesEachHandshakesStepsOnALineOfItsOwn() {
        // EV-B04-BG-3 F12 option E: with a clock, each handshake's steps get one line of their own when the handshake
        // finishes or ends (never appended to the `$`-anchored "Noise X as Y" line): how long the keyring took to give
        // the engine (keys read per handshake), and when each message was sent or read, from the handshake's start.
        final class SlowKeys: NoiseKeyring {
            let inner: ToyNoiseKeyring
            let clock: FakeClock
            init(_ inner: ToyNoiseKeyring, _ clock: FakeClock) { self.inner = inner; self.clock = clock }
            func initiatorMode() -> NoiseMode { inner.initiatorMode() }
            func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
                clock.jump(40) // reading the keys takes 40 ms
                return try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue)
            }
            func pairingBinding() -> [UInt8]? { inner.pairingBinding() }
        }
        let clock = FakeClock()
        var lines: [String] = []
        let co = ReportingNoiseKeyring(SlowKeys(ToyNoiseKeyring(secret: 7), clock), clock: clock) { lines.append("co \($0)") }
        let gw = ReportingNoiseKeyring(ToyNoiseKeyring(secret: 7), clock: clock) { lines.append("gw \($0)") }
        var toGw: [[UInt8]] = []
        var toCo: [[UInt8]] = []
        var results: [String] = []
        let coRun = NoiseLinkAuthenticator(keyring: co).start(localRole: .iosCompanion, send: { _, b in toGw.append(b) },
                                                              done: { results.append("co \($0)") })
        let gwRun = NoiseLinkAuthenticator(keyring: gw).start(localRole: .androidGateway, send: { _, b in toCo.append(b) },
                                                              done: { results.append("gw \($0)") })
        clock.jump(100)
        gwRun.onRecord(.control, toGw.removeFirst())
        clock.jump(200)
        coRun.onRecord(.control, toCo.removeFirst())
        clock.jump(300)
        gwRun.onRecord(.control, toGw.removeFirst())
        #expect(results.count == 2, "\(results)")
        #expect(lines == [
            "co Noise PAIRING as initiator",
            "gw Noise PAIRING as responder",
            "co Noise PAIRING handshake steps as initiator: keys 40 ms, message 1 sent at 40 ms, message 2 read at 340 ms, "
                + "message 3 sent at 340 ms, finished at 340 ms",
            "gw Noise PAIRING handshake steps as responder: keys 0 ms, message 1 read at 0 ms, message 2 sent at 0 ms, "
                + "message 3 read at 500 ms, finished at 500 ms",
        ])
        // A handshake that ends before it finished (the link was lost): one line when it is dropped.
        lines.removeAll()
        let lost = NoiseLinkAuthenticator(keyring: co).start(localRole: .iosCompanion, send: { _, _ in }, done: { _ in })
        clock.jump(5_000)
        lost.cancel()
        lost.cancel()
        #expect(lines == ["co Noise PAIRING as initiator",
                          "co Noise PAIRING handshake steps as initiator: keys 40 ms, message 1 sent at 40 ms, "
                              + "ended at 5040 ms before it finished"])
        let mode = try! Regex("^Noise (PAIRING|RECONNECT) as (initiator|responder)$")
        #expect(lines.filter { $0.dropFirst(3).wholeMatch(of: mode) != nil }.count == 1, "only the mode line matches its pattern")
    }

    @Test func aFailedNoiseHandshakeIsDefinitiveAndNeverReachesReady() {
        let (w, _, _) = noiseWorld(gw: 7, co: 8)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(60_000)
        #expect(w.gwRec.diagnostics.contains { $0.hasPrefix("handshake failed: noise") }, "\(w.gwRec.diagnostics)")
        #expect(w.gwRec.readyCount == 0)
        #expect(w.coRec.readyCount == 0)
    }

    @Test func aWrongPskIsSeenOnlyByTheGatewaySoTheCompanionNeverPinsAndPairsAgain() {
        // XKpsk3: the PSK enters at message 3, which the companion writes; its own handshake finishes and only the
        // gateway sees the wrong PSK (EV-B02-LK1N-2 N5). The companion must not pin the gateway then, or it would
        // only ever try RECONNECT, which a gateway that never paired with it refuses.
        let (w, gw, co) = noiseWorld()
        co.psk = 5
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gwRec.diagnostics.contains { $0.hasPrefix("handshake failed: noise") }, "\(w.gwRec.diagnostics)")
        #expect(!w.coRec.diagnostics.contains { $0.contains("handshake failed") }, "the companion's handshake finished")
        #expect(!co.pinned, "nothing from the gateway opened, so the companion has not pinned it")
        // The gateway's drop in the driver turn of its failure (LINK.md 5.2 "Failure") ends the companion's NEGOTIATING
        // as a lost link, before its negotiate timeout: transient, never a rejection.
        #expect(w.coRec.diagnostics.filter { $0.hasPrefix("NEGOTIATING -> ") } == ["NEGOTIATING -> RECONNECTING on linkLost"],
                "\(w.coRec.diagnostics)")
        w.advance(3 * 30_000)
        #expect(w.coRec.readyCount + w.gwRec.readyCount == 0)
        #expect(co.modes.count >= 2 && co.modes.allSatisfy { $0 == .pairing }, "it pairs again, never RECONNECT: \(co.modes)")
        #expect(!co.pinned)
        #expect(co.confirmations.isEmpty && gw.confirmations.isEmpty)
        // Its finished handshake has a code, but no code is logged or given to the app before key confirmation
        // (device run on d2b9f07, P5: the companion logged codes of handshakes the gateway had refused).
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("pairing confirmation code") }, "\(w.coRec.diagnostics)")
        #expect(w.coRec.readyAndCodes.isEmpty && w.gwRec.readyAndCodes.isEmpty)

        // With the right PSK it pairs, pins once the gateway's first record opens, and reconnects with RECONNECT.
        co.psk = 0
        w.companion.stop()
        w.companion.start()
        w.advance(60_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(co.pinned)
        #expect(co.confirmations == ["PAIRING initiator"])
        let coCodes = w.coRec.diagnostics.filter { $0.hasPrefix("pairing confirmation code ") }
        #expect(coCodes.count == 1 && coCodes == w.gwRec.diagnostics.filter { $0.hasPrefix("pairing confirmation code ") }, "\(coCodes)")
        w.radioLoss()
        w.advance(30_000)
        #expect(w.companion.state == .ready)
        #expect(co.modes.last == .reconnect)
    }

    @Test func onlyTheFirstRecordThatOpensConfirmsTheSession() throws {
        let co = ToyNoiseKeyring(secret: 7)
        let gw = ToyNoiseKeyring(secret: 7)
        var results: [String: HandshakeResult] = [:]
        var queue: [() -> Void] = []
        var coRun: LinkHandshake?
        var gwRun: LinkHandshake?
        gwRun = NoiseLinkAuthenticator(keyring: gw).start(localRole: .androidGateway,
                                                          send: { c, r in queue.append { coRun?.onRecord(c, r) } },
                                                          done: { results["gw"] = $0 })
        coRun = NoiseLinkAuthenticator(keyring: co).start(localRole: .iosCompanion,
                                                          send: { c, r in queue.append { gwRun?.onRecord(c, r) } },
                                                          done: { results["co"] = $0 })
        while !queue.isEmpty { queue.removeFirst()() }
        guard case .success(let cs)? = results["co"], case .success(let gs)? = results["gw"] else {
            Issue.record("handshake failed: \(results)")
            return
        }
        #expect(gw.pinned, "the responder pins when message 3 opens")
        #expect(!co.pinned, "the initiator waits for the gateway's first record")
        #expect(cs.open([9, 1, 2]) == nil, "not sealed by the gateway")
        #expect(co.confirmations.isEmpty && !co.pinned, "a record that does not open confirms nothing")
        let msg: [UInt8] = [1, 2, 3]
        #expect(cs.open(try #require(gs.seal(msg))) == msg)
        #expect(cs.open(try #require(gs.seal(msg))) == msg)
        #expect(co.confirmations == ["PAIRING initiator"], "once per session")
        #expect(co.pinned)
        #expect(gw.confirmations.isEmpty, "the gateway has opened nothing yet")
    }

    // MARK: PB1 binding in the PAIRING prologue (PAIRING.md section 5)

    @Test func aPairingPrologueCarriesThePb1BindingAndAReconnectPrologueDoesNot() {
        let (w, gw, co) = noiseWorld()
        let binding = PairingBootstrap.binding(format: 1, flags: 0, attemptId: [1, 2, 3, 4, 5, 6, 7, 8])
        gw.binding = binding
        co.binding = binding
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        let pairing = NoiseLinkAuthenticator.prologueBase + [1] + Array("PB".utf8) + [1, 0, 1, 2, 3, 4, 5, 6, 7, 8]
        #expect(co.prologues.first == pairing && gw.prologues.first == pairing)
        w.radioLoss()
        w.advance(30_000)
        #expect(co.modes == [.pairing, .reconnect])
        let reconnect = NoiseLinkAuthenticator.prologueBase + [2]
        #expect(co.prologues.count == 2 && co.prologues[1] == reconnect && gw.prologues[1] == reconnect)
    }

    @Test func aCompanionHoldingAnotherAttemptsPayloadFailsAtTheGatewayAndNeverPins() {
        let (w, gw, co) = noiseWorld()
        gw.binding = PairingBootstrap.binding(format: 1, flags: 0, attemptId: [1, 2, 3, 4, 5, 6, 7, 8])
        co.binding = PairingBootstrap.binding(format: 1, flags: 0, attemptId: [1, 2, 3, 4, 5, 6, 7, 9])
        w.gateway.start()
        w.companion.start()
        w.advance(60_000)
        #expect(w.gwRec.diagnostics.contains { $0.hasPrefix("handshake failed: noise") }, "\(w.gwRec.diagnostics)")
        #expect(w.coRec.readyCount + w.gwRec.readyCount == 0)
        #expect(!co.pinned && !gw.pinned)
        #expect(!gw.failures.isEmpty && gw.failures.allSatisfy { $0 == "PAIRING responder" }, "\(gw.failures)")
    }

    @Test func aGatewayWithoutAPairingWindowRefusesPairingAndCountsIt() {
        let (w, gw, co) = noiseWorld()
        gw.binding = nil
        w.gateway.start()
        w.companion.start()
        w.advance(60_000)
        #expect(w.gwRec.diagnostics.contains("handshake failed: cannot run PAIRING: no pairing window"),
                "\(w.gwRec.diagnostics)")
        #expect(gw.modes.isEmpty, "no handshake was created")
        #expect(w.coRec.readyCount + w.gwRec.readyCount == 0)
        #expect(!co.pinned)
        #expect(!gw.failures.isEmpty && gw.failures.allSatisfy { $0 == "PAIRING responder" })
    }

    @Test func aCompanionWithoutAScannedPayloadDoesNotStartAPairing() {
        let (w, _, co) = noiseWorld()
        co.binding = nil
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.coRec.diagnostics.contains("handshake failed: no pairing bootstrap for PAIRING"), "\(w.coRec.diagnostics)")
        #expect(co.modes.isEmpty)
        #expect(Set(co.failures) == ["PAIRING initiator"])
        #expect(w.coRec.readyCount == 0)
    }

    @Test func aBindingOfTheWrongSizeIsNotUsed() {
        let (w, gw, co) = noiseWorld()
        co.binding = [UInt8](repeating: 0, count: PairingConstants.bindingBytes - 1)
        gw.binding = [UInt8](repeating: 0, count: PairingConstants.bindingBytes + 1)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.coRec.diagnostics.contains("handshake failed: no pairing bootstrap for PAIRING"), "\(w.coRec.diagnostics)")
        #expect(co.modes.isEmpty && gw.modes.isEmpty)
    }

    @Test func aPairingLogsTheSameConfirmationCodeOnBothSidesAndAReconnectNone() {
        let (w, _, _) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        let coCodes = w.coRec.diagnostics.filter { $0.hasPrefix("pairing confirmation code ") }
        let gwCodes = w.gwRec.diagnostics.filter { $0.hasPrefix("pairing confirmation code ") }
        #expect(coCodes.count == 1 && coCodes == gwCodes, "\(coCodes) \(gwCodes)")
        let code = String(coCodes.first?.dropFirst("pairing confirmation code ".count) ?? "")
        // The app gets the code once, just before READY, on both sides.
        #expect(w.coRec.readyAndCodes == ["code \(code)", "ready"])
        #expect(w.gwRec.readyAndCodes == ["code \(code)", "ready"])
        w.radioLoss()
        w.advance(30_000)
        #expect(w.coRec.readyCount == 2)
        #expect(w.coRec.diagnostics.filter { $0.hasPrefix("pairing confirmation code ") }.count == 1)
        #expect(w.coRec.readyAndCodes == ["code \(code)", "ready", "ready"], "a RECONNECT has no code")
        #expect(w.gwRec.readyAndCodes == ["code \(code)", "ready", "ready"])
    }

    @Test func aReconnectRunsTheReconnectHandshake() {
        let (w, gw, co) = noiseWorld()
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.radioLoss()
        w.advance(30_000)
        #expect(w.companion.state == .ready)
        #expect(w.coRec.readyCount == 2)
        #expect(co.modes == [.pairing, .reconnect])
        #expect(gw.modes == [.pairing, .reconnect])
    }

    @Test func anEnvelopeThatCannotBeSealedIsNotSent() {
        let refusing = RefusingSeal()
        let w = World(coAuth: refusing)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(refusing.sealCalls >= 1)
        #expect(w.coRec.diagnostics.contains { $0.contains("could not be sealed: not sent") }, "\(w.coRec.diagnostics)")
        #expect(w.companion.state == .negotiating)
    }

    @Test func eachSessionIsClosedOnceWhenItEnds() {
        // ADR-0005 item 5: the driver frees a session's keys when the session ends, not when the last reference goes.
        let counting = CountingClose()
        let w = World(coAuth: counting)
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        #expect(counting.closes.isEmpty, "a live session is not closed")
        w.radioLoss()
        w.advance(30_000)
        #expect(w.companion.state == .ready)
        #expect(counting.made == 2)
        #expect(counting.closes == [1], "the first session was closed once, when its link dropped")
        w.companion.stop()
        w.settle()
        #expect(counting.closes == [1, 2], "stop closes the second")
        w.companion.stop()
        w.settle()
        #expect(counting.closes == [1, 2], "never twice")
    }

    @Test func anIdleSessionIsRenewedAfterItsMaximumAgeWithANewHandshake() {
        // D19 item 4: a long session gets fresh session keys through a new handshake from the stored pairing; no QR.
        let counting = CountingClose()
        let w = World(coAuth: counting, coRenewal: SessionRenewalPolicy(maxSessionAgeMs: 60_000) { true })
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.companion.state == .ready)
        w.advance(55_000)
        #expect(counting.made == 1, "not renewed before its maximum age")
        #expect(counting.closes.isEmpty)
        w.advance(10_000)
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("session renewal: age ") }, "renewal logged")
        #expect(w.gwRec.diagnostics.contains { $0.contains("peer closed: shutdown") }, "the gateway was told")
        w.advance(5_000)
        #expect(w.companion.state == .ready)
        #expect(w.gateway.state == .ready)
        #expect(counting.made == 2, "a new handshake made the new session")
        #expect(counting.closes == [1], "the old session was closed once")
        #expect(w.coRec.readyCount == 2)
        w.advance(50_000)
        #expect(counting.made == 2)
    }

    @Test func renewalWaitsWhileTheLinkIsInUse() {
        // D19 item 4: never cut an active call or a connection in use; renew once it is free.
        var inUse = true
        let counting = CountingClose()
        let w = World(coAuth: counting, coRenewal: SessionRenewalPolicy(maxSessionAgeMs: 60_000) { !inUse })
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(180_000)
        #expect(w.companion.state == .ready)
        #expect(counting.made == 1, "not renewed while in use")
        #expect(w.coRec.diagnostics.filter { $0.hasPrefix("session renewal due") && $0.hasSuffix("deferred: the link is in use") }.count == 1)
        inUse = false
        w.advance(10_000)
        #expect(w.companion.state == .ready)
        #expect(counting.made == 2, "renewed once free")
        #expect(counting.closes == [1])
    }

    /// WS-C: the iPhone's command client on a real driver pair; the renewal policy asks the client whether anything
    /// uses the session (as LinkSessionModel does). The gateway's answers are sent by its driver.
    private final class CommandWorld {
        let counting = CountingClose()
        var client: CommandClient!
        let w: World
        private var fed = 0

        init() {
            var holder: CommandClient?
            w = World(coAuth: counting, coRenewal: SessionRenewalPolicy(maxSessionAgeMs: 60_000) { (holder?.inUse ?? 0) == 0 })
            let clock = w.clock
            client = CommandClient(nowMs: { UInt64(clock.now) },
                                   random: { n in Data((0..<n).map { _ in UInt8.random(in: 0...255) }) })
            holder = client
            w.gateway.start()
            w.companion.start()
            w.settle()
            let companion = w.companion!
            client.sessionReady(minor: 1, authenticated: true, send: { fill in companion.send(.control, fill) })
            var s = SCv1_DeviceStatus()
            s.revision = 1
            s.features = [.smsSend, .callEvents, .callControl]
            var sim = SCv1_SimStatus()
            sim.simRef = Data(repeating: 0x5A, count: 12)
            sim.serviceState = .inService
            s.sims = [sim]
            gateway { $0.deviceStatus = s }
        }

        /// The gateway sends one body; the companion's client gets everything its driver passed on.
        func gateway(_ fill: (inout SCv1_Envelope) -> Void) {
            let sent = w.gateway.send(.control, fill)
            #expect(sent)
            w.settle()
            feed()
        }

        func feed() {
            while fed < w.coRec.envelopes.count {
                client.receive(w.coRec.envelopes[fed])
                fed += 1
            }
        }
    }

    @Test func aPendingCommandDefersRenewalUntilItsResult() throws {
        let c = CommandWorld()
        let id = try c.client.sendSms(simRef: Data(repeating: 0x5A, count: 12), to: "+10000000001", body: "synthetic").get()
        c.w.settle()
        #expect(c.w.gwRec.envelopes.contains { if case .smsSend? = $0.body { return true } else { return false } })
        var u = SCv1_OperationUpdate()
        u.operationID = id
        u.kind = .smsSend
        u.state = .sentReported
        u.revision = 320
        c.gateway { $0.operationUpdate = u }
        #expect(c.client.inUse == 1, "waiting for the delivery report")
        c.w.advance(120_000)
        #expect(c.counting.made == 1, "not renewed while the SMS waits for its result")
        u.state = .deliveryReported
        u.revision = 384
        c.gateway { $0.operationUpdate = u }
        #expect(c.client.inUse == 0)
        c.w.advance(10_000)
        #expect(c.counting.made == 2, "renewed once the result arrived")
        #expect(c.counting.closes == [1])
    }

    @Test func aCommandWithoutAnswerReleasesTheSessionAtItsDeadline() throws {
        let c = CommandWorld()
        _ = try c.client.sendSms(simRef: Data(repeating: 0x5A, count: 12), to: "+10000000001", body: "synthetic").get()
        c.w.settle()
        c.w.advance(150_000)
        #expect(c.counting.made == 1, "not renewed before the SMS's own deadline (200 s)")
        c.w.advance(60_000)
        #expect(c.client.inUse == 0)
        #expect(c.counting.made == 2, "renewed after the deadline; the SMS was not sent again")
        #expect(c.w.gwRec.envelopes.filter { if case .smsSend? = $0.body { return true } else { return false } }.count == 1)
    }

    @Test func anActiveCallDefersRenewalForTheWholeCall() {
        let c = CommandWorld()
        var call = SCv1_CallState()
        call.callRef = Data(repeating: 0x3C, count: 12)
        call.revision = 1
        call.direction = .incoming
        call.status = .active
        call.presentation = .unknown
        call.supportedActions = [.end, .hold]
        c.gateway { $0.callState = call }
        #expect(c.client.inUse == 1)
        c.w.advance(600_000)
        #expect(c.counting.made == 1, "never renewed during the call")
        #expect(c.w.companion.state == .ready)
        call.revision = 2
        call.status = .ended
        call.endCause = .remote
        call.supportedActions = []
        c.gateway { $0.callState = call }
        #expect(c.client.inUse == 0)
        c.w.advance(10_000)
        #expect(c.counting.made == 2, "renewed after the call ended")
    }

    @Test func aLostSessionReleasesItsUses() throws {
        let c = CommandWorld()
        _ = try c.client.sendSms(simRef: Data(repeating: 0x5A, count: 12), to: "+10000000001", body: "synthetic").get()
        #expect(c.client.inUse == 1)
        c.client.sessionEnded()
        #expect(c.client.inUse == 0)
        let companion = c.w.companion!
        c.client.sessionReady(minor: 1, authenticated: true, send: { fill in companion.send(.control, fill) })
        #expect(c.client.inUse == 0, "an operation of a lost session does not hold the new one")
    }

    @Test func withoutARenewalPolicyASessionIsNeverRenewed() {
        let counting = CountingClose()
        let w = World(coAuth: counting)
        w.gateway.start()
        w.companion.start()
        w.settle()
        w.advance(2 * Int64(LinkPolicy.sessionMaxAgeMs))
        #expect(w.companion.state == .ready)
        #expect(counting.made == 1)
        #expect(w.coRec.readyCount == 1)
    }

    @Test func theModeByteAndChannelAreChecked() {
        // Responder side alone: an unknown mode and a handshake record on BULK both fail definitively.
        var results: [HandshakeResult] = []
        let auth = NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7))
        let h1 = auth.start(localRole: .androidGateway, send: { _, _ in }, done: { results.append($0) })
        h1.onRecord(.control, [9, 0, 7])
        let h2 = auth.start(localRole: .androidGateway, send: { _, _ in }, done: { results.append($0) })
        h2.onRecord(.bulk, [1, 0, 7])
        let reasons = results.map { r -> String in if case .failure(let s) = r { return s } else { return "success" } }
        #expect(reasons == ["unknown mode", "handshake record on bulk"])
    }
}

// The central's rejection back-off (LINK.md 5.1 "Pending work"; EV-B04-BG-2 F7). Mirrors LinkDriverTest.kt.

/// As LinkSessionModel.status does for the stored pairing's session: discovery restarts at once on DISCONNECTED. At
/// most `cap` restarts at one clock time, so that a driver without a pace ends the test instead of spinning in one
/// settle (the discovery timeout's restarts, 30 s apart, go on).
private func restartOnDisconnect(_ w: World, cap: Int = 100) {
    var restarts = 0
    var at: Int64 = -1
    w.coRec.onState = { [unowned w] s in
        guard s == .disconnected else { return }
        if w.clock.now != at {
            at = w.clock.now
            restarts = 0
        }
        if restarts < cap {
            restarts += 1
            w.companion.start()
        }
    }
}

/// The companion (Noise) against the LT1 echo test: every handshake is rejected on the companion's side.
private func echoWorld() -> World {
    let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7)),
                  coAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7)))
    w.echoGateway = true
    w.advertising = true
    restartOnDisconnect(w)
    return w
}

private func rejectionLines(_ w: World) -> [String] { w.coRec.diagnostics.filter { $0.hasPrefix("handshake rejected ") } }

/// The line of a rejection that passes its peer over: the `n`-th in a row, the `ofPeer`-th by that peer (n >= 9: the
/// back-off's cap is the next delay).
private func excludeLine(_ n: Int, ofPeer: Int) -> String {
    "handshake rejected \(n) times in a row, \(ofPeer) by that peer: it is passed over for 300000 ms; the scan goes on, next attempt in 300000 ms"
}

/// The line of a failure of this side before the peer sent anything (no keys): paced, held against no peer.
private func localFailureLine(_ n: Int, delay: Int64) -> String {
    "handshake rejected \(n) times in a row: next attempt in \(delay) ms (this side failed before the peer sent anything: no peer is held responsible)"
}

/// The shortest and the longest time between two connects from the `from`-th (0-based) on; nil with fewer than two.
private func gaps(_ times: [Int64], from: Int) -> (shortest: Int64, longest: Int64)? {
    guard times.count > from + 1 else { return nil }
    let d = zip(times[from...], times[(from + 1)...]).map { $1 - $0 }
    return (d.min()!, d.max()!)
}

/// The most connects within any hour (sliding by a second) from `start` on.
private func perHourMax(_ times: [Int64], from start: Int64) -> Int {
    let late = times.filter { $0 >= start }
    return late.map { t in late.filter { $0 >= t && $0 < t + 3_600_000 }.count }.max() ?? 0
}

/// A companion keyring whose key read fails for the next `failNext` handshakes (`no keys for …`: a failure of this side
/// before the peer sent anything, review round 7), else the toy keyring's.
private final class FlakyKeyring: NoiseKeyring {
    let inner: ToyNoiseKeyring
    var failNext = 0
    private(set) var faults = 0
    init(_ inner: ToyNoiseKeyring) { self.inner = inner }
    func initiatorMode() -> NoiseMode { inner.initiatorMode() }
    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        if failNext > 0 {
            failNext -= 1
            faults += 1
            return nil
        }
        return try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue)
    }
    func pairingBinding() -> [UInt8]? { inner.pairingBinding() }
    func handshakeFailed(mode: NoiseMode?, initiator: Bool) { inner.handshakeFailed(mode: mode, initiator: initiator) }
    func sessionConfirmed(mode: NoiseMode, initiator: Bool) { inner.sessionConfirmed(mode: mode, initiator: initiator) }
}

/// A gateway keyring that holds no pin (its app reinstalled, or unpaired while the iPhone was away): no RECONNECT.
private final class NoPinKeyring: NoiseKeyring {
    let inner: ToyNoiseKeyring
    init(_ inner: ToyNoiseKeyring) { self.inner = inner }
    func initiatorMode() -> NoiseMode { inner.initiatorMode() }
    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        mode == .reconnect ? nil : try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue)
    }
    func pairingBinding() -> [UInt8]? { inner.pairingBinding() }
    func handshakeFailed(mode: NoiseMode?, initiator: Bool) { inner.handshakeFailed(mode: mode, initiator: initiator) }
    func sessionConfirmed(mode: NoiseMode, initiator: Bool) { inner.sessionConfirmed(mode: mode, initiator: initiator) }
}

/// The app's gateway keyring refuses a finished PAIRING whose window closed before message 3 (NoiseKeys.kt).
private struct PairingRefused: Error {}

/// A gateway keyring whose pairing window closes before message 3: the finished PAIRING responder is refused where the
/// app's GatewayNoiseKeyring refuses it, when the handshake turns into its transport (`noise PairingRefused…`).
private final class WindowClosesBeforeMessage3: NoiseKeyring {
    let inner: ToyNoiseKeyring
    init(_ inner: ToyNoiseKeyring) { self.inner = inner }
    func initiatorMode() -> NoiseMode { inner.initiatorMode() }
    func newHandshake(mode: NoiseMode, initiator: Bool, prologue: [UInt8]) throws -> NoiseHandshakeEngine? {
        guard let e = try inner.newHandshake(mode: mode, initiator: initiator, prologue: prologue) else { return nil }
        return mode == .pairing && !initiator ? RefusedAtTransport(e) : e
    }
    func pairingBinding() -> [UInt8]? { inner.pairingBinding() }
    func handshakeFailed(mode: NoiseMode?, initiator: Bool) { inner.handshakeFailed(mode: mode, initiator: initiator) }
    func sessionConfirmed(mode: NoiseMode, initiator: Bool) { inner.sessionConfirmed(mode: mode, initiator: initiator) }

    private final class RefusedAtTransport: NoiseHandshakeEngine {
        let inner: NoiseHandshakeEngine
        init(_ inner: NoiseHandshakeEngine) { self.inner = inner }
        func writeMessage(_ payload: [UInt8]) throws -> [UInt8] { try inner.writeMessage(payload) }
        func readMessage(_ message: [UInt8]) throws -> [UInt8] { try inner.readMessage(message) }
        func isFinished() -> Bool { inner.isFinished() }
        func handshakeHash() throws -> [UInt8] { try inner.handshakeHash() }
        func intoTransport() throws -> NoiseTransport { throw PairingRefused() }
        func close() { inner.close() }
    }
}

/// `inner`, with its first handshake record changed on its way out by `rewrite` (a peer that sends another one).
private struct FirstRecordRewritten: LinkAuthenticator {
    let inner: LinkAuthenticator
    let rewrite: (LinkFraming.Channel, [UInt8]) -> (LinkFraming.Channel, [UInt8])
    init(_ inner: LinkAuthenticator, rewrite: @escaping (LinkFraming.Channel, [UInt8]) -> (LinkFraming.Channel, [UInt8])) {
        self.inner = inner
        self.rewrite = rewrite
    }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        final class First { var pending = true }
        let first = First()
        let rewrite = self.rewrite
        return inner.start(localRole: localRole, send: { channel, record in
            if first.pending {
                first.pending = false
                let (c, r) = rewrite(channel, record)
                send(c, r)
            } else {
                send(channel, record)
            }
        }, done: done)
    }
}

/// Noise on both phones, the companion's keyring `co`; the paired gateway out of range while a stray echo responder
/// (an unpaired gateway's LT1 echo test) is rejected twelve times in a row and so passed over.
private func strayTwelveWorld(_ co: NoiseKeyring, startDelaysIgnored: Bool) -> World {
    let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7)),
                  coAuth: NoiseLinkAuthenticator(keyring: co))
    restartOnDisconnect(w)
    w.advertising = false
    w.strayAdvertising = true
    w.startDelaysIgnored = startDelaysIgnored
    w.companion.start()
    w.settle()
    for _ in 0..<1_800 where w.strayConnects < 12 { w.advance(1_000) }
    return w
}

struct RejectionBackoffTests {
    @Test func aGatewayThatRejectsEveryHandshakeIsRetriedAtABoundedPace() {
        let w = echoWorld()
        w.companion.start()
        w.settle()
        for _ in 0..<3_600 { w.advance(1_000) } // one hour
        let delays: [Int64] = [2_000, 4_000, 8_000, 16_000, 32_000, 64_000, 128_000, 256_000, 300_000, 300_000, 300_000]
        var times: [Int64] = [0]
        for d in delays { times.append(times.last! + d) }
        #expect(Array(w.connectTimes.prefix(12)) == times, "each connect after the back-off, no sooner: \(w.connectTimes)")
        #expect(w.startDelays == delays, "a connect at a window's end starts at once (the back-off ended with it): \(w.startDelays)")
        #expect(Array(rejectionLines(w).prefix(12)) == (1...11).map { "handshake rejected \($0) times in a row: next attempt in \(delays[$0 - 1]) ms" } + [excludeLine(12, ofPeer: 12)],
                "\(rejectionLines(w))")
        let perMinute = stride(from: Int64(0), to: 3_600_000, by: 1_000).map { s in
            w.connectTimes.filter { $0 >= s && $0 < s + 60_000 }.count
        }.max() ?? 0
        #expect(perMinute <= 5, "attempts in any minute: \(perMinute)")
        // From the twelfth on the port passes that peer over for one back-off cap after each of its rejections: the scan
        // goes on (never a wait with nothing pending), the peer gets at most one connect per window, and the window ends
        // by itself (review round 7: the identifier is not authenticated): here at the next discovery restart.
        #expect(w.excluded == ["gateway"] && w.centralHasWork, "\(w.excluded) \(w.companion.state)")
        #expect(w.companion.rejectedHandshakesInARow == w.echoes && w.companion.peersExcludedAfterRejections == 1, "what the app shows")
        #expect(w.echoes == w.connects && w.connects > 12, "\(w.connects)")
        let afterTwelfth = gaps(w.connectTimes, from: 11)
        #expect(afterTwelfth != nil && afterTwelfth!.shortest >= 300_000 && afterTwelfth!.longest <= 300_000 + Int64(LinkPolicy.discoveryTimeoutMs),
                "\(w.connectTimes)")
        #expect(rejectionLines(w).last == excludeLine(w.echoes, ofPeer: w.echoes), "\(rejectionLines(w).suffix(2))")
        #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("start refused") })
        let dayStart = w.clock.now
        for _ in 0..<(24 * 60) {
            w.advance(60_000)
            if !w.centralHasWork { Issue.record("nothing pending at \(w.clock.now) ms"); break }
        }
        #expect(perHourMax(w.connectTimes, from: dayStart) <= 12 && (gaps(w.connectTimes, from: 11)?.shortest ?? 0) >= 300_000,
                "at most one connect per window, 12 an hour: \(perHourMax(w.connectTimes, from: dayStart))")

        // A Bluetooth stack that ignores the start delay: the twelve rejections come at once, then the same pace, now
        // bounded by the window alone (the peer keeps its identifier).
        let v = echoWorld()
        v.startDelaysIgnored = true
        v.companion.start()
        v.settle()
        #expect(v.echoes == 12 && v.connectTimes == Array(repeating: 0, count: 12) && rejectionLines(v).last == excludeLine(12, ofPeer: 12) && v.centralHasWork,
                "\(rejectionLines(v))")
        v.advance(24 * 3_600_000)
        let vGaps = gaps(v.connectTimes, from: 11)
        #expect(vGaps != nil && vGaps!.shortest >= 300_000 && perHourMax(v.connectTimes, from: 3_600_000) <= 12 && v.centralHasWork,
                "\(v.connectTimes.prefix(20))")
    }

    @Test func oneRejectionThenSuccessRecoversWithinTheFirstBackoff() {
        let w = echoWorld()
        w.companion.start()
        w.settle()
        #expect(rejectionLines(w) == ["handshake rejected 1 times in a row: next attempt in 2000 ms"])
        #expect(w.companion.state == .connecting && w.connectPending && w.startDelays == [2_000], "\(w.startDelays)")
        #expect(w.companion.rejectedHandshakesInARow == 1 && w.companion.peersExcludedAfterRejections == 0, "what the app shows")
        // The owner stops the echo test and starts the LK1 session (EV-B04-BG-2 B12).
        w.echoGateway = false
        w.gateway.start()
        w.settle()
        w.advance(1_999)
        #expect(w.companion.state == .connecting, "the paced connect has not started yet")
        w.advance(1)
        #expect(w.companion.state == .ready && w.gateway.state == .ready && w.coRec.authenticated == true)
        #expect(w.clock.now == 2_000)
        #expect(w.coRec.diagnostics.contains("rejection back-off reset (authenticated READY) after 1 rejected handshake(s) in a row"))
        #expect(w.companion.rejectedHandshakesInARow == 0)
        // The authenticated READY reset the count: a rejection after it starts again at the base.
        w.echoGateway = true
        w.radioLoss()
        w.advertising = true
        w.settle()
        #expect(rejectionLines(w) == Array(repeating: "handshake rejected 1 times in a row: next attempt in 2000 ms", count: 2),
                "\(rejectionLines(w))")
    }

    @Test func theAppComingToTheFrontResetsTheRejectionBackoff() {
        let w = echoWorld()
        w.companion.start()
        w.settle()
        w.advance(2_000)
        w.advance(4_000) // rejections at 0, 2 and 6 s; the fourth connect starts at 14 s
        #expect(rejectionLines(w).count == 3 && w.companion.state == .connecting && w.startDelays.last == 8_000)
        // The owner starts the LK1 session, then opens the iPhone app (LinkSessionModel.setAppInFront).
        w.echoGateway = false
        w.gateway.start()
        w.settle()
        w.companion.resetRejectionBackoff("app in front")
        w.companion.refreshPendingConnect()
        w.settle()
        #expect(w.companion.state == .ready && w.clock.now == 6_000, "the re-issued connect starts at once, not 8 s later")
        #expect(w.coRec.diagnostics.contains("rejection back-off reset (app in front) after 3 rejected handshake(s) in a row"))

        // A peer passed over too: the same gateway, now running its LK1 session, is passed over for its window; the app
        // coming to the front readmits it at once.
        let h = echoWorld()
        h.startDelaysIgnored = true
        h.companion.start()
        h.settle()
        #expect(h.echoes == 12 && h.centralHasWork && h.companion.peersExcludedAfterRejections == 1)
        h.echoGateway = false
        h.gateway.start()
        h.settle()
        for _ in 0..<200 { h.advance(1_000) } // within the window
        #expect(h.connects == 12 && h.companion.state != .ready && h.centralHasWork && h.excluded == ["gateway"], "\(h.connects) \(h.companion.state)")
        h.companion.resetRejectionBackoff("app in front")
        h.companion.refreshPendingConnect() // nothing pending: nothing to re-issue
        h.settle()
        #expect(h.companion.state == .ready && h.coRec.authenticated == true && h.excluded.isEmpty && h.clock.now == 200_000)
        #expect(h.coRec.diagnostics.contains("rejection back-off reset (app in front) after 12 rejected handshake(s) in a row"))
        #expect(h.companion.rejectedHandshakesInARow == 0 && h.companion.peersExcludedAfterRejections == 0)
    }

    @Test func stopStartAndANewPairingResetItAndBleFailuresAndTimeoutsNeitherCountNorReset() {
        let w = echoWorld()
        w.companion.start()
        w.settle()
        w.advance(2_000) // two rejections; the third connect starts at 6 s
        // A connect that fails (BLE) is no rejection and resets nothing: the next rejection is the third.
        w.connectsFail = true
        w.advance(4_000)
        w.connectsFail = false
        w.advance(2_000)
        #expect(rejectionLines(w) == ["handshake rejected 1 times in a row: next attempt in 2000 ms",
                                      "handshake rejected 2 times in a row: next attempt in 4000 ms",
                                      "handshake rejected 3 times in a row: next attempt in 8000 ms"], "\(rejectionLines(w))")
        // Stop/Start: the first connect starts at once.
        w.coRec.onState = nil // LinkSessionModel.stop: no restart
        w.companion.stop()
        w.settle()
        #expect(w.coRec.diagnostics.contains("rejection back-off reset (stop) after 3 rejected handshake(s) in a row"))
        restartOnDisconnect(w)
        let delays = w.startDelays
        w.companion.start()
        w.settle()
        #expect(w.startDelays == delays + [2_000], "at once, then paced again: \(w.startDelays)")
        #expect(rejectionLines(w).last == "handshake rejected 1 times in a row: next attempt in 2000 ms")
        // A new pairing (LinkSessionModel.pair with the running session's keyring).
        w.companion.resetRejectionBackoff("new pairing")
        w.companion.refreshPendingConnect()
        w.settle()
        #expect(w.coRec.diagnostics.contains("rejection back-off reset (new pairing) after 1 rejected handshake(s) in a row"))
        #expect(w.startDelays == delays + [2_000, 2_000], "the re-issued connect started at once: \(w.startDelays)")

        // Handshakes that time out (a gateway that never answers) are never rejections.
        let t = echoWorld()
        t.echoGateway = false
        t.silentGateway = true
        t.companion.start()
        t.settle()
        for _ in 0..<600 { t.advance(1_000) }
        #expect(t.echoes >= 2 && rejectionLines(t).isEmpty, "\(t.echoes) \(rejectionLines(t))")
    }

    /// Review round 6: anything that advertises the public service UUID and answers message 1 is counted, a stray
    /// responder too (the LT1 echo test of an unpaired gateway, a hostile peer). From its own `exclude_after_in_a_row`-th
    /// rejection in a row the port passes that peer over for a window and the scan goes on: never a wait with nothing
    /// pending, at most one connect to the stray per window, and the paired gateway, back in range next to the stray,
    /// reaches an authenticated READY by itself within one back-off (before round 6, the hold outlasted the stray until
    /// the owner opened the app).
    @Test func aStrayResponderNeverKeepsTheCentralFromItsGateway() {
        for ignored in [false, true] {
            let w = echoWorld()
            w.echoGateway = false
            w.advertising = false // the paired gateway is out of range
            w.strayAdvertising = true
            w.startDelaysIgnored = ignored
            w.companion.start()
            w.settle()
            for _ in 0..<1_800 where w.strayConnects < 12 { w.advance(1_000) } // at the back-off's pace (at once if ignored)
            #expect(w.strayConnects == 12, "start delays ignored \(ignored): \(w.strayConnects)")
            #expect(w.centralHasWork, "the scan goes on (\(ignored)): \(w.companion.state)")
            #expect(w.excluded == ["stray"] && w.companion.peersExcludedAfterRejections == 1)
            for _ in 0..<3_600 {
                w.advance(1_000)
                if !w.centralHasWork { Issue.record("nothing pending at \(w.clock.now) ms (\(ignored))"); break }
            }
            let strayGaps = gaps(w.connectTimes, from: 11)
            #expect(strayGaps != nil && strayGaps!.shortest >= 300_000 && w.strayConnects == w.connects,
                    "at most one connect to the stray per window (\(ignored)): \(w.connectTimes)")
            #expect(w.companion.peersExcludedAfterRejections == 1, "one peer, passed over again and again")
            // The paired gateway is back in range; the stray stays.
            let strayBefore = w.strayConnects
            w.gateway.start()
            w.settle()
            let back = w.clock.now
            for _ in 0..<300 where w.companion.state != .ready { w.advance(1_000) }
            #expect(w.companion.state == .ready && w.coRec.authenticated == true, "\(ignored): \(w.companion.state)")
            #expect(w.clock.now - back <= 300_000 && w.strayConnects == strayBefore, "\(ignored): \(w.clock.now - back) ms")
            #expect(w.companion.rejectedHandshakesInARow == 0 && w.excluded.isEmpty)

            // The gateway back right after the twelfth rejection: READY at most one back-off (300 s) later.
            let q = echoWorld()
            q.echoGateway = false
            q.advertising = false
            q.strayAdvertising = true
            q.startDelaysIgnored = ignored
            q.companion.start()
            q.settle()
            for _ in 0..<1_800 where q.strayConnects < 12 { q.advance(1_000) }
            let twelfth = q.clock.now
            q.gateway.start()
            q.settle()
            for _ in 0..<300 where q.companion.state != .ready { q.advance(1_000) }
            #expect(q.companion.state == .ready && q.coRec.authenticated == true, "\(ignored): \(q.companion.state)")
            #expect(q.clock.now - twelfth <= 300_000 && q.strayConnects == 12, "\(ignored): \(q.clock.now - twelfth) ms")
        }
    }

    /// Review round 7: the count paces every connect, but a peer is passed over only for its own failures. After a
    /// stray's twelve (it is passed over), the paired gateway's own first rejection (an echo test on it, or an NV1 skew:
    /// it answered) does not pass the gateway over, and neither does a failure of this side before the peer sent anything
    /// (the iPhone's key read failed), not even fourteen in a row: the gateway, healthy again, reaches an authenticated
    /// READY by itself at the back-off's pace. Before, one shared count passed the gateway over at its first counted
    /// failure after the stray's twelve, until the owner acted.
    @Test func aStraysRejectionsNeverPassThePairedGatewayOver() {
        for ignored in [false, true] {
            // The gateway answers and rejects once (an echo test on it), then runs its LK1 session.
            let a = strayTwelveWorld(ToyNoiseKeyring(secret: 7), startDelaysIgnored: ignored)
            #expect(a.strayConnects == 12 && a.excluded == ["stray"] && a.companion.peersExcludedAfterRejections == 1, "\(ignored)")
            a.strayAdvertising = false
            a.echoGateway = true
            a.advertising = true
            var passedOverAtItsRejection: (excluded: Set<String>, peers: Int)?
            let restart = a.coRec.onState
            a.coRec.onState = { [unowned a] s in
                if s == .disconnected && a.echoGateway && a.echoes == 13 {
                    passedOverAtItsRejection = (a.excluded, a.companion.peersExcludedAfterRejections)
                    a.echoGateway = false // the owner stops the echo test and starts the LK1 session
                    a.gateway.start()
                }
                restart?(s)
            }
            let echoAt = a.clock.now
            for _ in 0..<600 where a.companion.state != .ready { a.advance(1_000) }
            #expect(a.echoes == 13 && passedOverAtItsRejection?.excluded.contains("gateway") == false && passedOverAtItsRejection?.peers == 1,
                    "\(ignored): \(String(describing: passedOverAtItsRejection))")
            #expect(rejectionLines(a).dropFirst(12).first == "handshake rejected 13 times in a row: next attempt in 300000 ms", "\(ignored): \(rejectionLines(a).suffix(2))")
            #expect(a.companion.state == .ready && a.coRec.authenticated == true && a.clock.now - echoAt <= 600_000,
                    "\(ignored): \(a.companion.state) after \(a.clock.now - echoAt) ms")

            // One failure of this side (the key read) on the gateway's first connection after the stray's twelve.
            let co = FlakyKeyring(ToyNoiseKeyring(secret: 7))
            let b = strayTwelveWorld(co, startDelaysIgnored: ignored)
            b.strayAdvertising = false
            co.failNext = 1
            b.gateway.start()
            b.settle()
            let back = b.clock.now
            for _ in 0..<600 where b.companion.state != .ready { b.advance(1_000) }
            #expect(co.faults == 1 && rejectionLines(b).dropFirst(12).first == localFailureLine(13, delay: 300_000), "\(ignored): \(rejectionLines(b).suffix(2))")
            #expect(b.companion.state == .ready && b.coRec.authenticated == true && b.clock.now - back <= 600_000,
                    "\(ignored): \(b.companion.state) after \(b.clock.now - back) ms")

            // Fourteen in a row on the paired gateway, no stray: paced, never passed over.
            let co2 = FlakyKeyring(ToyNoiseKeyring(secret: 7))
            co2.failNext = 14
            let c = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7)),
                          coAuth: NoiseLinkAuthenticator(keyring: co2))
            restartOnDisconnect(c)
            c.startDelaysIgnored = ignored
            c.gateway.start()
            c.companion.start()
            c.settle()
            for _ in 0..<3_600 where c.companion.state != .ready { c.advance(1_000) }
            #expect(co2.faults == 14 && rejectionLines(c).count == 14 && rejectionLines(c).allSatisfy { $0.hasSuffix("no peer is held responsible)") },
                    "\(ignored): \(rejectionLines(c).suffix(2))")
            #expect(c.companion.state == .ready && c.coRec.authenticated == true && !c.coRec.diagnostics.contains { $0.contains("by that peer") },
                    "\(ignored): \(c.companion.state)")
        }
    }

    /// Review round 7: the exclusion is keyed on an identifier nobody authenticates (iOS derives it from the over-the-air
    /// address), so a peer advertising from the paired gateway's address, with the gateway out of range, gets the
    /// gateway's identifier passed over. The window ends by itself: once the peer has gone the gateway, back and
    /// healthy, reaches an authenticated READY at the first scan after the window, with the scan pending all along
    /// (before, it stayed passed over until the owner acted).
    @Test func aPeerPassedOverIsLookedForAgainAfterItsWindow() {
        for ignored in [false, true] {
            let w = echoWorld()
            w.echoGateway = false
            w.advertising = false // the paired gateway is out of range
            w.strayAdvertising = true
            w.strayIdentity = { "gateway" } // it advertises from the paired gateway's address
            w.startDelaysIgnored = ignored
            w.companion.start()
            w.settle()
            for _ in 0..<1_800 where w.strayConnects < 12 { w.advance(1_000) }
            #expect(w.strayConnects == 12 && w.excluded == ["gateway"], "\(ignored): \(w.excluded)")
            let twelfth = w.clock.now
            w.strayAdvertising = false
            w.gateway.start()
            w.settle()
            var nothingPending = false
            for _ in 0..<400 where w.companion.state != .ready {
                w.advance(1_000)
                if !w.centralHasWork { nothingPending = true }
            }
            #expect(w.companion.state == .ready && w.coRec.authenticated == true, "\(ignored): \(w.companion.state)")
            #expect(w.clock.now - twelfth >= 300_000 && w.clock.now - twelfth <= 300_000 + Int64(LinkPolicy.discoveryTimeoutMs),
                    "\(ignored): READY \(w.clock.now - twelfth) ms after the twelfth")
            #expect(!nothingPending && w.strayConnects == 12)
        }
    }

    /// Review round 3 / 7: every later rejection of a peer passed over passes it over again (its window starts again),
    /// and another peer, or the same responder under a new address, is counted apart: passed over at its own twelfth,
    /// while the first stays passed over. The app counts each peer once.
    @Test func everyLaterRejectionPassesItsPeerOverAgainAndAnotherPeerIsCountedApart() {
        let w = echoWorld()
        w.echoGateway = false
        w.advertising = false
        w.strayAdvertising = true
        w.startDelaysIgnored = true // its rejections come back to back
        var identity = "stray-a"
        w.strayIdentity = { identity }
        w.companion.start()
        w.settle()
        #expect(w.strayConnects == 12 && w.excluded == ["stray-a"] && w.companion.peersExcludedAfterRejections == 1)
        #expect(rejectionLines(w).last == excludeLine(12, ofPeer: 12))
        identity = "stray-b" // a new address
        w.advance(Int64(LinkPolicy.discoveryTimeoutMs)) // the next scan reports it
        #expect(w.strayConnects == 24 && w.excluded == ["stray-a", "stray-b"] && w.companion.peersExcludedAfterRejections == 2,
                "\(w.strayConnects) \(w.excluded)")
        #expect(Array(rejectionLines(w).dropFirst(12).prefix(11)) == (13...23).map { "handshake rejected \($0) times in a row: next attempt in 300000 ms" },
                "\(rejectionLines(w))")
        #expect(rejectionLines(w).last == excludeLine(24, ofPeer: 12), "\(rejectionLines(w).suffix(2))")
        // Its window ends: its next rejection, its thirteenth, passes it over again; still two peers.
        w.advance(300_000)
        #expect(w.strayConnects == 25 && rejectionLines(w).last == excludeLine(25, ofPeer: 13), "\(w.strayConnects) \(rejectionLines(w).suffix(2))")
        #expect(w.excluded == ["stray-b"] && w.companion.peersExcludedAfterRejections == 2, "\(w.excluded)")
    }

    /// Review round 7, with the scan as the iPhone's port runs it (`portScanRules`: next to a held peer and a pending
    /// connect, every peer reported once, the gateway first, a newer report replacing a held peer or a pending connect,
    /// which keeps the rest of its start delay). A stray with one identifier next to the paired gateway takes the
    /// connects until its own twelfth, then the gateway reaches READY within one back-off. A stray that changes its
    /// identifier faster than the back-off's delay (here every 60 s) takes every paced connect while it is in range
    /// (documented, LINK.md 5.1: no identifier reaches twelve, and its newer report replaces the gateway's pending
    /// connect); once it has gone the gateway reaches READY within one back-off, a discovery window and a reconnect
    /// back-off. Never a wait with nothing pending.
    @Test func withThePortsScanRulesAStrayKeepsTheGatewayAwayOnlyWhileItIsThere() {
        for ignored in [false, true] {
            let w = echoWorld()
            w.portScanRules = true
            w.echoGateway = false
            w.advertising = false
            w.strayAdvertising = true
            w.startDelaysIgnored = ignored
            // The gateway comes into range during the stray's third connection: from the next scan on both advertise,
            // the gateway's report comes first and the stray's replaces the gateway's paced connect.
            let restart = w.coRec.onState
            w.coRec.onState = { [unowned w] s in
                if s == .authenticating && w.strayConnects == 3 && !w.advertising { w.gateway.start() }
                restart?(s)
            }
            var lastStrayConnect: Int64 = 0
            w.companion.start()
            w.settle()
            for _ in 0..<3_600 where w.companion.state != .ready {
                let before = w.strayConnects
                w.advance(1_000)
                if w.strayConnects != before { lastStrayConnect = w.clock.now }
            }
            #expect(w.companion.state == .ready && w.coRec.authenticated == true, "\(ignored): \(w.companion.state)")
            // With the delay honoured the stray takes every paced connect until its own twelfth; ignored, the gateway's
            // connect starts before the stray's report can replace it.
            #expect(w.strayConnects == (ignored ? 3 : 12) && w.connects == w.strayConnects + 1, "\(ignored): \(w.strayConnects) of \(w.connects)")
            #expect(w.clock.now - lastStrayConnect <= 300_000, "\(ignored): READY \(w.clock.now - lastStrayConnect) ms after the stray's last connect")
        }

        let r = echoWorld()
        r.portScanRules = true
        r.echoGateway = false
        r.advertising = false // the paired gateway is away
        r.strayAdvertising = true
        r.strayIdentity = { [unowned r] in "stray#\(r.clock.now / 60_000)" }
        r.companion.start()
        r.settle()
        for _ in 0..<1_800 { r.advance(1_000) }
        r.gateway.start() // back for an hour, the stray stays
        r.settle()
        var nothingPending = false
        for _ in 0..<3_600 {
            r.advance(1_000)
            if !r.centralHasWork { nothingPending = true }
        }
        #expect(r.connects == r.strayConnects && r.companion.state != .ready && r.companion.peersExcludedAfterRejections == 0,
                "documented: it takes every paced connect while it is there: \(r.connects - r.strayConnects) gateway connect(s)")
        r.strayAdvertising = false
        let gone = r.clock.now
        for _ in 0..<600 where r.companion.state != .ready {
            r.advance(1_000)
            if !r.centralHasWork { nothingPending = true }
        }
        #expect(r.companion.state == .ready && r.coRec.authenticated == true, "\(r.companion.state)")
        #expect(r.clock.now - gone <= 300_000 + Int64(LinkPolicy.discoveryTimeoutMs + LinkPolicy.reconnectMaxBackoffMs),
                "READY \(r.clock.now - gone) ms after the stray left")
        #expect(!nothingPending)
    }

    /// A gateway that holds other keys (re-paired, reinstalled, paired with another iPhone; LINK.md 5.1 "Unanswered
    /// handshakes", review round 5) fails the companion's first handshake message itself and ends the connection, so the
    /// companion sees a lost link in AUTHENTICATING, never a rejection: the reconnect back-off and the gateway's idle
    /// pause pace it, the rejection count stays at zero and there is no hold. Each such handshake is counted as
    /// unanswered, and after ten minutes the hint is due, with nothing else changed: every handshake is still a
    /// RECONNECT, the pin stays and no trust is erased (ADR-0005 amendment 2026-12-06, decisions 2 and 3).
    @Test func aGatewayWithOtherKeysIsNoRejection() {
        let co = ToyNoiseKeyring(secret: 7)
        co.pinned = true // RECONNECT, as for a stored pairing
        let gw = ToyNoiseKeyring(secret: 9)
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: gw), coAuth: NoiseLinkAuthenticator(keyring: co))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        w.settle()
        for _ in 0..<600 { w.advance(1_000) } // ten minutes
        #expect(gw.failures.count >= 2 && gw.failures.allSatisfy { $0.hasSuffix(" responder") }, "\(gw.failures)")
        #expect(co.failures.isEmpty, "the companion's own handshake never fails: \(co.failures)")
        #expect(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on linkLost"), "\(w.coRec.diagnostics.suffix(5))")
        #expect(rejectionLines(w).isEmpty && w.companion.rejectedHandshakesInARow == 0 && w.companion.peersExcludedAfterRejections == 0)
        #expect(w.companion.unansweredHandshakesSinceReady >= LinkPolicy.unansweredHintAfterInARow, "\(w.companion.unansweredHandshakesSinceReady)")
        #expect(w.companion.unansweredHandshakesSinceReady == gw.failures.count, "one per refused message 1")
        #expect(w.companion.notRecognisedHintDue)
        #expect(w.coRec.diagnostics.filter(isHintDueLine).count == 1, "\(unansweredLines(w.coRec).suffix(2))")
        #expect(co.modes.count >= LinkPolicy.unansweredHintAfterInARow && co.modes.allSatisfy { $0 == .reconnect }, "\(co.modes)")
        #expect(co.pinned, "the pin stays")
        #expect(w.coPort.erased == 0, "no trust erased")
        #expect(w.gateway.unansweredHandshakesSinceReady == 0)
    }

    /// The refusal contract before a session exists (LINK.md 5.2 "Failure" and section 6; ADR-0005 amendment 2026-12-06,
    /// decision 1; today's behaviour, locked): whatever the reason the gateway refuses the companion's message 1 (no
    /// pin, other keys, no pairing window, an unknown mode, a handshake record on another channel, a message 1 with a
    /// payload), it hands its transport nothing (counted where the gateway hands units to it, so a unit lost in the drop
    /// would still count), asks for the central's drop once in the same driver turn, before it announces its pause, and
    /// pauses alike; the companion sees only a lost link in AUTHENTICATING. A PAIRING refused at message 3 (a wrong PSK,
    /// or the window closed before message 3) hands its transport message 2 and nothing after it, then the same drop
    /// and pause; the companion, whose XK handshake finished, sees the lost link in NEGOTIATING. No reason reaches the
    /// air. An empty first record (`unexpected first record`) cannot arrive: LF1 refuses an empty record (emptyRecord)
    /// before the authenticator sees it. This runs toy keyrings on a fake clock, so it shows the same units, the same
    /// drop and the same pause for every cause, not the same timing: with a pin or an open window the app's gateway
    /// reads its sealed stored key before it fails (LINK.md 6, an open residual, device check D13). Mirrors the Kotlin
    /// test.
    @Test func everyPreReadyRefusalLooksTheSameOnTheWire() {
        struct Case {
            let name: String
            let reason: (String) -> Bool
            let gw: NoiseKeyring
            let co: LinkAuthenticator
        }
        func pinned() -> ToyNoiseKeyring {
            let k = ToyNoiseKeyring(secret: 7)
            k.pinned = true // RECONNECT, as for a stored pairing
            return k
        }
        let noWindow = ToyNoiseKeyring(secret: 7)
        noWindow.binding = nil
        let cases = [
            Case(name: "no pin", reason: { $0 == "cannot run RECONNECT" },
                 gw: NoPinKeyring(ToyNoiseKeyring(secret: 7)), co: NoiseLinkAuthenticator(keyring: pinned())),
            Case(name: "other keys", reason: { $0.hasPrefix("noise ") },
                 gw: ToyNoiseKeyring(secret: 9), co: NoiseLinkAuthenticator(keyring: pinned())),
            Case(name: "no pairing window", reason: { $0 == "cannot run PAIRING: no pairing window" },
                 gw: noWindow, co: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7))),
            Case(name: "unknown mode", reason: { $0 == "unknown mode" }, gw: ToyNoiseKeyring(secret: 7),
                 co: FirstRecordRewritten(NoiseLinkAuthenticator(keyring: pinned())) { c, r in
                     var changed = r
                     changed[0] = 9
                     return (c, changed)
                 }),
            Case(name: "handshake record on bulk", reason: { $0 == "handshake record on bulk" }, gw: ToyNoiseKeyring(secret: 7),
                 co: FirstRecordRewritten(NoiseLinkAuthenticator(keyring: pinned())) { _, r in (.bulk, r) }),
            Case(name: "a message 1 with a payload", reason: { $0 == "unexpected handshake payload" }, gw: ToyNoiseKeyring(secret: 7),
                 co: FirstRecordRewritten(NoiseLinkAuthenticator(keyring: pinned())) { c, r in (c, r + [1]) }),
        ]
        // Refused at PAIRING message 3: the gateway already sent message 2 (one unit here).
        let wrongPsk = ToyNoiseKeyring(secret: 7)
        wrongPsk.psk = 5
        let atMessage3 = [
            Case(name: "wrong PSK", reason: { $0.hasPrefix("noise ") },
                 gw: ToyNoiseKeyring(secret: 7), co: NoiseLinkAuthenticator(keyring: wrongPsk)),
            Case(name: "window closed before message 3", reason: { $0.hasPrefix("noise PairingRefused") },
                 gw: WindowClosesBeforeMessage3(ToyNoiseKeyring(secret: 7)),
                 co: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7))),
        ]
        let expected = [
            "units handed to the gateway's transport: 0",
            "closeConnection: 1, before the pause: true",
            "gateway: waiting for a new connection in 500 ms (failure 1 in a row)",
            "companion: [\"AUTHENTICATING -> RECONNECTING on linkLost\"]",
        ]
        let expectedAtMessage3 = [
            "units handed to the gateway's transport: 1",
            "closeConnection: 1, before the pause: true",
            "gateway: waiting for a new connection in 500 ms (failure 1 in a row)",
            "companion: [\"AUTHENTICATING -> NEGOTIATING on authenticated\", \"NEGOTIATING -> RECONNECTING on linkLost\"]",
        ]
        for (c, want) in cases.map({ ($0, expected) }) + atMessage3.map({ ($0, expectedAtMessage3) }) {
            let w = World(gwAuth: NoiseLinkAuthenticator(keyring: c.gw), coAuth: c.co)
            w.gateway.start()
            w.companion.start()
            w.settle()
            let gw = w.gwRec.diagnostics
            let failed = gw.filter { $0.hasPrefix("handshake failed: ") }
            #expect(failed.count == 1, "\(c.name): \(gw)")
            #expect(failed.first.map { c.reason(String($0.dropFirst("handshake failed: ".count))) } == true,
                    "\(c.name): \(failed)")
            #expect(w.gwEnds.count == 1, "\(c.name)")
            #expect(w.gwRec.readyCount + w.coRec.readyCount == 0, "\(c.name)")
            guard let pause = gw.firstIndex(where: { $0.hasPrefix("waiting for a new connection in ") }), let end = w.gwEnds.first else {
                Issue.record("\(c.name): no pause or no connection: \(gw)")
                continue
            }
            let observed = [
                "units handed to the gateway's transport: \(end.sentUnits)",
                "closeConnection: \(w.gwCloseAt.count), before the pause: \(w.gwCloseAt.allSatisfy { $0 <= pause })",
                "gateway: \(gw[pause])",
                "companion: \(w.coRec.diagnostics.filter { $0.hasPrefix("AUTHENTICATING -> ") || $0.hasPrefix("NEGOTIATING -> ") })",
            ]
            #expect(observed == want, "\(c.name)")
        }
    }
}

// Unanswered handshakes (LINK.md 5.1 "Unanswered handshakes"; ADR-0005 amendment 2026-12-06, decision 3). Mirrors
// LinkDriverTest.kt.

/// The line logged once the not-answered hint is due (once since the last reset).
private func isHintDueLine(_ line: String) -> Bool {
    guard let re = try? Regex("handshake unanswered \\d+ times over \\d+ s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on") else { return false }
    return line.wholeMatch(of: re) != nil
}

private func unansweredLines(_ r: Recorder) -> [String] { r.diagnostics.filter { $0.hasPrefix("handshake unanswered") } }

/// The line of the `n`-th unanswered handshake, the link ended by `cause` `afterMs` after this side's first record.
private func unansweredLine(_ cause: String, afterMs: Int64, _ n: Int) -> String {
    "handshake unanswered: the link ended (\(cause)) \(afterMs) ms after this side's first handshake record, before any record from the peer: \(n) since the last authenticated READY (transient; nothing changed)"
}

private func pinnedKeyring() -> ToyNoiseKeyring {
    let k = ToyNoiseKeyring(secret: 7)
    k.pinned = true // RECONNECT, as for a stored pairing
    return k
}

/// A handshake that sends one record on CONTROL when it starts, then waits: it never completes by itself.
private final class OneRecordThenWait: LinkAuthenticator {
    var received = 0
    private final class Waiting: LinkHandshake {
        let owner: OneRecordThenWait
        init(_ owner: OneRecordThenWait) { self.owner = owner }
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) { owner.received += 1 }
        func cancel() {}
    }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        send(.control, [1, 2, 3])
        return Waiting(self)
    }
}

/// A handshake that waits for the peer to speak first and sends nothing: it never completes by itself.
private struct WaitsForThePeer: LinkAuthenticator {
    private final class Idle: LinkHandshake {
        func onRecord(_ channel: LinkFraming.Channel, _ record: [UInt8]) {}
        func cancel() {}
    }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake { Idle() }
}

/// An authenticator that can be replaced between handshakes: `inner` at each start.
private final class Swappable: LinkAuthenticator {
    var inner: LinkAuthenticator
    init(_ inner: LinkAuthenticator) { self.inner = inner }
    func start(localRole: SCv1_PeerRole, send: @escaping (LinkFraming.Channel, [UInt8]) -> Void,
               done: @escaping (HandshakeResult) -> Void) -> LinkHandshake {
        inner.start(localRole: localRole, send: send, done: done)
    }
}

/// The companion (Noise, a stored pairing) against a gateway that never answers, whose connects wait until the test
/// answers them (`unansweredAt`); discovery restarts at once on DISCONNECTED, as for the stored pairing's session.
private func silentWorld() -> World {
    let w = World(coAuth: NoiseLinkAuthenticator(keyring: pinnedKeyring()))
    w.silentGateway = true
    w.advertising = true
    w.connectsWait = true
    restartOnDisconnect(w)
    w.companion.start()
    w.settle()
    return w
}

/// At `atMs` (clock time) the silent gateway answers the pending connect; the radio drops it in AUTHENTICATING.
private func unansweredAt(_ w: World, _ atMs: Int64) {
    w.advance(atMs - w.clock.now)
    #expect(w.connectPending, "no pending connect at \(w.clock.now) ms in \(w.companion.state)")
    w.answerConnect()
    w.settle()
    #expect(w.companion.state == .authenticating)
    w.radioLoss()
    w.settle()
}

struct UnansweredHandshakeTests {
    /// The refusal before a session as the companion sees it (LINK.md 5.2 "Failure"): a gateway with other keys fails
    /// message 1 and drops the central in the same turn, so the companion's AUTHENTICATING ends at that drop, by a lost
    /// link, not by its authenticate timeout. Counted as unanswered, never as a rejection.
    @Test func aRefusedReconnectEndsAuthenticatingAtTheGatewaysDrop() {
        let co = pinnedKeyring()
        let gw = ToyNoiseKeyring(secret: 9)
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: gw), coAuth: NoiseLinkAuthenticator(keyring: co))
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(gw.failures == ["RECONNECT responder"], "\(gw.failures)")
        #expect(w.gwCloseAt.count == 1)
        let c = w.coRec.diagnostics
        #expect(c.contains("AUTHENTICATING -> RECONNECTING on linkLost"), "\(c.suffix(5))")
        #expect(!c.contains { $0.hasSuffix(" on timeout") }, "\(c)")
        #expect(unansweredLines(w.coRec) == [unansweredLine("lost link", afterMs: 0, 1)])
        if let counted = c.firstIndex(of: unansweredLine("lost link", afterMs: 0, 1)),
           let lost = c.firstIndex(of: "AUTHENTICATING -> RECONNECTING on linkLost") {
            #expect(counted < lost)
        }
        #expect(w.companion.unansweredHandshakesSinceReady == 1)
        #expect(!w.companion.notRecognisedHintDue)
        #expect(co.failures.isEmpty)
        #expect(rejectionLines(w).isEmpty)
        #expect(w.companion.rejectedHandshakesInARow == 0)
        #expect(w.companion.state == .reconnecting)
    }

    /// A gateway whose drop does not reach the companion (TEST_RESULTS #106): the authenticate timeout still ends it.
    @Test func withoutTheGatewaysDropTheAuthenticateTimeoutStillBounds() {
        let co = pinnedKeyring()
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 9)), coAuth: NoiseLinkAuthenticator(keyring: co))
        w.gatewayDisconnectIgnored = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gwCloseAt.count == 1)
        #expect(w.companion.state == .authenticating)
        w.advance(Int64(LinkPolicy.authenticateTimeoutMs) - 1)
        #expect(w.companion.state == .authenticating)
        #expect(w.companion.unansweredHandshakesSinceReady == 0)
        w.advance(1)
        #expect(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on timeout"), "\(w.coRec.diagnostics.suffix(5))")
        #expect(unansweredLines(w.coRec) == [unansweredLine("authenticate timeout", afterMs: 15_000, 1)])
        #expect(w.companion.unansweredHandshakesSinceReady == 1)
        #expect(rejectionLines(w).isEmpty)
        #expect(co.failures.isEmpty)
    }

    /// Where the refusal work and EV-B04-BG-3 F12 meet on the central (the merge of both): the AUTHENTICATING timer's
    /// firing. A refused RECONNECT whose drop does not reach the companion, with the companion's process suspended past
    /// the limit: the limit still ends the handshake (bounded, not extended), it says how late it fired (F12 option E),
    /// and the handshake is still an unanswered one, with the time since this side's first record (refusal step 3); the
    /// late line comes first. Never a rejection, never the waits' pause rule.
    @Test func aLateAuthenticateTimeoutSaysHowLateAndIsStillAnUnansweredHandshake() {
        let co = pinnedKeyring()
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 9)), coAuth: NoiseLinkAuthenticator(keyring: co))
        w.gatewayDisconnectIgnored = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gwCloseAt.count == 1)
        #expect(w.companion.state == .authenticating)
        w.clock.jump(Int64(LinkPolicy.authenticateTimeoutMs) + 3_000) // the companion's process was suspended meanwhile
        w.advance(0)
        let c = w.coRec.diagnostics
        let late = "AUTHENTICATING limit fired 3000 ms late"
        let unanswered = unansweredLine("authenticate timeout", afterMs: 18_000, 1)
        #expect(c.contains("AUTHENTICATING -> RECONNECTING on timeout"), "\(c.suffix(5))")
        #expect(c.filter { $0 == late }.count == 1, "\(c)")
        #expect(unansweredLines(w.coRec) == [unanswered])
        let lateAt = c.firstIndex(of: late), unansweredAt = c.firstIndex(of: unanswered)
        let timeoutAt = c.firstIndex(of: "AUTHENTICATING -> RECONNECTING on timeout")
        #expect(lateAt != nil && unansweredAt != nil && timeoutAt != nil)
        if let lateAt, let unansweredAt, let timeoutAt {
            #expect(lateAt < unansweredAt)
            #expect(unansweredAt < timeoutAt)
        }
        #expect(w.companion.unansweredHandshakesSinceReady == 1)
        #expect(!c.contains { $0.contains("this side was paused") }, "\(c)")
        #expect(rejectionLines(w).isEmpty)
        #expect(w.companion.rejectedHandshakesInARow == 0)
        #expect(co.failures.isEmpty)
    }

    /// Where the refusal work and EV-B04-BG-3 F12 meet on the gateway (the merge of both): a central that connects
    /// during the gateway's back-off starts its attempt at once (F12 option B), and a gateway that lost the companion's
    /// keys meanwhile refuses that central's RECONNECT. The refusal is unchanged by the attempt: the drop in the failure's
    /// driver turn, before the idle pause is logged, one drop only; then the idle pause (not the reconnect back-off, and
    /// the subscribed central's going is no failed connect for the attempt). The companion sees a lost link in
    /// AUTHENTICATING: an unanswered handshake, never a rejection. With the keys back, both reach READY again.
    @Test func aRefusedCentralThatStartsThePeripheralsAttemptIsDroppedAndTheGatewayPausesIdle() {
        let gw = ToyNoiseKeyring(secret: 7)
        let co = pinnedKeyring()
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: gw), coAuth: NoiseLinkAuthenticator(keyring: co))
        w.gatewayReportsLinkUp = true
        w.gateway.start()
        w.companion.start()
        w.settle()
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        gw.secret = 9 // the gateway no longer holds the companion's keys
        w.radioLoss()
        #expect(w.gateway.state == .reconnecting)
        let gwFrom = w.gwRec.diagnostics.count
        w.advertising = true // a connect that reaches the gateway in its back-off (no time passes)
        w.settle()
        let g = Array(w.gwRec.diagnostics.dropFirst(gwFrom))
        #expect(g.contains("reconnect attempt 1: central connected during the back-off, the attempt starts now"), "\(g)")
        #expect(g.contains("RECONNECTING -> AUTHENTICATING on reconnectSucceeded"), "\(g)")
        #expect(gw.failures == ["RECONNECT responder"], "\(gw.failures)")
        let drops = w.gwCloseAt.filter { $0 >= gwFrom } // the link loss's cleanup closed the old connection before
        #expect(drops.count == 1, "one drop: \(w.gwCloseAt)")
        let pause = w.gwRec.diagnostics.firstIndex { $0.hasPrefix("waiting for a new connection in ") }
        #expect(pause != nil && pause! >= gwFrom, "\(w.gwRec.diagnostics)")
        if let pause, let drop = drops.first {
            #expect(drop <= pause, "the drop comes before the pause is logged")
            #expect(w.gwRec.diagnostics[pause] == "waiting for a new connection in 500 ms (failure 1 in a row)")
        }
        #expect(w.gateway.state == .disconnected)
        #expect(!g.contains { $0.hasSuffix("the central disconnected before subscribing") }, "\(g)")
        #expect(!g.contains { $0.hasPrefix("reconnect attempt 2/") }, "no reconnect back-off after the refusal")
        let c = w.coRec.diagnostics
        #expect(c.contains("AUTHENTICATING -> RECONNECTING on linkLost"), "\(c.suffix(5))")
        #expect(w.companion.unansweredHandshakesSinceReady == 1)
        #expect(rejectionLines(w).isEmpty)
        #expect(w.companion.rejectedHandshakesInARow == 0)
        gw.secret = 7 // the keys are back: the next handshake after the pause succeeds
        w.advance(30_000)
        #expect(w.gateway.state == .ready && w.companion.state == .ready)
        #expect(w.companion.unansweredHandshakesSinceReady == 0, "an authenticated READY resets the count")
    }

    /// The threshold (constants.json link.unanswered_hint): at least six unanswered handshakes since the last
    /// authenticated READY, the first at least two minutes ago, on the driver's clock when read. The line saying so is
    /// logged once, at the first unanswered handshake at which it holds: no timer is armed for it.
    @Test func theHintNeedsSixUnansweredHandshakesOverTwoMinutes() {
        // Five over ten minutes: not due.
        let five = silentWorld()
        for t: Int64 in [0, 150_000, 300_000, 450_000, 600_000] { unansweredAt(five, t) }
        #expect(five.companion.unansweredHandshakesSinceReady == 5)
        #expect(!five.companion.notRecognisedHintDue)
        five.advance(3_600_000)
        #expect(!five.companion.notRecognisedHintDue, "time alone does not make it due")
        #expect(five.coRec.diagnostics.filter(isHintDueLine).isEmpty)

        // Six within 119 999 ms: due 1 ms later, when read; the line waits for the next unanswered handshake.
        let quick = silentWorld()
        for t: Int64 in [0, 20_000, 40_000, 60_000, 80_000, 119_999] { unansweredAt(quick, t) }
        #expect(quick.companion.unansweredHandshakesSinceReady == 6)
        #expect(!quick.companion.notRecognisedHintDue)
        quick.advance(1)
        #expect(quick.companion.notRecognisedHintDue)
        #expect(quick.coRec.diagnostics.filter(isHintDueLine).isEmpty)
        unansweredAt(quick, 150_000)
        #expect(quick.coRec.diagnostics.filter(isHintDueLine) == [
            "handshake unanswered 7 times over 150 s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on",
        ])
        unansweredAt(quick, 200_000)
        #expect(quick.coRec.diagnostics.filter(isHintDueLine).count == 1, "logged once")
        #expect(unansweredLines(quick.coRec).last == unansweredLine("lost link", afterMs: 0, 8))

        // The sixth exactly two minutes after the first: due at once, and said once.
        let six = silentWorld()
        for t: Int64 in [0, 24_000, 48_000, 72_000, 96_000, 120_000] { unansweredAt(six, t) }
        #expect(six.companion.unansweredHandshakesSinceReady == 6)
        #expect(six.companion.notRecognisedHintDue)
        #expect(six.coRec.diagnostics.filter(isHintDueLine) == [
            "handshake unanswered 6 times over 120 s since the last authenticated READY: the gateway may no longer know this iPhone, or the link is disturbed; nothing changed, the search goes on",
        ])
        #expect(unansweredLines(six.coRec).filter { $0.hasPrefix("handshake unanswered:") } == (1...6).map { unansweredLine("lost link", afterMs: 0, $0) })
        #expect(rejectionLines(six).isEmpty)
        #expect(six.companion.rejectedHandshakesInARow == 0)
    }

    /// Nothing but an authenticated READY resets the count (or a new driver): not a reset of the rejection back-off,
    /// not a refreshed connect, a discovery timeout, exhausted reconnect attempts, a rejection, a stop or a development
    /// READY (never authenticated). After that reset a new run of unanswered handshakes counts from one, and its "hint is
    /// due" line is logged again: once per run since the last reset.
    @Test func onlyAnAuthenticatedReadyClearsTheHint() {
        let co = pinnedKeyring()
        let gwAuth = Swappable(NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 9)))
        let coAuth = Swappable(NoiseLinkAuthenticator(keyring: co))
        let w = World(gwAuth: gwAuth, coAuth: coAuth)
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        w.settle()
        for _ in 0..<600 { w.advance(1_000) }
        let n = w.companion.unansweredHandshakesSinceReady
        #expect(n >= LinkPolicy.unansweredHintAfterInARow && w.companion.notRecognisedHintDue, "\(n)")
        func unchanged(_ what: String) {
            #expect(w.companion.unansweredHandshakesSinceReady == n, "\(what)")
            #expect(w.companion.notRecognisedHintDue, "\(what)")
            #expect(!w.coRec.diagnostics.contains { $0.hasPrefix("unanswered handshakes reset") }, "\(what)")
        }

        w.reachable = false // out of range: nothing more is counted
        w.companion.resetRejectionBackoff("app in front")
        w.companion.refreshPendingConnect()
        w.settle()
        unchanged("resetRejectionBackoff, refreshPendingConnect")
        let mark = w.coRec.diagnostics.count
        for _ in 0..<600 { w.advance(1_000) }
        let later = Array(w.coRec.diagnostics[mark...])
        #expect(later.contains("DISCOVERING -> DISCONNECTED on timeout"), "\(later.suffix(10))")
        unchanged("discovery timeouts")

        w.reachable = true
        w.connectsFail = true // every connect fails: the reconnect attempts run out
        let mark2 = w.coRec.diagnostics.count
        for _ in 0..<600 { w.advance(1_000) }
        let failing = Array(w.coRec.diagnostics[mark2...])
        #expect(failing.contains { $0.hasSuffix(" on reconnectExhausted") }, "\(failing.suffix(10))")
        unchanged("failed connects, exhausted reconnect attempts")
        w.connectsFail = false

        w.reachable = false
        w.strayAdvertising = true // a stray echo responder: rejections, then a reset of the back-off
        for _ in 0..<120 where w.companion.rejectedHandshakesInARow == 0 { w.advance(1_000) }
        #expect(w.companion.rejectedHandshakesInARow > 0)
        w.strayAdvertising = false
        w.companion.resetRejectionBackoff("new pairing")
        w.settle()
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("rejection back-off reset (new pairing) after ") })
        unchanged("a rejection and its reset")
        w.companion.stop()
        w.settle()
        w.companion.start()
        w.settle()
        unchanged("stop")

        // A development READY (never authenticated).
        gwAuth.inner = DevelopmentNoAuthentication()
        coAuth.inner = DevelopmentNoAuthentication()
        w.reachable = true
        for _ in 0..<600 where w.companion.state != .ready { w.advance(1_000) }
        #expect(w.companion.state == .ready)
        #expect(w.coRec.authenticated == false)
        unchanged("development READY")

        // An authenticated READY.
        gwAuth.inner = NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 7))
        coAuth.inner = NoiseLinkAuthenticator(keyring: co)
        let ready = w.coRec.readyCount
        w.radioLoss()
        for _ in 0..<600 where w.coRec.readyCount == ready { w.advance(1_000) }
        #expect(w.companion.state == .ready)
        #expect(w.coRec.authenticated == true)
        #expect(w.companion.unansweredHandshakesSinceReady == 0)
        #expect(!w.companion.notRecognisedHintDue)
        #expect(w.coRec.diagnostics.filter { $0.hasPrefix("unanswered handshakes reset") } == ["unanswered handshakes reset (authenticated READY) after \(n)"])
        #expect(w.coRec.diagnostics.filter(isHintDueLine).count == 1, "the first run's due line")

        // The gateway on other keys again: a second run counts from one and logs its own due line.
        gwAuth.inner = NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 9))
        let second = w.coRec.diagnostics.count
        w.radioLoss()
        for _ in 0..<600 { w.advance(1_000) }
        let m = w.companion.unansweredHandshakesSinceReady
        #expect(m >= LinkPolicy.unansweredHintAfterInARow && w.companion.notRecognisedHintDue, "\(m)")
        #expect(w.coRec.diagnostics.dropFirst(second).contains {
            $0.hasPrefix("handshake unanswered: ") && $0.hasSuffix(": 1 since the last authenticated READY (transient; nothing changed)")
        }, "\(unansweredLines(w.coRec).dropFirst(n).prefix(2))")
        #expect(w.coRec.diagnostics.filter(isHintDueLine).count == 2, "once per run: \(w.coRec.diagnostics.filter(isHintDueLine))")
        #expect(w.coRec.diagnostics.dropFirst(second).filter(isHintDueLine).count == 1)
    }

    /// Any whole record from the peer means answered: a peer that answers message 1 and is then rejected (the LT1 echo
    /// test: a rejection, never unanswered), and a handshake that got an answer and then timed out or lost its link.
    @Test func aRecordFromThePeerMeansAnswered() {
        let echo = echoWorld()
        echo.companion.start()
        echo.settle()
        for _ in 0..<300 { echo.advance(1_000) }
        #expect(echo.companion.rejectedHandshakesInARow >= 2)
        #expect(echo.companion.unansweredHandshakesSinceReady == 0)
        #expect(unansweredLines(echo.coRec).isEmpty)

        for lost in [false, true] {
            let auth = OneRecordThenWait()
            let w = World(coAuth: auth)
            w.echoGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            #expect(w.companion.state == .authenticating)
            #expect(auth.received == 1, "the peer answered")
            if lost { w.radioLoss() } else { w.advance(Int64(LinkPolicy.authenticateTimeoutMs)) }
            w.settle()
            let event = lost ? "linkLost" : "timeout"
            #expect(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on \(event)"), "\(w.coRec.diagnostics.suffix(5))")
            #expect(w.companion.unansweredHandshakesSinceReady == 0, "\(event)")
            #expect(unansweredLines(w.coRec).isEmpty)
        }

        // The same handshake against a gateway that never answers: unanswered.
        for lost in [false, true] {
            let w = World(coAuth: OneRecordThenWait())
            w.silentGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            if lost { w.radioLoss() } else { w.advance(Int64(LinkPolicy.authenticateTimeoutMs)) }
            w.settle()
            #expect(w.companion.unansweredHandshakesSinceReady == 1)
        }
    }

    /// Bytes from the peer that are no LF1 record end the link (LF1 error): the peer sent something, so not unanswered.
    @Test func anLf1ErrorFromThePeerIsNotUnanswered() {
        let w = silentWorld()
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .authenticating)
        w.gwEnd?.send([0x10]) // a truncated header
        w.settle()
        #expect(w.coRec.diagnostics.contains { $0.hasPrefix("LF1 error ") && $0.hasSuffix(": link dropped") }, "\(w.coRec.diagnostics.suffix(5))")
        #expect(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on linkLost"))
        #expect(w.companion.unansweredHandshakesSinceReady == 0)
        #expect(unansweredLines(w.coRec).isEmpty)
    }

    /// This side ending the session (closeSession) in AUTHENTICATING is not an unanswered handshake.
    @Test func aLocalCloseIsNotUnanswered() {
        let w = silentWorld()
        w.answerConnect()
        w.settle()
        #expect(w.companion.state == .authenticating)
        w.companion.closeSession()
        w.settle()
        #expect(w.coRec.diagnostics.contains("session closed by this side"))
        #expect(w.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on linkLost"))
        #expect(w.companion.unansweredHandshakesSinceReady == 0)
        #expect(unansweredLines(w.coRec).isEmpty)
    }

    /// Before this side's first handshake record was handed to the transport nothing is counted: a failed connect, a
    /// GATT setup that timed out, a handshake that sends nothing first, a first record whose send throws, and a
    /// failure of this side (no keys). Here the driver catches the throwing send itself and the handshake waits for
    /// its timeout; the Kotlin driver passes the exception to the handshake, a failure of this side (a pre-existing
    /// difference between the drivers, unchanged here): uncounted either way.
    @Test func aLossBeforeTheFirstHandshakeRecordIsNotCounted() {
        // A failed connect.
        let failed = World(coAuth: NoiseLinkAuthenticator(keyring: pinnedKeyring()))
        failed.silentGateway = true
        failed.advertising = true
        failed.connectsFail = true
        restartOnDisconnect(failed)
        failed.companion.start()
        for _ in 0..<120 { failed.advance(1_000) }
        #expect(failed.connects >= 2)
        #expect(failed.companion.unansweredHandshakesSinceReady == 0)

        // Link up, then service discovery and subscribing time out.
        let gatt = silentWorld()
        gatt.linkUpNow()
        gatt.advance(Int64(LinkPolicy.gattSetupTimeoutMs)) // the GATT setup limit from link up (EV-B04-BG-3 F12)
        #expect(gatt.coRec.diagnostics.contains { $0.hasPrefix("CONNECTING -> ") && $0.hasSuffix(" on timeout") }, "\(gatt.coRec.diagnostics.suffix(5))")
        #expect(gatt.companion.unansweredHandshakesSinceReady == 0)

        // A handshake that waits for the peer: the authenticate timeout, then a lost link, in AUTHENTICATING.
        for lost in [false, true] {
            let w = World(coAuth: WaitsForThePeer())
            w.silentGateway = true
            w.advertising = true
            w.companion.start()
            w.settle()
            #expect(w.companion.state == .authenticating)
            if lost { w.radioLoss() } else { w.advance(Int64(LinkPolicy.authenticateTimeoutMs)) }
            w.settle()
            #expect(w.companion.state == .reconnecting)
            #expect(w.companion.unansweredHandshakesSinceReady == 0, "lost: \(lost)")
        }

        // A first record whose send throws (an empty record): not sent, the handshake waits and times out.
        let thrown = World(coAuth: FirstRecordRewritten(NoiseLinkAuthenticator(keyring: pinnedKeyring())) { c, _ in (c, []) })
        thrown.silentGateway = true
        thrown.advertising = true
        thrown.companion.start()
        thrown.settle()
        #expect(thrown.companion.state == .authenticating)
        #expect(thrown.coRec.diagnostics.contains { $0.hasPrefix("handshake record not sent: ") })
        #expect(thrown.coEnd?.sentUnits == 0, "nothing reached the transport")
        thrown.advance(Int64(LinkPolicy.authenticateTimeoutMs))
        #expect(thrown.coRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on timeout"))
        #expect(thrown.companion.unansweredHandshakesSinceReady == 0)

        // No keys: this side fails before it sends anything.
        let keys = FlakyKeyring(pinnedKeyring())
        keys.failNext = 1
        let noKeys = World(coAuth: NoiseLinkAuthenticator(keyring: keys))
        noKeys.silentGateway = true
        noKeys.advertising = true
        noKeys.companion.start()
        noKeys.settle()
        #expect(keys.faults == 1)
        #expect(rejectionLines(noKeys) == [localFailureLine(1, delay: 2_000)])
        #expect(noKeys.companion.unansweredHandshakesSinceReady == 0)
        #expect(unansweredLines(noKeys.coRec).isEmpty)
    }

    /// A pairing (PAIRING, no pin) whose message 1 the gateway refuses (another attempt's payload) is counted alike, and
    /// changes nothing: every handshake stays a PAIRING, nothing is pinned, nothing erased, no rejection.
    @Test func anUnansweredPairingIsCountedButChangesNothing() {
        let gw = ToyNoiseKeyring(secret: 7)
        let co = ToyNoiseKeyring(secret: 7)
        gw.binding = PairingBootstrap.binding(format: 1, flags: 0, attemptId: [1, 2, 3, 4, 5, 6, 7, 8])
        co.binding = PairingBootstrap.binding(format: 1, flags: 0, attemptId: [1, 2, 3, 4, 5, 6, 7, 9])
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: gw), coAuth: NoiseLinkAuthenticator(keyring: co))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        for _ in 0..<600 { w.advance(1_000) }
        #expect(!gw.failures.isEmpty && gw.failures.allSatisfy { $0 == "PAIRING responder" }, "\(gw.failures)")
        #expect(w.companion.unansweredHandshakesSinceReady == gw.failures.count)
        #expect(w.companion.unansweredHandshakesSinceReady >= 1)
        #expect(!co.modes.isEmpty && co.modes.allSatisfy { $0 == .pairing }, "\(co.modes)")
        #expect(!co.pinned && !gw.pinned)
        #expect(w.coPort.erased == 0)
        #expect(rejectionLines(w).isEmpty)
        #expect(w.companion.rejectedHandshakesInARow == 0)
        #expect(w.coRec.readyCount + w.gwRec.readyCount == 0)
    }

    /// The gateway (peripheral) never counts: not as the refusing side, and not when its own record goes unanswered.
    @Test func theGatewayNeverCountsUnanswered() {
        let w = World(gwAuth: NoiseLinkAuthenticator(keyring: ToyNoiseKeyring(secret: 9)),
                      coAuth: NoiseLinkAuthenticator(keyring: pinnedKeyring()))
        restartOnDisconnect(w)
        w.gateway.start()
        w.companion.start()
        for _ in 0..<300 { w.advance(1_000) }
        #expect(w.companion.unansweredHandshakesSinceReady >= 2)
        #expect(w.gateway.unansweredHandshakesSinceReady == 0)
        #expect(!w.gateway.notRecognisedHintDue)
        #expect(unansweredLines(w.gwRec).isEmpty)

        for lost in [false, true] {
            let v = World(gwAuth: OneRecordThenWait(), coAuth: WaitsForThePeer())
            v.gateway.start()
            v.companion.start()
            v.settle()
            #expect(v.gateway.state == .authenticating)
            #expect(v.gwEnds.count == 1 && v.gwEnds.first?.sentUnits == 1, "the gateway sent its record")
            if lost { v.radioLoss() } else { v.advance(Int64(LinkPolicy.authenticateTimeoutMs)) }
            v.settle()
            let event = lost ? "linkLost" : "timeout"
            #expect(v.gwRec.diagnostics.contains("AUTHENTICATING -> RECONNECTING on \(event)"), "\(v.gwRec.diagnostics.suffix(5))")
            #expect(v.gateway.unansweredHandshakesSinceReady == 0, "\(event)")
            #expect(unansweredLines(v.gwRec).isEmpty)
            #expect(v.companion.unansweredHandshakesSinceReady == 0, "the companion sent nothing")
        }
    }
}
