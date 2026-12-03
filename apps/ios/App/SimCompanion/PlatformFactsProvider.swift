import CoreBluetooth
import Foundation
import SimCompanionCore

/// Reads platform facts WITHOUT prompting: it reads `CBManager.authorization` (a class
/// property) and never instantiates CBCentralManager, so the Bluetooth permission alert is not
/// triggered by diagnostics. Power state is therefore reported as `.notObserved`.
enum PlatformFactsProvider {
    static func collect() -> IOSPlatformFacts {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return IOSPlatformFacts(
            osMajor: v.majorVersion,
            osMinor: v.minorVersion,
            bluetoothAuthorization: map(CBManager.authorization),
            bluetoothPowerState: .notObserved,
            isSimulator: isSimulator
        )
    }

    private static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private static func map(_ a: CBManagerAuthorization) -> BluetoothAuthorization {
        switch a {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .allowedAlways: return .allowedAlways
        @unknown default: return .unknown
        }
    }
}
