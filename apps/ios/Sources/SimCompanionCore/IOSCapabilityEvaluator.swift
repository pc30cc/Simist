// iOS-side capability evaluation from platform facts. Pure logic; the app's
// PlatformFactsProvider gathers facts with CoreBluetooth/AVFoundation without triggering
// permission prompts (it reads authorization status only).

public enum BluetoothAuthorization: String, Sendable {
    case notDetermined, restricted, denied, allowedAlways, unknown
}

public enum BluetoothPowerState: String, Sendable {
    /// Not observed: reading power state requires a CBCentralManager, which may prompt.
    case notObserved
    case unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn
}

public struct IOSPlatformFacts: Equatable, Sendable {
    public var osMajor: Int
    public var osMinor: Int
    public var bluetoothAuthorization: BluetoothAuthorization
    public var bluetoothPowerState: BluetoothPowerState
    public var isSimulator: Bool

    public init(osMajor: Int, osMinor: Int, bluetoothAuthorization: BluetoothAuthorization,
                bluetoothPowerState: BluetoothPowerState, isSimulator: Bool) {
        self.osMajor = osMajor
        self.osMinor = osMinor
        self.bluetoothAuthorization = bluetoothAuthorization
        self.bluetoothPowerState = bluetoothPowerState
        self.isSimulator = isSimulator
    }
}

public struct IOSBuildImplementation: Sendable {
    public let implemented: Set<CapabilityId>
    public init(implemented: Set<CapabilityId>) { self.implemented = implemented }
    public static let diagnosticsOnly = IOSBuildImplementation(implemented: [])
}

public enum IOSCapabilityEvaluator {
    public static let minSupportedMajor = 17 // provisional, spec §05 (ADR required to change)

    /// Flags whose truth is decided by the Android gateway; the companion shows the peer's
    /// authenticated report instead of evaluating them locally.
    static let gatewayOwned: Set<CapabilityId> = [
        .smsReceive, .smsHistoryRead, .smsSend, .callStateObserve, .callAnswer, .callReject,
        .callEnd, .callOutgoing, .dtmf, .dualSimSelect, .cellularAudioDownlink,
        .cellularAudioUplink, .androidRebootRecovery, .contactsRead, .callLogRead, .ussd,
    ]

    public static func evaluate(_ f: IOSPlatformFacts,
                                build: IOSBuildImplementation = .diagnosticsOnly) -> [CapabilityAssessment] {
        CapabilityId.allCases.map { evaluateOne($0, f, build) }
    }

    static func evaluateOne(_ id: CapabilityId, _ f: IOSPlatformFacts,
                            _ build: IOSBuildImplementation) -> CapabilityAssessment {
        if gatewayOwned.contains(id) {
            return CapabilityAssessment(id: id, state: .notApplicableOnThisDevice, findings: ["evaluated_by_android_gateway"])
        }
        var missing: [String] = []
        var sources: [String] = []
        if f.osMajor < minSupportedMajor { missing.append("os_below_min:\(minSupportedMajor)") }

        let needsBluetooth: Set<CapabilityId> = [.localTransport, .securePairing, .localMediaTransport,
                                                 .bleAudioTransport, .iosLockedDelivery,
                                                 .iosSuspendedDelivery, .iosForceQuitRecovery, .l2capChannel]
        if needsBluetooth.contains(id) {
            if f.isSimulator { missing.append("simulator_has_no_bluetooth") }
            if f.bluetoothAuthorization == .restricted { missing.append("bluetooth_restricted") }
            if f.bluetoothPowerState == .unsupported { missing.append("bluetooth_unsupported") }
        }
        if id == .wifiAware && f.osMajor < 26 {
            // S07: Wi-Fi Aware on iOS starts with iOS 26 (iPhone 12 and later).
            missing.append("os_below:26")
            sources.append("S07")
        }
        if id == .iosForceQuitRecovery {
            // S05 (TN3115): after a user force-quit, Bluetooth relaunch does not happen except
            // for apps using AccessorySetupKit on iOS 26+; eligibility of an Android phone as
            // such an accessory is UNKNOWN. Never claim this without device evidence.
            if f.osMajor < 26 {
                missing.append("force_quit_blocks_bluetooth_relaunch")
                sources.append("S05")
            }
        }

        if !missing.isEmpty {
            return CapabilityAssessment(id: id, state: .unavailable, findings: missing, sourceIds: sources)
        }
        if !build.implemented.contains(id) {
            var findings: [String] = []
            if needsBluetooth.contains(id) {
                if f.bluetoothAuthorization == .denied { findings.append("bluetooth_denied") }
                if f.bluetoothAuthorization == .notDetermined { findings.append("bluetooth_not_yet_requested") }
                if f.bluetoothPowerState == .poweredOff { findings.append("bluetooth_off") }
            }
            if id == .iosForceQuitRecovery { findings.append("requires_accessorysetupkit_eligibility_unknown") }
            return CapabilityAssessment(id: id, state: .notImplemented, findings: findings, sourceIds: sources)
        }
        return CapabilityAssessment(id: id, state: .unknown, findings: ["implemented_path_checks_missing"])
    }
}
