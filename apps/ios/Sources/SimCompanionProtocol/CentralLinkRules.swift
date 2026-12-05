// Decisions of the companion's GATT central that need no CoreBluetooth (LINK.md 5.1 "Pending work"; ADR-0009
// amendment 2026-12-05). The app's `BLECentralTransport` and `SharedCentral` (App/, built only by Xcode) only carry
// them out, so the rules themselves are tested on Linux. iOS only: the Android gateway is the peripheral, it neither
// scans nor connects, and it has no state restoration, so there is no Kotlin counterpart.

public enum CentralLinkRules {
    /// Where one connection attempt of the central stands.
    public enum Stage: Sendable {
        /// Scanning for the gateway's service; nothing found yet.
        case looking
        /// A connect is pending (found by the scan, or a peripheral iOS restored); the link is not up.
        case connectPending
        /// The link is up (`didConnect`): service discovery, subscribing, then the session.
        case linkUp
    }

    public enum ScanResult: Equatable, Sendable {
        /// Connect to it. The service scan keeps running next to the pending connect.
        case connect
        /// Another peripheral advertises the service while a connect is pending: the advertisement seen now replaces
        /// the pending connect (an unbonded gateway's new address looks like a new peripheral; the old one may never
        /// answer). Trust still comes only from the handshake.
        case replacePendingConnect
        /// The peripheral already being connected to: its pending connect goes on.
        case keepPendingConnect
        /// The link is up: the scan was stopped there, a late result changes nothing.
        case ignore
    }

    /// What a scan result does at `stage`; `samePeripheral` tells whether it is the peripheral being connected to.
    public static func scanResult(at stage: Stage, samePeripheral: Bool) -> ScanResult {
        switch stage {
        case .looking: return .connect
        case .connectPending: return samePeripheral ? .keepPendingConnect : .replacePendingConnect
        case .linkUp: return .ignore
        }
    }

    /// The service scan runs until the link is up, also next to a pending connect: never a wait with nothing pending
    /// that could wake the app, and a newer advertisement of the gateway can replace a connect that will not complete.
    public static func scanRuns(at stage: Stage) -> Bool { stage != .linkUp }

    /// The state iOS restored a peripheral in (`CBPeripheralState`, mirrored so that the rule needs no CoreBluetooth).
    public enum RestoredState: Sendable { case disconnected, connecting, connected, disconnecting }

    public enum Restored: Equatable, Sendable {
        /// A connect the old process left pending: no link and no session exist on it yet, so it is kept as the next
        /// transport's pending connect (not cancelled): it is the pending Bluetooth event that wakes the app.
        case keepPendingConnect
        /// A connection of the old process: dropped, so that the gateway also forgets the old session; offered for a
        /// new connect after its disconnect. A restored BLE link is never a valid session.
        case dropConnection
        /// Not connected: offered to the next transport, which connects to it next to its service scan.
        case offerForConnect
    }

    /// What `SharedCentral` does with a peripheral iOS restored in `state`. Also applied when a kept pending connect
    /// completes before any transport took it over: it is then a connection no transport made, and is dropped.
    public static func restored(_ state: RestoredState) -> Restored {
        switch state {
        case .connecting: return .keepPendingConnect
        case .connected: return .dropConnection
        case .disconnected, .disconnecting: return .offerForConnect
        }
    }
}
