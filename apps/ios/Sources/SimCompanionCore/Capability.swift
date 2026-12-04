// Capability model (master spec §03, §09). Mirrors the Kotlin core; case names map to
// proto `CAPABILITY_ID_<UPPER_SNAKE>` and raw values equal the wire enum numbers.

public enum CapabilityId: Int, CaseIterable, Sendable {
    case localTransport = 1
    case securePairing
    case smsReceive
    case smsHistoryRead
    case smsSend
    case callStateObserve
    case callAnswer
    case callReject
    case callEnd
    case callOutgoing
    case dtmf
    case dualSimSelect
    case cellularAudioDownlink
    case cellularAudioUplink
    case localMediaTransport
    case iosLockedDelivery
    case iosSuspendedDelivery
    case iosForceQuitRecovery
    case androidRebootRecovery
    case airpodsRoute
    case localWifi
    case bleAudioTransport
    case wifiAware
    // Protocol minor 1 (WS-C): catalogue families without a 1.0 id (wire 24..27).
    case contactsRead
    case callLogRead
    case ussd
    case l2capChannel

    /// UPPER_SNAKE name as used by the proto schema and the Kotlin enum.
    public var wireName: String {
        var out = ""
        for ch in "\(self)" {
            if ch.isUppercase { out.append("_") }
            out.append(contentsOf: ch.uppercased())
        }
        return out
    }
}

/// Runtime state. No "verified" value: API presence never proves a feature works.
public enum CapabilityState: String, Sendable {
    case unavailable = "UNAVAILABLE"
    case notImplemented = "NOT_IMPLEMENTED"
    case needsUserAction = "NEEDS_USER_ACTION"
    case needsRole = "NEEDS_ROLE"
    case needsPermission = "NEEDS_PERMISSION"
    case prerequisitesPresent = "PREREQUISITES_PRESENT"
    case notApplicableOnThisDevice = "NOT_APPLICABLE_ON_THIS_DEVICE"
    case unknown = "UNKNOWN"
}

public struct CapabilityAssessment: Equatable, Sendable {
    public let id: CapabilityId
    public let state: CapabilityState
    /// Stable diagnostics keys; no identifiers or personal data.
    public let findings: [String]
    /// Primary-source ids from docs/SOURCES.md backing an UNAVAILABLE judgement.
    public let sourceIds: [String]

    public init(id: CapabilityId, state: CapabilityState, findings: [String] = [], sourceIds: [String] = []) {
        self.id = id
        self.state = state
        self.findings = findings
        self.sourceIds = sourceIds
    }
}
