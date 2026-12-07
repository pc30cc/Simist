import CoreBluetooth
import Foundation
import SimCompanionProtocol

/// The one `CBCentralManager` of the process (ADR-0009 decisions 2 and 3), owned by `CompanionLinkService`.
///
/// Created with `CBCentralManagerOptionRestoreIdentifierKey` = `restoreIdentifier` so that iOS can relaunch the app in
/// the background for its Bluetooth events and hand back the peripherals and the scan it was running. A SwiftUI app is
/// scene based and its launch options carry no identifiers, so the manager is created with the same identifier on every
/// launch (`createIfAuthorized()` at process start; `ensureManager()` when a link first needs it).
///
/// The per-connection `BLECentralTransport`s share it: the manager's delegate callbacks are routed to the transport
/// that scans (`didDiscover`), to the transport that owns a peripheral (`didConnect`, `didFailToConnect`,
/// `didDisconnectPeripheral`) and to every registered transport (`centralManagerDidUpdateState`). No transport makes a
/// manager of its own.
///
/// Restoration (ADR-0009 decision 3, amended 2026-12-05): a restored peripheral is untrusted and the old session keys
/// died with the old process (ADR-0008 decision 7). Every decision is `CentralLinkRules.restored` /
/// `restoredScanContinues` (tested on Linux); this class only carries them out. A restored *connected* peripheral is
/// disconnected once Bluetooth is on; after its disconnect it is offered to the next transport that looks for the
/// gateway, which connects to it again (a pending connect, next to its service-filtered scan), so both phones run a
/// fresh RECONNECT handshake. A restored *pending connect* has no link and no session yet: it is kept, not cancelled,
/// and the next transport takes it over (it is the pending Bluetooth event that can wake the app); if it completes
/// before a transport took it over, it is judged again as a connection no transport made, and dropped. A restored scan,
/// and a kept pending connect, continue when a session will run, and are stopped otherwise. Nothing but the
/// CoreBluetooth objects is restored.
///
/// Main queue only (the manager delivers on the main queue). Logs carry counts and states only, never identifiers.
final class SharedCentral: NSObject {
    /// Fixed for the app; never derived from a device or a user.
    static let restoreIdentifier = "com.example.simcompanion.companion.central"

    private final class Weak {
        weak var transport: BLECentralTransport?
        init(_ t: BLECentralTransport) { transport = t }
    }

    private(set) var manager: CBCentralManager?
    var onLine: ((String) -> Void)?
    /// Set by the service at launch: whether a link session will run in this process (a restored scan is kept only then).
    var sessionWillRun = false

    private var clients: [ObjectIdentifier: Weak] = [:]
    private weak var scanner: BLECentralTransport?
    private var owners: [UUID: Weak] = [:]
    /// Restored peripherals that were connected: disconnected once Bluetooth is on, then offered for a new connection.
    private var restoredConnected: [CBPeripheral] = []
    /// Restored peripherals ready to be connected again (pending connect) by the next transport that looks, including
    /// connects the old process left pending (kept, still connecting).
    private var restoredForAdoption: [CBPeripheral] = []
    private var restoredScan = false
    private var restorationSettled = true
    /// iOS restored state at this launch (`willRestoreState`), and the identifiers of every peripheral it restored: in
    /// memory only, for the restart summary's yes/no (`restartFacts`); never logged.
    private var stateRestored = false
    private var restoredIdentifiers: Set<UUID> = []
    private var restoredConnectsEnded = 0

    var state: CBManagerState { manager?.state ?? .unknown }

    /// At process start: create the manager now (needed for restoration) only when Bluetooth is already allowed, so that
    /// a launch never shows the permission prompt by itself.
    func createIfAuthorized() {
        guard manager == nil, CBManager.authorization == .allowedAlways else { return }
        _ = ensureManager()
    }

    /// The manager, created on first use (which shows the Bluetooth prompt if the user has not answered it yet).
    @discardableResult
    func ensureManager() -> CBCentralManager {
        dispatchPrecondition(condition: .onQueue(.main))
        if let manager { return manager }
        let m = CBCentralManager(delegate: self, queue: .main,
                                 options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier])
        manager = m
        return m
    }

    // MARK: Transports

    func register(_ t: BLECentralTransport) { clients[ObjectIdentifier(t)] = Weak(t) }

    func unregister(_ t: BLECentralTransport) {
        clients.removeValue(forKey: ObjectIdentifier(t))
        if scanner === t { stopScan(for: t) }
        owners = owners.filter { $0.value.transport != nil && $0.value.transport !== t }
    }

    /// Service-filtered scan (a background scan must name its services; iOS merges duplicates there). Always a new scan:
    /// a running one (an earlier transport's, whose deferred `stop()` comes later, or a restored one) is stopped first.
    /// iOS reports a peripheral once per scan and documents a repeated `scanForPeripherals` only as replacing the
    /// parameters, so a transport that starts looking (a back-off, a refreshed connect) would otherwise not see a
    /// gateway the running scan already reported (EV-B04-BG-1 B9: the connect that completed came from a new scan).
    func startScan(for t: BLECentralTransport) {
        guard let m = manager, m.state == .poweredOn else { return }
        scanner = t
        if m.isScanning { m.stopScan() }
        m.scanForPeripherals(withServices: [BLECentralTransport.service], options: nil)
    }

    func stopScan(for t: BLECentralTransport) {
        guard scanner === t else { return }
        scanner = nil
        if let m = manager, m.state == .poweredOn { m.stopScan() } // a scan ends with the radio anyway
    }

    /// `startDelayMs` > 0: CoreBluetooth starts the connect that much later (`CBConnectPeripheralOptionStartDelayKey`,
    /// in seconds). The connect is pending at once, so it can wake the app, and the delay is not a timer of this process
    /// (the driver's pacing after a failed connection, LINK.md 5.1 "Pending work").
    func connect(_ p: CBPeripheral, for t: BLECentralTransport, startDelayMs: Int64 = 0) {
        guard let m = manager, m.state == .poweredOn else { return }
        owners[p.identifier] = Weak(t)
        // No longer waiting for adoption, also when the transport's scan reported it rather than taking it over: a later
        // transport must not take the stale entry as a restored pending connect (and skip the refresh's cancel).
        restoredForAdoption.removeAll { $0 === p }
        // Also for a kept pending connect taken over (CentralLinkRules.restored(.connecting)).
        let options: [String: Any]? = startDelayMs > 0
            ? [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: Double(startDelayMs) / 1_000)] : nil
        m.connect(p, options: options)
    }

    /// Cancels `t`'s connect or connection to `p`, and nothing of another transport: an earlier transport's deferred
    /// `stop()` must not cancel the connect a newer transport made to the same peripheral meanwhile.
    func cancel(_ p: CBPeripheral, for t: BLECentralTransport) {
        if let o = owners[p.identifier]?.transport, o !== t { return }
        owners.removeValue(forKey: p.identifier)
        // A connect or connection ends with the radio anyway (CentralLinkRules.bluetoothNotOn).
        if let m = manager, m.state == .poweredOn { m.cancelPeripheralConnection(p) }
    }

    /// A restored peripheral (disconnected again by this process) for a fresh connection, at most once.
    func takeRestoredPeripheral() -> CBPeripheral? {
        restoredForAdoption.isEmpty ? nil : restoredForAdoption.removeFirst()
    }

    /// Whether a restored peripheral waits to be taken over (`takeRestoredPeripheral`).
    var hasRestoredPeripheral: Bool { !restoredForAdoption.isEmpty }

    /// A transport's connect to a restored peripheral ended before link up (`CentralLinkRules.restoredConnectEnded`).
    func noteRestoredConnectEnded() { restoredConnectsEnded += 1 }

    /// For the restart summary (`CentralLinkRules.restartSummary`), once per process: whether iOS restored state, how
    /// many restored connects ended before link up, and whether `id` (the peripheral of the first authenticated READY)
    /// is one iOS restored. The identifiers are compared here, in memory, and never logged.
    func restartFacts(readyOn id: UUID?) -> (restored: Bool, readyOnRestored: Bool?, restoredConnectsEnded: Int) {
        (stateRestored, id.map { restoredIdentifiers.contains($0) }, restoredConnectsEnded)
    }

    // MARK: Restoration

    /// Once Bluetooth is on: carry out the rules for every restored peripheral no transport has taken over (drop the
    /// connections: a new handshake must run on a new connection; keep or cancel the pending connects), and keep or
    /// stop the restored scan.
    private func settleRestoration(_ m: CBCentralManager) {
        guard !restorationSettled, m.state == .poweredOn else { return }
        restorationSettled = true
        var toDrop = restoredConnected
        var cancelled = 0
        for p in restoredForAdoption where owners[p.identifier] == nil {
            switch CentralLinkRules.restored(Self.restoredState(p.state), sessionWillRun: sessionWillRun) {
            case .dropConnection: toDrop.append(p) // completed meanwhile
            case .cancelPendingConnect:
                m.cancelPeripheralConnection(p) // still offered if a session starts later
                cancelled += 1
            case .keepPendingConnect, .offerForConnect: break
            }
        }
        for p in toDrop { drop(p, m) }
        if !toDrop.isEmpty {
            onLine?("BLE restored connection(s) dropped: \(toDrop.count); a new connection runs a new handshake")
        }
        if restoredScan && !CentralLinkRules.restoredScanContinues(sessionWillRun: sessionWillRun,
                                                                   transportScanning: scanner != nil) {
            m.stopScan()
            onLine?("BLE restored scan stopped: no session in this process")
        } else if restoredScan {
            onLine?("BLE restored scan continues with the session")
        }
        if cancelled > 0 {
            onLine?("BLE restored pending connect(s) cancelled: \(cancelled); no session in this process")
        }
    }

    /// `CentralLinkRules.Restored.dropConnection`: disconnected now, offered for a new connection after its disconnect.
    private func drop(_ p: CBPeripheral, _ m: CBCentralManager) {
        restoredForAdoption.removeAll { $0 === p }
        if !restoredConnected.contains(where: { $0 === p }) { restoredConnected.append(p) }
        m.cancelPeripheralConnection(p)
    }

    /// Any state other than powered on (off, resetting, unknown, unauthorized, unsupported;
    /// `CentralLinkRules.forgetsRestored`): every restored connection, pending connect and scan went with the radio, and
    /// CoreBluetooth reports none of them (no didDisconnect for a link that ends with the radio, as
    /// `CentralLinkRules.bluetoothNotOn` says for the transports). A restored connection whose drop's didDisconnect had
    /// not come yet would otherwise stay listed, and a later link of a transport to the same peripheral would end in
    /// the stale-entry branch of didDisconnect, unseen by its owner (review round 5). The transports scan again once
    /// Bluetooth is on, and the scan finds the gateway. `.unknown` too (review round 6): it used to be skipped, while
    /// the transports fail on it; a forgotten pending connect that still completes has no owner and is dropped at once.
    private func forgetRestored() {
        let n = restoredConnected.count + restoredForAdoption.count
        restoredConnected.removeAll()
        restoredForAdoption.removeAll()
        restoredScan = false
        if n > 0 { onLine?("BLE restored peripheral(s) forgotten: \(n); they went with the radio, a new scan finds the gateway") }
    }

    private static func managerState(_ s: CBManagerState) -> CentralLinkRules.ManagerState {
        switch s {
        case .poweredOn: return .poweredOn
        case .poweredOff: return .poweredOff
        case .resetting: return .resetting
        case .unauthorized: return .unauthorized
        case .unsupported: return .unsupported
        default: return .unknown
        }
    }

    private static func restoredState(_ s: CBPeripheralState) -> CentralLinkRules.RestoredState {
        switch s {
        case .connecting: return .connecting
        case .connected: return .connected
        case .disconnecting: return .disconnecting
        default: return .disconnected
        }
    }
}

extension SharedCentral: CBCentralManagerDelegate {
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let services = dict[CBCentralManagerRestoredStateScanServicesKey] as? [CBUUID] ?? []
        restoredScan = services.contains(BLECentralTransport.service)
        stateRestored = true
        restoredIdentifiers.formUnion(peripherals.map(\.identifier))
        var connected = 0
        var pending = 0
        for p in peripherals {
            p.delegate = self // adopted; the transport that connects to it again takes it over
            // Only sorted here: CoreBluetooth takes commands once Bluetooth is on (settleRestoration carries them out).
            switch CentralLinkRules.restored(Self.restoredState(p.state), sessionWillRun: sessionWillRun) {
            case .dropConnection:
                connected += 1
                restoredConnected.append(p)
            case .keepPendingConnect:
                pending += 1
                restoredForAdoption.append(p) // not cancelled: the next transport takes over the pending connect
            case .cancelPendingConnect, .offerForConnect:
                restoredForAdoption.append(p)
            }
        }
        restorationSettled = false
        onLine?("BLE state restored by iOS: \(peripherals.count) peripheral(s), \(connected) connected, scan=\(restoredScan ? "yes" : "no"), \(pending) pending connect(s) kept")
        settleRestoration(central)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        settleRestoration(central)
        if CentralLinkRules.forgetsRestored(in: Self.managerState(central.state)) { forgetRestored() }
        for c in clients.values { c.transport?.centralStateChanged(central) }
        clients = clients.filter { $0.value.transport != nil }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        scanner?.discovered(peripheral, rssi: RSSI)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if let t = owners[peripheral.identifier]?.transport { return t.peripheralConnected(peripheral) }
        guard restoredForAdoption.contains(where: { $0 === peripheral }) else {
            // A connect no transport owns completed: one whose owner a late didDisconnect of an earlier cancel took away
            // (LINK.md 5.1 "Pending work", the known race). Nothing uses it, and the gateway serves one central and stops
            // advertising while connected, so no scan would find it: dropped at once. Its didDisconnect has no owner.
            central.cancelPeripheralConnection(peripheral)
            onLine?("BLE connection with no owner dropped")
            return
        }
        // A kept pending connect completed before a transport took it over: judged again in its new state.
        switch CentralLinkRules.restored(.connected, sessionWillRun: sessionWillRun) {
        case .dropConnection:
            drop(peripheral, central) // offered again after its disconnect: a new connection, a new handshake
            onLine?("BLE restored pending connect completed before a link took it over: dropped; a new connection runs a new handshake")
        case .keepPendingConnect, .cancelPendingConnect, .offerForConnect:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        owners.removeValue(forKey: peripheral.identifier)?.transport?.peripheralFailedToConnect(peripheral, error: error)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if let i = restoredConnected.firstIndex(where: { $0 === peripheral }) {
            // A restored connection this process dropped: now offered for a fresh connection.
            restoredConnected.remove(at: i)
            restoredForAdoption.append(peripheral)
            scanner?.restoredPeripheralAvailable()
            return
        }
        owners.removeValue(forKey: peripheral.identifier)?.transport?.peripheralDisconnected(peripheral, error: error)
    }
}

/// Placeholder delegate of restored peripherals until a transport connects to them again (nothing is read from them).
extension SharedCentral: CBPeripheralDelegate {}
