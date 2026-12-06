import Foundation
import SimCompanionProtocol

/// Runs a closure that is only ever invoked on the main queue; lets a non-Sendable closure cross
/// a `@Sendable` GCD boundary. Every `LinkDriver` input in the app happens on the main queue.
final class MainQueueTask: @unchecked Sendable {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
}

/// `LinkClock` on the main queue; time is the monotonic uptime clock.
final class MainQueueLinkClock: LinkClock {
    private struct Timer: LinkTimer {
        let item: DispatchWorkItem
        func cancel() { item.cancel() }
    }

    func nowMs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    func schedule(afterMs delayMs: Int64, _ task: @escaping () -> Void) -> LinkTimer {
        let box = MainQueueTask(task)
        let item = DispatchWorkItem { box.run() }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: item)
        return Timer(item: item)
    }
}

/// The companion's `LinkPort` (LINK.md section 5.1): each discovery uses a fresh
/// `BLECentralTransport` over the process's one `SharedCentral` (ADR-0009 decision 2: no new manager per attempt),
/// which holds the first gateway it finds (`FOUND`, reported as `peerFound`), connects to it when the driver asks
/// (`openConnection`) and reports `ready` once notifications are enabled. That transport is then the connection's
/// `UnitTransport`, so a superseded connection's callbacks are told apart by identity.
///
/// The transport couples the scan and the connect (LINK.md 5.1 "Pending work"): its scan runs next to a held gateway
/// and a pending connect until the link is up (`DISCOVERING_GATT`, reported to the driver as link up);
/// `closeConnection` ends all of it. Each connect it issues once the driver asked is reported (`connectStarted`), so
/// that the driver re-issues a pending connect only one discovery window after it really started.
///
/// Rejected session setups (LINK.md 5.1 "Pending work", rejection back-off): the driver counts each peer's failures
/// apart by `lastPeer`, the CoreBluetooth identifier of the peripheral whose connection last became ready. When it asks
/// (`excludeLastPeer(forMs:)`) that peripheral is passed over by every later transport of this port until its window
/// ends (`CentralLinkRules.PassedOver`): its scan reports change nothing (`CentralLinkRules.scanResult`, `excluded`),
/// while the scan goes on for any other. Identifiers are kept in memory for this session only and never logged;
/// `readmitExcludedPeers` forgets them.
///
/// Main queue only, like `BLECentralTransport`.
final class CentralLinkPort: LinkPort {
    weak var driver: LinkDriver?
    var onLine: ((String) -> Void)?
    /// L2CAP channels (ADR-0008; WS-W): opens channels on the ready control link's peripheral.
    var l2cap: CentralL2capConnector?

    private var current: BLECentralTransport?
    /// The current link's peripheral, for the restart summary's in-memory comparison only; never logged.
    var linkedPeripheralIdentifier: UUID? { current?.linkedPeripheralIdentifier }
    private var connected = false
    private let central: SharedCentral
    /// Peripherals passed over after rejected session setups (`excludeLastPeer`), by CoreBluetooth identifier, each until
    /// its window ends.
    private var excluded = CentralLinkRules.PassedOver<UUID>()
    /// The peripheral of the last connection that became ready: the one a rejected session setup is about.
    private var lastLinked: UUID?

    init(central: SharedCentral) { self.central = central }

    func startDiscovery() {
        if let old = current {
            // A new discovery replaces any earlier attempt. Retired now (it neither scans nor connects any more, also on
            // a Bluetooth state change delivered before its deferred stop); its CoreBluetooth calls come later.
            current = nil
            old.retire()
            later { old.stop() }
        }
        connected = false
        let t = BLECentralTransport(central: central, connectAsked: false) // the driver asks (openConnection)
        t.onPhase = { [weak self, weak t] phase, detail in
            guard let self, let t, self.current === t else { return }
            self.phase(phase, detail, of: t)
        }
        t.onNote = { [weak self, weak t] line in
            guard let self, let t, self.current === t else { return }
            self.onLine?(line)
        }
        t.onL2CAPChannel = { [weak self, weak t] channel, error in
            guard let self, let t, self.current === t else { return }
            self.l2cap?.opened(channel, error)
        }
        t.isExcluded = { [weak self] id in self?.excluded.contains(id, nowMs: CentralLinkPort.windowNowMs()) ?? false }
        current = t
        t.start()
    }

    func stopDiscovery() {
        // Only a transport that is still looking is stopped; one that found the gateway holds it for `openConnection`
        // or is connecting, and keeps its scan next to it until the link is up.
        guard let t = current else { return }
        switch t.phase {
        case .idle, .waitingForBluetooth, .scanning, .poweredOff:
            current = nil
            t.retire()
            later { t.stop() }
        default:
            break
        }
    }

    /// The transport connects to the gateway it holds, or else to the first one its scan finds.
    func openConnection() { current?.openConnection() }

    /// The same, with a start delay left to CoreBluetooth: the connect is pending at once (it can wake the app), and
    /// starts when the driver's back-off ends, whether or not the app runs then.
    func openConnection(startDelayMs: Int64) { current?.openConnection(startDelayMs: startDelayMs) }

    func closeConnection() {
        guard let t = current else { return }
        current = nil
        connected = false
        l2capGone()
        t.retire() // at once, like a replaced discovery's transport
        // Outside the CoreBluetooth callback that may have led here. `close`, not `stop`: the units already queued
        // (often a Close record) reach the gateway before the link drops.
        later { t.close() }
    }

    /// The driver's key for the peer of the last connection that became ready (rejection back-off): compared only,
    /// never logged.
    var lastPeer: AnyHashable? { lastLinked.map { AnyHashable($0) } }

    /// The driver: that peer's session setup was rejected again (rejection back-off). Called right after
    /// `closeConnection()`, so the peripheral is the one `lastLinked` recorded when that connection became ready.
    func excludeLastPeer(forMs: Int64) {
        guard let id = lastLinked else {
            onLine?("BLE no peripheral to pass over")
            return
        }
        let now = Self.windowNowMs()
        excluded.passOver(id, forMs: forMs, nowMs: now)
        onLine?("BLE peripheral passed over for \(forMs) ms after rejected handshakes (\(excluded.count(nowMs: now)) passed over); the scan goes on")
    }

    /// The driver reset the rejection back-off: every peripheral passed over may be connected to again. A transport
    /// that only scans starts a new scan, so that one its scan already reported is reported again.
    func readmitExcludedPeers() {
        let n = excluded.readmitAll()
        guard n > 0 else { return }
        onLine?("BLE \(n) peripheral(s) passed over are looked for again")
        current?.rescan()
    }

    /// The clock of the windows: monotonic and, unlike `MainQueueLinkClock`'s uptime, it goes on while the iPhone
    /// sleeps (`CLOCK_MONOTONIC`, as `SecureNoise`'s pairing window), so that a window ends after its length in real
    /// time also in the background, where the phone sleeps between Bluetooth events (review round 7).
    private static func windowNowMs() -> Int64 { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000) }

    func eraseTrust() {
        onLine?("revoke: no pairing material is stored by this development session")
    }

    private func l2capGone() {
        l2cap?.transport = nil
        l2cap?.linkGone()
    }

    /// Runs `work` on the main queue after the current callback returns.
    private func later(_ work: @escaping () -> Void) {
        let task = MainQueueTask(work)
        DispatchQueue.main.async { task.run() }
    }

    private func phase(_ p: BLECentralTransport.Phase, _ detail: String?, of t: BLECentralTransport) {
        onLine?("BLE \(p.rawValue)\(detail.map { " (\($0))" } ?? "")")
        switch p {
        case .found:
            driver?.peerFound()
        case .connecting:
            // A connect the driver did not ask for (a restored peripheral taken over) is reported as found. One it asked
            // for is reported as issued, with its start delay: the driver's refresh window counts from here, also when
            // the transport connects only at its scan's report (a refreshed connect) or replaces the pending connect.
            if t.connectAsked {
                driver?.connectStarted(startDelayMs: t.connectStartDelayMs)
            } else {
                driver?.peerFound()
            }
        case .discovering:
            driver?.linkUp() // didConnect: from here the driver bounds service discovery and subscribing
        case .ready:
            connected = true
            lastLinked = t.peripheralIdentifier
            l2cap?.transport = t
            driver?.connected(t)
        case .disconnected, .failed:
            current = nil
            l2capGone()
            if connected {
                connected = false
                driver?.linkLost(t)
            } else {
                driver?.connectFailed()
            }
        case .poweredOff, .unauthorized, .unsupported:
            // While still looking the transport waits for Bluetooth itself; an open link is gone.
            if connected {
                current = nil
                connected = false
                l2capGone()
                driver?.linkLost(t)
            }
        default:
            break
        }
    }
}
