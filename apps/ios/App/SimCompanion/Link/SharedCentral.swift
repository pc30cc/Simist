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
/// Restoration (`CentralLinkRules.restored`; ADR-0009 decision 3, amended 2026-12-05): a restored peripheral is
/// untrusted and the old session keys died with the old process (ADR-0008 decision 7). A restored *connected*
/// peripheral is disconnected once Bluetooth is on; after its disconnect it is offered to the next transport that looks
/// for the gateway, which connects to it again (a pending connect, next to its service-filtered scan), so both phones
/// run a fresh RECONNECT handshake. A restored *pending connect* has no link and no session yet: it is kept, not
/// cancelled, and the next transport takes it over (it is the pending Bluetooth event that can wake the app); if it
/// completes before a transport took it over, it is a connection no transport made and is dropped like a restored one.
/// A restored scan, and a kept pending connect, continue when a session will run, and are stopped otherwise. Nothing
/// but the CoreBluetooth objects is restored.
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

    /// Service-filtered scan (a background scan must name its services; iOS merges duplicates there).
    func startScan(for t: BLECentralTransport) {
        guard let m = manager, m.state == .poweredOn else { return }
        scanner = t
        m.scanForPeripherals(withServices: [BLECentralTransport.service], options: nil)
    }

    func stopScan(for t: BLECentralTransport) {
        guard scanner === t else { return }
        scanner = nil
        manager?.stopScan()
    }

    func connect(_ p: CBPeripheral, for t: BLECentralTransport) {
        guard let m = manager, m.state == .poweredOn else { return }
        owners[p.identifier] = Weak(t)
        m.connect(p, options: nil) // also for a kept pending connect taken over (CentralLinkRules.restored(.connecting))
    }

    func cancel(_ p: CBPeripheral, for t: BLECentralTransport) {
        if let o = owners[p.identifier], o.transport === t || o.transport == nil { owners.removeValue(forKey: p.identifier) }
        manager?.cancelPeripheralConnection(p)
    }

    /// A restored peripheral (disconnected again by this process) for a fresh connection, at most once.
    func takeRestoredPeripheral() -> CBPeripheral? {
        restoredForAdoption.isEmpty ? nil : restoredForAdoption.removeFirst()
    }

    // MARK: Restoration

    /// Once Bluetooth is on: drop restored connections (a new handshake must run on a new connection), and keep or stop
    /// the restored scan.
    private func settleRestoration(_ m: CBCentralManager) {
        guard !restorationSettled, m.state == .poweredOn else { return }
        restorationSettled = true
        for p in restoredConnected {
            m.cancelPeripheralConnection(p)
        }
        if !restoredConnected.isEmpty {
            onLine?("BLE restored connection(s) dropped: \(restoredConnected.count); a new connection runs a new handshake")
        }
        if restoredScan && !sessionWillRun && scanner == nil {
            m.stopScan()
            onLine?("BLE restored scan stopped: no session in this process")
        } else if restoredScan {
            onLine?("BLE restored scan continues with the session")
        }
        let kept = restoredForAdoption.filter { $0.state == .connecting && owners[$0.identifier] == nil }
        if !kept.isEmpty && !sessionWillRun {
            for p in kept { m.cancelPeripheralConnection(p) } // still offered if a session starts later
            onLine?("BLE restored pending connect(s) cancelled: \(kept.count); no session in this process")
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
        var connected = 0
        var pending = 0
        for p in peripherals {
            p.delegate = self // adopted; the transport that connects to it again takes it over
            switch CentralLinkRules.restored(Self.restoredState(p.state)) {
            case .dropConnection:
                connected += 1
                restoredConnected.append(p)
            case .keepPendingConnect:
                pending += 1
                restoredForAdoption.append(p) // not cancelled: the next transport takes over the pending connect
            case .offerForConnect:
                restoredForAdoption.append(p)
            }
        }
        restorationSettled = false
        onLine?("BLE state restored by iOS: \(peripherals.count) peripheral(s), \(connected) connected, scan=\(restoredScan ? "yes" : "no"), \(pending) pending connect(s) kept")
        settleRestoration(central)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        settleRestoration(central)
        for c in clients.values { c.transport?.centralStateChanged(central) }
        clients = clients.filter { $0.value.transport != nil }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        scanner?.discovered(peripheral, rssi: RSSI)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        if let t = owners[peripheral.identifier]?.transport { return t.peripheralConnected(peripheral) }
        if let i = restoredForAdoption.firstIndex(where: { $0 === peripheral }) {
            // A kept pending connect completed before a transport took it over: a connection no transport made is
            // dropped like a restored connection (CentralLinkRules.restored(.connected)), and offered again after its
            // disconnect (a new connection, a new handshake).
            restoredForAdoption.remove(at: i)
            restoredConnected.append(peripheral)
            central.cancelPeripheralConnection(peripheral)
            onLine?("BLE restored pending connect completed before a link took it over: dropped; a new connection runs a new handshake")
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
