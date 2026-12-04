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
/// Flow control: units wait in a `BoundedUnitQueue` and are written only while CoreBluetooth
/// reports `canSendWriteWithoutResponse`; `peripheralIsReady(toSendWriteWithoutResponse:)` resumes
/// the drain. A full queue fails the link instead of growing.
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

    var onPhase: ((Phase, String?) -> Void)?
    var onDiscoveryInfo: (([UInt8]) -> Void)?

    private(set) var phase: Phase = .idle
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeCharacteristic: CBCharacteristic?
    private var notifyCharacteristic: CBCharacteristic?
    private var queue = BoundedUnitQueue(maxUnits: 8_192, maxBytes: 262_144)
    private var receive: (([UInt8]) -> Void)?
    private var wanted = false

    var maxUnitBytes: Int {
        guard let p = peripheral else { return Self.defaultUnitBytes }
        return min(p.maximumWriteValueLength(for: .withoutResponse), Self.maxAttributeValueBytes)
    }

    /// Start scanning. The first call creates the central manager, which shows the system
    /// Bluetooth permission prompt if the user has not answered it yet.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        wanted = true
        if let central {
            scanIfPossible(central)
        } else {
            set(.waitingForBluetooth)
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stop() {
        wanted = false
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        resetLink()
        set(.idle)
    }

    func send(_ unit: [UInt8]) {
        do {
            try queue.offer(unit)
        } catch {
            fail("send queue full (\(error))")
            return
        }
        pump()
    }

    func onReceive(_ handler: @escaping ([UInt8]) -> Void) { receive = handler }

    func close() {
        stop()
        receive = nil
    }

    // MARK: - Internals

    private func set(_ p: Phase, _ detail: String? = nil) {
        phase = p
        onPhase?(p, detail)
    }

    private func fail(_ reason: String) {
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        resetLink()
        set(.failed, reason)
    }

    private func resetLink() {
        peripheral?.delegate = nil
        peripheral = nil
        writeCharacteristic = nil
        notifyCharacteristic = nil
        queue.clear()
    }

    private func scanIfPossible(_ central: CBCentralManager) {
        guard wanted, central.state == .poweredOn, peripheral == nil else { return }
        central.scanForPeripherals(withServices: [Self.service], options: nil)
        set(.scanning)
    }

    private func pump() {
        guard phase == .ready, let p = peripheral, let c = writeCharacteristic else { return }
        while let unit = queue.peek(), p.canSendWriteWithoutResponse {
            p.writeValue(Data(unit), for: c, type: .withoutResponse)
            queue.poll()
        }
    }
}

extension BLECentralTransport: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: scanIfPossible(central)
        case .poweredOff:
            resetLink()
            set(.poweredOff)
        case .unauthorized: set(.unauthorized)
        case .unsupported: set(.unsupported)
        default: set(.waitingForBluetooth)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard phase == .scanning, self.peripheral == nil else { return }
        central.stopScan()
        self.peripheral = peripheral
        set(.connecting, "RSSI \(RSSI.intValue) dBm")
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == self.peripheral else { return }
        peripheral.delegate = self
        set(.discovering)
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        fail("connect failed: \(error.map { "\($0.localizedDescription)" } ?? "unknown")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == self.peripheral else { return }
        resetLink()
        set(.disconnected, error.map { $0.localizedDescription })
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
        if let info = chars.first(where: { $0.uuid == Self.discoveryInfo }) { peripheral.readValue(for: info) }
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
}
