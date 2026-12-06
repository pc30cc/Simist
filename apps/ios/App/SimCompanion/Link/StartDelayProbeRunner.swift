#if DEBUG
import CoreBluetooth
import Foundation
import SimCompanionProtocol

/// DEBUG builds only: the start-delay probe (EV-B04-BG-3 F12, option D step 2; the plan, the bounds and the lines are
/// `StartDelayProbe`'s, Linux-tested). Asked for by `-sc_start_delay_probe front|background` (`requestedMode`, read only
/// here); `CompanionLinkService` then does not start the link session, and nothing else connects.
///
/// It uses a manager of its own, without a restore identifier, so the link's `SharedCentral` (its restoration, owners
/// and `connect`) is neither used nor changed. It scans for the gateway's service, keeps the first peripheral reported
/// (its identifier is never logged), stops the scan and connects to it once per step, with the step's start delay as the
/// link's connects pass it (a Double number of seconds; none for the control). Each connect is cancelled after its
/// outcome or once its bound passed; the next step starts after that (after the cancelled connection's didDisconnect when
/// it had connected, so a late disconnect is never taken for the next step's). Only outcomes and their times are logged.
/// A bound is a main-queue timer: while iOS keeps the process suspended it fires late, and the line says how long it was.
final class StartDelayProbeRunner: NSObject {
    /// `-sc_start_delay_probe front|background`; nil when not asked for.
    static var requestedMode: StartDelayProbe.Mode? {
        StartDelayProbe.mode(UserDefaults.standard.string(forKey: "sc_start_delay_probe"))
    }

    private let log: (String) -> Void
    private let clock = MainQueueLinkClock()
    private var manager: CBCentralManager?
    private var gateway: CBPeripheral?
    private var index = 0
    /// When the current step's connect was issued; nil between steps.
    private var stepStartedMs: Int64?
    private var bound: LinkTimer?
    /// The last step had connected: the next one waits for that connection's didDisconnect.
    private var waitingForDisconnect = false

    init(log: @escaping (String) -> Void) {
        self.log = log
    }

    /// Starts the probe (once): `CompanionLinkService` calls it at once (`front`, or a process iOS started in the
    /// background) or when the app entered the background (`background`).
    func begin() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard manager == nil else { return }
        manager = CBCentralManager(delegate: self, queue: .main)
    }

    private func next() {
        guard let m = manager, m.state == .poweredOn, let p = gateway, stepStartedMs == nil, !waitingForDisconnect else { return }
        guard index < StartDelayProbe.plan.count else { return log(StartDelayProbe.done) }
        let step = StartDelayProbe.plan[index]
        stepStartedMs = clock.nowMs()
        let options: [String: Any]? = step.seconds.map { [CBConnectPeripheralOptionStartDelayKey: NSNumber(value: $0)] }
        m.connect(p, options: options)
        bound = clock.schedule(afterMs: step.boundMs) { [weak self] in self?.finish(.noOutcome) }
    }

    /// The step's outcome: logged once, its connect cancelled, then the next step.
    private func finish(_ outcome: StartDelayProbe.Outcome) {
        guard let started = stepStartedMs, let m = manager, let p = gateway else { return }
        stepStartedMs = nil
        bound?.cancel()
        bound = nil
        let count = StartDelayProbe.plan.count
        log(StartDelayProbe.line(step: index + 1, of: count, StartDelayProbe.plan[index], outcome, afterMs: clock.nowMs() - started))
        index += 1
        m.cancelPeripheralConnection(p)
        if outcome == .connected {
            waitingForDisconnect = true
        } else {
            next()
        }
    }

    private static func errorText(_ error: Error?) -> String {
        guard let error else { return "unknown" }
        let ns = error as NSError
        return "\(ns.localizedDescription) (\(ns.domain) \(ns.code))"
    }
}

extension StartDelayProbeRunner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn else { return }
        if gateway == nil {
            central.scanForPeripherals(withServices: [BLECentralTransport.service], options: nil)
        } else {
            next()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard gateway == nil else { return }
        gateway = peripheral
        central.stopScan()
        log(StartDelayProbe.foundGateway)
        next()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === gateway else { return }
        if stepStartedMs == nil {
            central.cancelPeripheralConnection(peripheral) // a connect cancelled after its step ended
            return
        }
        finish(.connected)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === gateway else { return }
        finish(.failed(Self.errorText(error)))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral === gateway else { return }
        if waitingForDisconnect {
            waitingForDisconnect = false
            return next()
        }
        finish(.disconnected(Self.errorText(error)))
    }
}
#endif
