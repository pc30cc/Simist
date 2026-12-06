// Decisions of the companion's GATT central that need no CoreBluetooth (LINK.md 5.1 "Pending work"; ADR-0009
// amendment 2026-12-05). The app's `BLECentralTransport` and `SharedCentral` (App/, built only by Xcode) only carry
// them out, so the rules themselves are tested on Linux. iOS only: the Android gateway is the peripheral, it neither
// scans nor connects, and it has no state restoration, so there is no Kotlin counterpart.

public enum CentralLinkRules {
    /// Where one transport of the central stands.
    public enum Stage: Sendable {
        /// Scanning for the gateway's service; nothing found yet.
        case looking
        /// The scan found the gateway and holds it until the driver asks to connect (`openConnection`); the scan goes on.
        case found
        /// A connect is pending (asked by the driver, or a peripheral iOS restored); the link is not up.
        case connectPending
        /// The link is up (`didConnect`): service discovery, subscribing, then the session.
        case linkUp
    }

    public enum ScanResult: Equatable, Sendable {
        /// Connect to it (the driver has asked for a connect already). The service scan keeps running next to it.
        case connect
        /// Hold it and report it (`peerFound`): the driver decides when to connect, so that its back-off can pace
        /// connects to a gateway that keeps failing them. The scan keeps running.
        case holdForConnect
        /// Another peripheral advertises the service while one is held: the newer one is held instead (an unbonded
        /// gateway's new address looks like a new peripheral). Not reported again.
        case replaceHeld
        /// Another peripheral advertises the service while a connect is pending: the advertisement seen now replaces
        /// the pending connect (the old address may never answer). Trust still comes only from the handshake.
        case replacePendingConnect
        /// The peripheral already held or being connected to: nothing changes.
        case keep
        /// The link is up: the scan was stopped there, a late result changes nothing. Also any result for a peripheral
        /// the port passes over after rejected session setups (`LinkPort.excludeLastPeer`): the scan goes on for others.
        case ignore
    }

    /// What a scan result does at `stage`; `samePeripheral` tells whether it is the peripheral held or being connected
    /// to, `connectAsked` whether the driver has asked this transport to connect, `excluded` whether the port passes
    /// that peripheral over (LINK.md 5.1 "Pending work", rejection back-off): it is never held, connected to or used to
    /// replace a held peripheral or a pending connect.
    public static func scanResult(at stage: Stage, samePeripheral: Bool, connectAsked: Bool,
                                  excluded: Bool = false) -> ScanResult {
        if excluded { return .ignore }
        switch stage {
        case .looking: return connectAsked ? .connect : .holdForConnect
        case .found: return samePeripheral ? .keep : .replaceHeld
        case .connectPending: return samePeripheral ? .keep : .replacePendingConnect
        case .linkUp: return .ignore
        }
    }

    /// The peripherals the central passes over after rejected session setups (LINK.md 5.1 "Pending work", rejection
    /// back-off; `LinkPort.excludeLastPeer(forMs:)`), each until its window ends: its scan reports are ignored meanwhile
    /// (`scanResult`, `excluded`). A window ends by itself, since the identifier it is keyed on (iOS: CoreBluetooth's,
    /// derived from the over-the-air address) is not authenticated: a peer advertising from the paired gateway's address
    /// could otherwise get the gateway passed over until the owner acted (review round 7). Passing a peer over again
    /// starts its window again; a reset readmits every peer at once. Times are on one monotonic clock (iOS:
    /// `CLOCK_MONOTONIC`, which goes on while the phone sleeps, so a window lasts its length in real time). A window's
    /// end is only noticed at the peer's next scan report: iOS reports a peripheral once per scan, so that is the next
    /// new scan (in front the discovery restart every 30 s; in the background a Bluetooth event, a refresh or the app's
    /// restart after a failure). In memory only; the identifiers are never logged.
    public struct PassedOver<ID: Hashable> {
        private var untilMs: [ID: Int64] = [:]

        public init() {}

        /// Passes `id` over for `forMs` from `nowMs`.
        public mutating func passOver(_ id: ID, forMs: Int64, nowMs: Int64) { untilMs[id] = nowMs + max(0, forMs) }

        /// Whether a scan report of `id` is ignored at `nowMs`.
        public func contains(_ id: ID, nowMs: Int64) -> Bool { (untilMs[id] ?? .min) > nowMs }

        /// How many peers are passed over at `nowMs`.
        public func count(nowMs: Int64) -> Int { untilMs.values.filter { $0 > nowMs }.count }

        /// Readmits every peer (a reset of the back-off); returns how many were listed, windows ended or not.
        @discardableResult
        public mutating func readmitAll() -> Int {
            let n = untilMs.count
            untilMs.removeAll()
            return n
        }
    }

    /// The start delay of a connect that replaces a pending one (`replacePendingConnect`): what is left of the replaced
    /// connect's delay, so that a connect the driver paced after a failed connection (LINK.md 5.1 "Pending work") stays
    /// paced and starts when the replaced one would have. `startsAtMs` is when the replaced connect's delay ends, 0 for
    /// a connect without one; both times are on the clock of the driver's back-off.
    public static func replacementStartDelayMs(startsAtMs: Int64, nowMs: Int64) -> Int64 {
        startsAtMs > nowMs ? startsAtMs - nowMs : 0
    }

    /// The driver asks to connect (`openConnection`): whether the transport connects to the peripheral it holds now.
    /// While it still looks it connects to the first one its scan reports; with a connect pending or the link up there
    /// is nothing to do.
    public static func connectsOnOpen(at stage: Stage?) -> Bool { stage == .found }

    /// The service scan runs until the link is up, also next to a held peripheral and a pending connect: never a wait
    /// with nothing pending that could wake the app, and a newer advertisement of the gateway can replace a connect
    /// that will not complete.
    public static func scanRuns(at stage: Stage) -> Bool { stage != .linkUp }

    public enum BluetoothNotOn: Equatable, Sendable {
        /// Nothing of this transport is gone: it scans again once Bluetooth is on.
        case waitForBluetooth
        /// A held peripheral, a pending connect or a link went with the radio, without any other callback: the
        /// transport fails, so that the driver learns of it (`connectFailed`, or `linkLost` once ready) and looks again.
        case endPendingWork
    }

    /// What a Bluetooth state other than powered on (off, resetting, unknown, unauthorized, unsupported) does to a
    /// transport at `stage` (nil: it neither looks nor connects, e.g. it waits for Bluetooth already).
    public static func bluetoothNotOn(at stage: Stage?) -> BluetoothNotOn {
        switch stage {
        case .found, .connectPending, .linkUp: return .endPendingWork
        case .looking, nil: return .waitForBluetooth
        }
    }

    /// The central manager's state (`CBManagerState`, mirrored so that the rule needs no CoreBluetooth).
    public enum ManagerState: Sendable, CaseIterable { case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn }

    /// Whether a state update makes `SharedCentral` forget every restored peripheral no transport has taken over, with
    /// the restored scan. Every state other than powered on does, `unknown` included, the same reading as
    /// `bluetoothNotOn` for the transports: CoreBluetooth documents that a state below powered on implies that scanning
    /// has stopped and any connected peripherals have been disconnected (`centralManagerDidUpdateState`), and no
    /// didDisconnect reports them; below powered off its `CBPeripheral` objects are no longer valid at all. A restored
    /// connection kept listed would take the disconnect of a later connection to the same peripheral away from its
    /// transport (review round 5); one forgotten that still stood is not left holding the gateway either when it
    /// completes later: a connection with no owner is dropped at once.
    public static func forgetsRestored(in state: ManagerState) -> Bool { state != .poweredOn }

    /// The state of a peripheral iOS restored (`CBPeripheralState`, mirrored so that the rule needs no CoreBluetooth).
    public enum RestoredState: Sendable { case disconnected, connecting, connected, disconnecting }

    public enum Restored: Equatable, Sendable {
        /// A connect the old process left pending: no link and no session exist on it yet, so it is kept as the next
        /// transport's pending connect (not cancelled): it is the pending Bluetooth event that wakes the app.
        case keepPendingConnect
        /// The same, while no link session will run in this process: cancelled, and still offered if one starts later.
        case cancelPendingConnect
        /// A connection no transport of this process made: dropped, so that the gateway also forgets the old session;
        /// offered for a new connect after its disconnect. A restored BLE link is never a valid session.
        case dropConnection
        /// Not connected: offered to the next transport, which connects to it next to its service scan.
        case offerForConnect
    }

    /// What `SharedCentral` does with a restored peripheral that no transport has taken over yet, in the state it is in
    /// now: when iOS restores it at launch, when Bluetooth is on and the restoration is settled, and again when a kept
    /// pending connect completes before a transport took it over (it is `.connected` then, and dropped).
    public static func restored(_ state: RestoredState, sessionWillRun: Bool) -> Restored {
        switch state {
        case .connected: return .dropConnection
        case .connecting: return sessionWillRun ? .keepPendingConnect : .cancelPendingConnect
        case .disconnected, .disconnecting: return .offerForConnect
        }
    }

    /// Whether a scan iOS restored goes on once the restoration is settled: only with a session in this process, or
    /// while a transport of it already scans.
    public static func restoredScanContinues(sessionWillRun: Bool, transportScanning: Bool) -> Bool {
        if sessionWillRun { return true }
        return transportScanning
    }

    public enum RestoredConnectEnded: Equatable, Sendable {
        /// Another peripheral iOS restored waits: connect to it next, as the first was (the scan runs next to it).
        case adoptNextRestored
        /// No other restored peripheral: start a new scan and look again (iOS reports a peripheral once per scan, and
        /// the running scan may have reported the gateway while the restored connect was pending).
        case rescan
        /// Not a restored connect, or its link was up: the transport fails as before, and the driver counts a failed
        /// connection.
        case fail
    }

    /// What ends a transport's pending connect before its link is up (a failed connect, or a disconnect before
    /// `didConnect`). A connect to a peripheral iOS restored (ADR-0009 decision 3: the old process's pending connect,
    /// taken over at launch; `restored`) is no connect the driver paced or asked for: its end is no failed connection, so
    /// the driver neither leaves CONNECTING nor paces its next connects with a start delay (EV-B04-BG-3 F12: after an
    /// iPhone restart the restored connects failed and each counted, so later connects went out with start delays that
    /// iOS refused). The transport goes on with the next restored peripheral (`anotherRestored`), or else with a new
    /// scan, whose report the driver's pending ask connects to at once. Any other connect, and a link that was up, fails.
    public static func restoredConnectEnded(restored: Bool, linkWasUp: Bool, anotherRestored: Bool) -> RestoredConnectEnded {
        guard restored, !linkWasUp else { return .fail }
        return anotherRestored ? .adoptNextRestored : .rescan
    }

    /// The restart summary (EV-B04-BG-3 F12 option E): one line per process, at its first authenticated READY. Yes or no
    /// only: whether iOS restored this process's Bluetooth state, and whether the READY's peripheral is one iOS restored
    /// (`SharedCentral` compares the identifiers in memory; none is ever logged; nil: no peripheral to compare with), with
    /// how many restored connects ended before link up (`restoredConnectEnded`) and, when known, the process's CPU time.
    public static func restartSummary(restored: Bool, readyOnRestored: Bool?, restoredConnectsEnded: Int, cpuMs: Int64?) -> String {
        func yesNo(_ b: Bool) -> String { b ? "yes" : "no" }
        var parts = ["iOS restored Bluetooth state \(yesNo(restored))",
                     "READY on a restored peripheral \(readyOnRestored.map(yesNo) ?? "unknown")",
                     "restored connects ended before link up \(restoredConnectsEnded)"]
        if let cpuMs { parts.append("process CPU \(cpuMs) ms") }
        return "restart summary (first authenticated READY of this process): " + parts.joined(separator: ", ")
    }
}
