// Mirrors packages/protocol/constants.json. ConstantsTests fail if they drift.
// Values are PROPOSED application defaults (master spec §12), not platform facts.

public enum ProtocolVersion {
    /// Lowest major this build implements (NEGOTIATION.md §3, policy C1).
    public static let minSupportedMajor = 1
    public static let major = 1
    public static let minor = 1
}

public enum ProtocolLimits {
    public static let maxLogicalPayloadBytes = 65_536
    public static let maxRecordBytes = 66_560
    public static let maxReassemblyBytesPerPeer = 262_144
    public static let maxConcurrentIncompleteRecords = 4
    public static let messageIdBytes = 16
    public static let sessionIdBytes = 16
    public static let operationIdBytes = 16
    public static let maxAppVersionChars = 64
    public static let maxDiagnosticIdChars = 64
    public static let maxUserMessageKeyChars = 96
    public static let maxCapabilityReports = 64
    public static let minPeerMaxRecordBytes = 1_024
    public static let maxPingNonceBytes = 32
    public static let maxCapabilityPrerequisites = 8
    public static let maxPrerequisiteKeyChars = 64
    public static let maxSims = 4
    public static let minSimRefBytes = 8
    public static let maxSimRefBytes = 16
    public static let maxSimLabelChars = 32
}

public enum BleIdentifiers {
    public static let serviceUUID = "b80e6610-c760-43e8-8488-94ef828e66c1"
    public static let characteristicCompanionToGatewayUUID = "b80e6611-c760-43e8-8488-94ef828e66c1"
    public static let characteristicGatewayToCompanionUUID = "b80e6612-c760-43e8-8488-94ef828e66c1"
    public static let characteristicDiscoveryInfoUUID = "b80e6613-c760-43e8-8488-94ef828e66c1"
}

/// LK1 link lifecycle policy (constants.json `link`). PROPOSED defaults, not platform facts;
/// tune with device evidence in B03. `LinkStateMachine` owns no timers — the driver reads these
/// to arm the per-state timeout and to pace reconnect backoff.
public enum LinkPolicy {
    public static let discoveryTimeoutMs = 30_000
    /// An attempt's scan window while it only looks (LINK.md 5.1 "Reconnect pacing"); not the GATT setup limit.
    public static let connectTimeoutMs = 10_000
    /// From link up (the central's `didConnect`, the peripheral's central connection): service discovery and
    /// subscribing, bounded like the handshake; also the gateway's subscribe guard (LINK.md 5.1 "Transport guards").
    public static let gattSetupTimeoutMs = 20_000
    public static let authenticateTimeoutMs = 15_000
    public static let negotiateTimeoutMs = 15_000
    public static let degradedGraceMs = 20_000

    /// READY/DEGRADED liveness (no silence rule): a probe Ping's Pong is due within this long, else QualityDropped.
    public static let probeReplyMs = 10_000
    /// Pace of the driver's own re-checks, and the lateness beyond which a timer means this process was suspended.
    public static let checkIntervalMs = 5_000
    /// Session lifetime: the companion renews a READY session older than this when nothing is in use (D19 item 4).
    public static let sessionMaxAgeMs = 3_600_000

    public static let reconnectMaxAttempts = 6
    public static let reconnectBaseBackoffMs = 500
    public static let reconnectMaxBackoffMs = 16_000
    public static let reconnectJitterRatioPercent = 25

    /// The central's pace after definitive session-setup failures in a row (constants.json `link.rejection_backoff`):
    /// the n-th delays its next connect by `min(max, base * 2^(n-1))`; from a peer's own `rejectionExcludeAfterInARow`-th
    /// failure in a row on, that peer is also passed over for `rejectionBackoffMaxMs` (`LinkPort.excludeLastPeer(forMs:)`).
    public static let rejectionBackoffBaseMs = 2_000
    public static let rejectionBackoffMaxMs = 300_000
    public static let rejectionExcludeAfterInARow = 12

    /// The companion's not-answered hint (constants.json `link.unanswered_hint`; local UI policy, never on the air): due
    /// once at least `unansweredHintAfterInARow` handshakes were left unanswered since the last authenticated READY and
    /// the first of them is at least `unansweredHintMinSpanMs` old (`LinkDriver.notRecognisedHintDue`).
    public static let unansweredHintAfterInARow = 6
    public static let unansweredHintMinSpanMs = 120_000

    /// The limit of a timed phase, in milliseconds. `.connect` is the attempt's scan window (`connect`), not the limit
    /// of CONNECTING after link up, which is `gattSetupTimeoutMs` (CONNECTING has no deadline before link up).
    public static func timeoutMs(for phase: LinkPhase) -> Int {
        switch phase {
        case .discovery: return discoveryTimeoutMs
        case .connect: return connectTimeoutMs
        case .authenticate: return authenticateTimeoutMs
        case .negotiate: return negotiateTimeoutMs
        }
    }
}
