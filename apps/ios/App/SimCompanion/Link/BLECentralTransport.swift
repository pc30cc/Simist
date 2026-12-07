import CoreBluetooth
import Foundation
import SimCompanionProtocol

/// The companion's GATT central (packages/protocol/LINK.md section 6): finds the gateway's
/// service, subscribes to its notifications, and carries LF1 units as one write-without-response
/// (companion → gateway) or one notification (gateway → companion) each.
///
/// Threading: the central manager runs on the main queue, so every delegate callback, the
/// `UnitTransport` calls and the `onPhase` callbacks happen on the main thread. Create, use and
/// release it on the main thread only.
///
/// The manager is the process's one `SharedCentral` (ADR-0009 decision 2): it routes its delegate callbacks here by
/// peripheral (connect, disconnect) and to the transport that scans (discovery). A transport may first be offered a
/// peripheral iOS restored (`SharedCentral.takeRestoredPeripheral`): it connects to it (a pending connect) while its
/// scan runs. Every connection discovers the service and the characteristics again and subscribes again; nothing of a
/// restored connection is reused.
///
/// Pending work (LINK.md 5.1 "Pending work", rules in `CentralLinkRules`): the service scan runs until the link is up,
/// also next to a held gateway and a pending connect, so that a Bluetooth event can always wake the app; a pending
/// connect has no deadline (the driver bounds only service discovery and subscribing, from `DISCOVERING_GATT` on, and
/// re-issues a connect that stays pending); a gateway that the scan finds while a connect to another peripheral is
/// pending replaces that connect (an unbonded gateway's new address looks like a new peripheral). For the link
/// session (`connectAsked` false) the scan only holds the gateway it finds (`FOUND`) and connects when the driver asks
/// (`openConnection`), so that the driver's back-off paces connects to a gateway that keeps failing them; the LT1 link
/// test connects at once. A Bluetooth state other than powered on fails a transport that held, connected to or was
/// linked to the gateway (no other callback reports that loss), so the driver looks again.
///
/// Flow control: units wait in a `BoundedUnitQueue` and are written only while CoreBluetooth
/// reports `canSendWriteWithoutResponse`; `peripheralIsReady(toSendWriteWithoutResponse:)` resumes
/// the drain. A full queue fails the link instead of growing.
///
/// Closing: `close()` on an open link first lets the queued units reach the gateway (a Close record is usually the
/// last one), then disconnects. `cancelPeripheralConnection` does not wait for writes without response: at a session
/// renewal the gateway never saw the iPhone's Close(SHUTDOWN) (TEST_RESULTS #137, P4). After the queue drains, one
/// read of the discovery-info characteristic is the barrier: ATT handles requests in order, so its answer means the
/// earlier writes were received. A disconnect, a service change or `closeFlushTimeoutMs` ends the wait as well.
///
/// Trust: none. The first peripheral advertising the service is used; it is not authorized here
/// (the ADR-0005 handshake does that, above this layer). Its identifier and name are not logged.
final class BLECentralTransport: NSObject, UnitTransport {
    enum Phase: String {
        case idle = "IDLE"
        case waitingForBluetooth = "WAITING_FOR_BLUETOOTH"
        case poweredOff = "BLUETOOTH_OFF"
        case unauthorized = "NOT_ALLOWED"
        case unsupported = "UNSUPPORTED"
        case scanning = "SCANNING"
        case found = "FOUND"
        case connecting = "CONNECTING"
        case discovering = "DISCOVERING_GATT"
        case subscribing = "SUBSCRIBING"
        case ready = "READY"
        case disconnected = "DISCONNECTED"
        case failed = "FAILED"
    }

    // Computed: CBUUID is not Sendable, so it cannot be a global stored constant in Swift 6.
    static var service: CBUUID { CBUUID(string: BleIdentifiers.serviceUUID) }
    static var companionToGateway: CBUUID { CBUUID(string: BleIdentifiers.characteristicCompanionToGatewayUUID) }
    static var gatewayToCompanion: CBUUID { CBUUID(string: BleIdentifiers.characteristicGatewayToCompanionUUID) }
    static var discoveryInfo: CBUUID { CBUUID(string: BleIdentifiers.characteristicDiscoveryInfoUUID) }
    /// ATT attribute values are at most 512 bytes, whatever the MTU.
    static let maxAttributeValueBytes = 512
    static let defaultUnitBytes = 20
    /// The longest `close()` waits for the queued units to reach the gateway before it disconnects anyway.
    static let closeFlushTimeoutMs = 1_000

    var onPhase: ((Phase, String?) -> Void)?
    /// One-off lines of the transport that are no phase (a restored peripheral's connect that ended before link up, a
    /// long wait to send).
    var onNote: ((String) -> Void)?
    var onDiscoveryInfo: (([UInt8]) -> Void)?
    /// L2CAP channels (ADR-0008; WS-W): `peripheral(_:didOpen:error:)` of this link's peripheral, forwarded as is.
    /// The GATT link does not use or wait for it.
    var onL2CAPChannel: ((CBL2CAPChannel?, Error?) -> Void)?

    private(set) var phase: Phase = .idle
    private let shared: SharedCentral
    private var central: CBCentralManager? { shared.manager }
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var infoCharacteristic: CBCharacteristic?
    /// Set while `close()` waits for the queued units to go out; `nil` otherwise.
    private var closeFlush: DispatchWorkItem?
    private var barrierSent = false
    private var queue = BoundedUnitQueue(maxUnits: 8_192, maxBytes: 262_144)
    /// Waits for the stack to take more writes, one line per wait (`SendWaitMeter`, EV-B04-BG-3 F12 option E).
    private var sendWait = SendWaitMeter()
    private var receive: (([UInt8]) -> Void)?
    private var wanted = false
    /// Whether this transport connects to the gateway its scan finds: at once (the LT1 link test), or once the driver
    /// asked (`openConnection`; the LK1 session's port creates it with false).
    private(set) var connectAsked: Bool
    /// The signal strength of the held gateway, for the `CONNECTING` line.
    private var heldRSSI: Int?
    /// When the pending connect's start delay ends (uptime ms, the driver's clock); 0 for a connect without one. A connect
    /// that replaces it keeps the rest of the delay (`CentralLinkRules.replacementStartDelayMs`).
    private var connectStartsAtMs: Int64 = 0
    /// The start delay the last connect was issued with (0: at once), for the port's `connectStarted` report.
    private(set) var connectStartDelayMs: Int64 = 0
    /// The identifier of the peripheral this link is up with, for the restart summary's in-memory comparison
    /// (`SharedCentral.restartFacts`); never logged.
    var linkedPeripheralIdentifier: UUID? { stage == .linkUp ? peripheral?.identifier : nil }
    /// The pending connect is one to a peripheral iOS restored (`adoptRestored`), not one the driver asked for or paced:
    /// its end before link up is no failed connection (`CentralLinkRules.restoredConnectEnded`, EV-B04-BG-3 F12).
    private var restoredConnect = false
    /// Peripherals the port passes over after rejected session setups, each until its window ends
    /// (`CentralLinkPort.excludeLastPeer(forMs:)`): their scan reports change nothing (`CentralLinkRules.scanResult`,
    /// `excluded`). None for the LT1 link test.
    var isExcluded: (UUID) -> Bool = { _ in false }

    /// The peripheral held, being connected to or linked; for the port's `lastPeer`, never logged.
    var peripheralIdentifier: UUID? { peripheral?.identifier }

    init(central: SharedCentral, connectAsked: Bool = true) {
        shared = central
        self.connectAsked = connectAsked
        super.init()
    }

    var maxUnitBytes: Int {
        guard let p = peripheral else { return Self.defaultUnitBytes }
        return min(p.maximumWriteValueLength(for: .withoutResponse), Self.maxAttributeValueBytes)
    }

    /// Start scanning. The first call creates the central manager, which shows the system
    /// Bluetooth permission prompt if the user has not answered it yet.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        wanted = true
        shared.register(self)
        if let central, central.state != .unknown {
            centralStateChanged(central)
        } else {
            set(.waitingForBluetooth)
            shared.ensureManager()
        }
    }

    /// The port replaced this transport (`CentralLinkPort`): from now on it neither scans nor connects, whatever happens
    /// before its deferred `stop()` or `close()` runs. `SharedCentral` reports a Bluetooth state change to every
    /// registered transport in no fixed order; without this a replaced transport could take the scan over after the
    /// current one (or take a restored peripheral) and its deferred `stop()` would then end the only scan, leaving the
    /// current transport scanning with no scan running. The CoreBluetooth calls stay in the deferred `stop()`/`close()`.
    func retire() { wanted = false }

    func stop() {
        closeFlush?.cancel()
        closeFlush = nil
        barrierSent = false
        wanted = false
        shared.stopScan(for: self)
        if let p = peripheral { shared.cancel(p, for: self) }
        resetLink()
        shared.unregister(self)
        set(.idle)
    }

    func send(_ unit: [UInt8]) {
        guard closeFlush == nil else { return } // closing: nothing new after the last record
        do {
            try queue.offer(unit)
        } catch {
            fail("send queue full (\(error))")
            return
        }
        pump()
    }

    func onReceive(_ handler: @escaping ([UInt8]) -> Void) { receive = handler }

    /// The driver asks to connect: to the held gateway now, or else to the first one the scan reports. A start delay
    /// (the driver's pacing after a failed connection, LINK.md 5.1 "Pending work") applies to the held gateway: the
    /// connect is pending at once, so that it can wake the app, and CoreBluetooth starts it when the delay is over
    /// (`SharedCentral.connect`). A gateway reported later is connected to at once.
    func openConnection(startDelayMs: Int64 = 0) {
        connectAsked = true
        guard CentralLinkRules.connectsOnOpen(at: stage), let p = peripheral else { return }
        let rssi = heldRSSI.map { "RSSI \($0) dBm" }
        let delay = startDelayMs > 0 ? "starts in \(startDelayMs) ms" : nil
        connect(p, [rssi, delay].compactMap { $0 }.joined(separator: ", "), startDelayMs: startDelayMs)
    }

    /// Opens an L2CAP channel to `psm` on the connected gateway (ADR-0008); the result arrives through
    /// `onL2CAPChannel`. False when the GATT link is not ready. The PSM comes only from an authenticated offer.
    func openL2CAPChannel(psm: Int) -> Bool {
        guard phase == .ready, closeFlush == nil, let p = peripheral, let v = UInt16(exactly: psm) else { return false }
        p.openL2CAPChannel(CBL2CAPPSM(v))
        return true
    }

    /// Ends the link after the queued units have reached the gateway (see "Closing" above). Idempotent.
    func close() {
        receive = nil
        guard closeFlush == nil else { return }
        guard phase == .ready, peripheral != nil, infoCharacteristic != nil else { return stop() }
        wanted = false
        shared.stopScan(for: self)
        // Strong reference: the transport stays alive until the flush ends, even when nothing else holds it.
        let task = MainQueueTask { [self] in finishClose() }
        let item = DispatchWorkItem { task.run() }
        closeFlush = item
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.closeFlushTimeoutMs), execute: item)
        pump()
    }

    // MARK: - Internals

    private func finishClose() {
        guard closeFlush != nil else { return }
        stop()
    }

    private func set(_ p: Phase, _ detail: String? = nil) {
        phase = p
        onPhase?(p, detail)
    }

    private func fail(_ reason: String) {
        if closeFlush != nil { return finishClose() } // the link ended while closing: nothing left to wait for
        shared.stopScan(for: self)
        if let p = peripheral { shared.cancel(p, for: self) }
        resetLink()
        set(.failed, reason)
    }

    private func resetLink() {
        // Only its own delegate: a newer transport may have connected to the same CBPeripheral object (iOS keeps one per
        // peripheral) and set itself as its delegate before this transport's deferred stop()/close() runs.
        if peripheral?.delegate === self { peripheral?.delegate = nil }
        peripheral = nil
        heldRSSI = nil
        connectStartsAtMs = 0
        connectStartDelayMs = 0
        restoredConnect = false
        writeCharacteristic = nil
        notifyCharacteristic = nil
        infoCharacteristic = nil
        if let line = sendWait.linkEnded(queued: queue.count, nowMs: Self.uptimeMs()) { onNote?(line) }
        queue.clear()
    }

    private func scanIfPossible(_ central: CBCentralManager) {
        guard wanted, central.state == .poweredOn, peripheral == nil else { return }
        shared.startScan(for: self)
        if let p = shared.takeRestoredPeripheral() {
            adoptRestored(p)
        } else {
            set(.scanning)
        }
    }

    /// A peripheral iOS restored (untrusted, no session on it): connect to it (or take over the connect the old process
    /// left pending) while the scan keeps looking. At once, also before the driver asks: the port reports it as found.
    private func adoptRestored(_ p: CBPeripheral) {
        connect(p, "restored peripheral, pending connect")
        restoredConnect = true
    }

    /// A connect to a restored peripheral ended before its link came up (`why`: the connect failed, or a disconnect
    /// before `didConnect`). True when it is handled here as no failed connection (`CentralLinkRules.restoredConnectEnded`,
    /// LINK.md 5.1 "Restoration"): the next restored peripheral, or a new scan whose report the driver's pending ask
    /// connects to at once; the driver stays in CONNECTING and paces nothing. `cancel`: the failed connect is cancelled
    /// as `fail` does; a disconnect is not (SharedCentral already dropped the owner, and a second cancel would bring
    /// another late didDisconnect).
    private func restoredConnectEnded(_ why: String, cancel: Bool) -> Bool {
        guard wanted, closeFlush == nil, let p = peripheral, let central, central.state == .poweredOn else { return false }
        let next = CentralLinkRules.restoredConnectEnded(restored: restoredConnect, linkWasUp: stage == .linkUp,
                                                         anotherRestored: shared.hasRestoredPeripheral)
        guard next != .fail else { return false }
        if cancel { shared.cancel(p, for: self) }
        resetLink()
        shared.noteRestoredConnectEnded()
        let then = next == .adoptNextRestored ? "the next restored peripheral" : "a new scan"
        onNote?("BLE restored peripheral's pending connect ended before link up (\(why)): not a failed connection; \(then)")
        if next == .adoptNextRestored, let r = shared.takeRestoredPeripheral() {
            adoptRestored(r)
            return true
        }
        // A new scan: the running one may have reported the gateway already, and iOS reports a peripheral once per scan.
        shared.startScan(for: self)
        set(.scanning)
        return true
    }

    /// A pending connect; the scan keeps running next to it (`CentralLinkRules.scanRuns`).
    private func connect(_ p: CBPeripheral, _ detail: String?, startDelayMs: Int64 = 0) {
        restoredConnect = false // a connect the driver asked for (or a scan report's replacement): it fails as before
        peripheral = p
        connectStartsAtMs = startDelayMs > 0 ? Self.uptimeMs() + startDelayMs : 0
        connectStartDelayMs = max(0, startDelayMs)
        set(.connecting, detail?.isEmpty == true ? nil : detail)
        shared.connect(p, for: self, startDelayMs: startDelayMs)
    }

    /// The clock of `MainQueueLinkClock` (monotonic uptime), which the driver's back-off is timed by.
    private static func uptimeMs() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    /// The rules' view of this transport's phase; nil while it does not look for or connect to the gateway.
    private var stage: CentralLinkRules.Stage? {
        switch phase {
        case .scanning: return .looking
        case .found: return .found
        case .connecting: return .connectPending
        case .discovering, .subscribing, .ready: return .linkUp
        default: return nil
        }
    }

    /// The port readmitted the peripherals it passed over: a new scan while this transport only looks, so that one its
    /// scan already reported (and passed over) is reported again (iOS reports a peripheral once per scan).
    func rescan() {
        guard wanted, closeFlush == nil, phase == .scanning, let central, central.state == .poweredOn else { return }
        shared.startScan(for: self)
    }

    /// `SharedCentral`: a restored connection was dropped and may be connected to again.
    func restoredPeripheralAvailable() {
        guard wanted, phase == .scanning, peripheral == nil, let p = shared.takeRestoredPeripheral() else { return }
        adoptRestored(p)
    }

    private func pump() {
        guard phase == .ready, let p = peripheral, let c = writeCharacteristic else { return }
        while let unit = queue.peek(), p.canSendWriteWithoutResponse {
            p.writeValue(Data(unit), for: c, type: .withoutResponse)
            queue.poll()
        }
        if let line = sendWait.pumped(queued: queue.count, nowMs: Self.uptimeMs()) { onNote?(line) }
        if closeFlush != nil, queue.peek() == nil, !barrierSent, let info = infoCharacteristic {
            barrierSent = true
            p.readValue(for: info)
        }
    }
}

/// Callbacks of the shared manager, routed here by `SharedCentral`.
extension BLECentralTransport {
    func centralStateChanged(_ central: CBCentralManager) {
        if central.state == .poweredOn { return scanIfPossible(central) }
        if CentralLinkRules.bluetoothNotOn(at: stage) == .endPendingWork {
            // The held gateway, the pending connect or the link went with the radio; no other callback says so.
            return fail("Bluetooth \(Self.bluetoothStateName(central.state))")
        }
        resetLink()
        switch central.state {
        case .poweredOff: set(.poweredOff)
        case .unauthorized: set(.unauthorized)
        case .unsupported: set(.unsupported)
        default: set(.waitingForBluetooth)
        }
    }

    private static func bluetoothStateName(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return "off"
        case .resetting: return "resetting"
        case .unauthorized: return "not allowed"
        case .unsupported: return "unsupported"
        case .poweredOn: return "on"
        default: return "state unknown"
        }
    }

    func discovered(_ peripheral: CBPeripheral, rssi RSSI: NSNumber) {
        guard wanted, closeFlush == nil, let stage else { return }
        let rssi = "RSSI \(RSSI.intValue) dBm"
        switch CentralLinkRules.scanResult(at: stage, samePeripheral: peripheral === self.peripheral,
                                           connectAsked: connectAsked, excluded: isExcluded(peripheral.identifier)) {
        case .connect:
            connect(peripheral, rssi)
        case .holdForConnect:
            self.peripheral = peripheral
            heldRSSI = RSSI.intValue
            set(.found, rssi) // the port reports peerFound; the driver asks for the connect (openConnection)
        case .replaceHeld:
            self.peripheral = peripheral
            heldRSSI = RSSI.intValue
        case .replacePendingConnect:
            // A paced connect stays paced: the new one starts when the replaced one would have (LINK.md 5.1).
            let rest = CentralLinkRules.replacementStartDelayMs(startsAtMs: connectStartsAtMs, nowMs: Self.uptimeMs())
            if let old = self.peripheral { shared.cancel(old, for: self) }
            connect(peripheral, rssi + ", replaces the pending connect" + (rest > 0 ? ", starts in \(rest) ms" : ""),
                    startDelayMs: rest)
        case .keep, .ignore:
            break
        }
    }

    func peripheralConnected(_ peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        // The link is up: the scan ends here, and the driver's GATT setup limit starts.
        if !CentralLinkRules.scanRuns(at: .linkUp) { shared.stopScan(for: self) }
        peripheral.delegate = self
        set(.discovering)
        peripheral.discoverServices([Self.service])
    }

    func peripheralFailedToConnect(_ peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        let why = "connect failed: \(Self.errorText(error))"
        if restoredConnectEnded(why, cancel: true) { return }
        fail(why)
    }

    /// An error's text with its domain and code (EV-B04-BG-3: iOS refused delayed connects and only the text was
    /// logged). Never an identifier.
    static func errorText(_ error: Error?) -> String {
        guard let error else { return "unknown" }
        let ns = error as NSError
        return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
    }

    func peripheralDisconnected(_ peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        if closeFlush != nil { return finishClose() }
        if stage == .connectPending, restoredConnectEnded("disconnected: \(Self.errorText(error))", cancel: false) { return }
        // A connect that ends before the link is up leaves the scan kept next to it: it ends here, as in `fail`, or it
        // would run on with no transport to take its results (no cancel: SharedCentral already dropped the owner, and
        // a second cancel would bring another late didDisconnect).
        shared.stopScan(for: self)
        resetLink()
        set(.disconnected, error.map { Self.errorText($0) })
    }
}

extension BLECentralTransport: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            return fail("service discovery failed: \(error?.localizedDescription ?? "service missing")")
        }
        peripheral.discoverCharacteristics(
            [Self.companionToGateway, Self.gatewayToCompanion, Self.discoveryInfo], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let chars = service.characteristics ?? []
        guard error == nil,
              let w = chars.first(where: { $0.uuid == Self.companionToGateway }),
              let n = chars.first(where: { $0.uuid == Self.gatewayToCompanion }) else {
            return fail("characteristic discovery failed: \(error?.localizedDescription ?? "characteristic missing")")
        }
        writeCharacteristic = w
        notifyCharacteristic = n
        if let info = chars.first(where: { $0.uuid == Self.discoveryInfo }) {
            infoCharacteristic = info
            peripheral.readValue(for: info)
        }
        set(.subscribing)
        peripheral.setNotifyValue(true, for: n)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.gatewayToCompanion else { return }
        if let error { return fail("subscribe failed: \(error.localizedDescription)") }
        if characteristic.isNotifying {
            set(.ready, "unit \(maxUnitBytes) bytes")
            pump()
        } else if phase == .ready {
            fail("notifications stopped")
        }
    }

    /// The gateway's GATT database changed, e.g. its app was stopped while the radio link stayed up
    /// (TEST_RESULTS #82): the characteristics this link used are gone, so the link is.
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard invalidatedServices.contains(where: { $0.uuid == Self.service }) else { return }
        fail("gateway service invalidated")
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if closeFlush != nil {
            // The barrier's answer (or its error): the gateway has handled every earlier write.
            if barrierSent && characteristic.uuid == Self.discoveryInfo { finishClose() }
            return
        }
        guard error == nil, let value = characteristic.value else { return }
        switch characteristic.uuid {
        case Self.gatewayToCompanion: receive?([UInt8](value))
        case Self.discoveryInfo: onDiscoveryInfo?([UInt8](value))
        default: break
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pump()
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard peripheral == self.peripheral else { return }
        onL2CAPChannel?(channel, error)
    }
}
