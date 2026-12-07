package com.example.simcompanion.protocol

/**
 * Mirrors packages/protocol/constants.json. ConstantsTest fails if they drift.
 * Values are PROPOSED application defaults (master spec §12), not platform facts.
 */
object ProtocolVersion {
    /** Lowest major this build implements (NEGOTIATION.md §3, policy C1). */
    const val MIN_SUPPORTED_MAJOR: Int = 1
    const val MAJOR: Int = 1
    const val MINOR: Int = 1
}

object ProtocolLimits {
    const val MAX_LOGICAL_PAYLOAD_BYTES: Int = 65_536
    const val MAX_RECORD_BYTES: Int = 66_560
    const val MAX_REASSEMBLY_BYTES_PER_PEER: Int = 262_144
    const val MAX_CONCURRENT_INCOMPLETE_RECORDS: Int = 4
    const val MESSAGE_ID_BYTES: Int = 16
    const val SESSION_ID_BYTES: Int = 16
    const val OPERATION_ID_BYTES: Int = 16
    const val MAX_APP_VERSION_CHARS: Int = 64
    const val MAX_DIAGNOSTIC_ID_CHARS: Int = 64
    const val MAX_USER_MESSAGE_KEY_CHARS: Int = 96
    const val MAX_CAPABILITY_REPORTS: Int = 64
    const val MIN_PEER_MAX_RECORD_BYTES: Int = 1_024
    const val MAX_PING_NONCE_BYTES: Int = 32
    const val MAX_CAPABILITY_PREREQUISITES: Int = 8
    const val MAX_PREREQUISITE_KEY_CHARS: Int = 64
    const val MAX_SIMS: Int = 4
    const val MIN_SIM_REF_BYTES: Int = 8
    const val MAX_SIM_REF_BYTES: Int = 16
    const val MAX_SIM_LABEL_CHARS: Int = 32
}

object BleIdentifiers {
    const val SERVICE_UUID: String = "b80e6610-c760-43e8-8488-94ef828e66c1"
    const val CHARACTERISTIC_COMPANION_TO_GATEWAY_UUID: String = "b80e6611-c760-43e8-8488-94ef828e66c1"
    const val CHARACTERISTIC_GATEWAY_TO_COMPANION_UUID: String = "b80e6612-c760-43e8-8488-94ef828e66c1"
    const val CHARACTERISTIC_DISCOVERY_INFO_UUID: String = "b80e6613-c760-43e8-8488-94ef828e66c1"
}

/**
 * LK1 link lifecycle policy (constants.json `link`). PROPOSED defaults, not platform facts;
 * tune with device evidence in B03. The state machine itself ([LinkStateMachine]) owns no
 * timers — the driver reads these to arm the per-state timeout and to pace reconnect backoff.
 */
object LinkPolicy {
    const val DISCOVERY_TIMEOUT_MS: Int = 30_000

    /** An attempt's scan window while it only looks (LINK.md 5.1 "Reconnect pacing"); not the GATT setup limit. */
    const val CONNECT_TIMEOUT_MS: Int = 10_000

    /**
     * From link up (the central's `didConnect`, the peripheral's central connection): service discovery and subscribing,
     * bounded like the handshake; also the gateway's subscribe guard (LINK.md 5.1 "Transport guards").
     */
    const val GATT_SETUP_TIMEOUT_MS: Int = 20_000
    const val AUTHENTICATE_TIMEOUT_MS: Int = 15_000
    const val NEGOTIATE_TIMEOUT_MS: Int = 15_000
    const val DEGRADED_GRACE_MS: Int = 20_000

    /** READY/DEGRADED liveness (no silence rule): a probe Ping's Pong is due within this long, else QualityDropped. */
    const val PROBE_REPLY_MS: Int = 10_000

    /** Pace of the driver's own re-checks, and the lateness beyond which a timer means this process was suspended. */
    const val CHECK_INTERVAL_MS: Int = 5_000

    /** Session lifetime: the companion renews a READY session older than this when nothing is in use (D19 item 4). */
    const val SESSION_MAX_AGE_MS: Int = 3_600_000

    const val RECONNECT_MAX_ATTEMPTS: Int = 6
    const val RECONNECT_BASE_BACKOFF_MS: Int = 500
    const val RECONNECT_MAX_BACKOFF_MS: Int = 16_000
    const val RECONNECT_JITTER_RATIO_PERCENT: Int = 25

    /**
     * The central's pace after definitive session-setup failures in a row (constants.json `link.rejection_backoff`):
     * the n-th delays its next connect by `min(max, base * 2^(n-1))`; from a peer's own
     * [REJECTION_EXCLUDE_AFTER_IN_A_ROW]-th failure in a row on, that peer is also passed over for
     * [REJECTION_BACKOFF_MAX_MS] ([LinkPort.excludeLastPeer]).
     */
    const val REJECTION_BACKOFF_BASE_MS: Int = 2_000
    const val REJECTION_BACKOFF_MAX_MS: Int = 300_000
    const val REJECTION_EXCLUDE_AFTER_IN_A_ROW: Int = 12

    /**
     * The companion's not-answered hint (constants.json `link.unanswered_hint`; local UI policy, never on the air): due
     * once at least [UNANSWERED_HINT_AFTER_IN_A_ROW] handshakes were left unanswered since the last authenticated READY
     * and the first of them is at least [UNANSWERED_HINT_MIN_SPAN_MS] old ([LinkDriver.notRecognisedHintDue]).
     */
    const val UNANSWERED_HINT_AFTER_IN_A_ROW: Int = 6
    const val UNANSWERED_HINT_MIN_SPAN_MS: Int = 120_000

    /**
     * The limit of a timed phase, in milliseconds. CONNECT is the attempt's scan window (`connect`), not the limit of
     * CONNECTING after link up, which is [GATT_SETUP_TIMEOUT_MS] (CONNECTING has no deadline before link up).
     */
    fun timeoutMsFor(phase: LinkPhase): Int = when (phase) {
        LinkPhase.DISCOVERY -> DISCOVERY_TIMEOUT_MS
        LinkPhase.CONNECT -> CONNECT_TIMEOUT_MS
        LinkPhase.AUTHENTICATE -> AUTHENTICATE_TIMEOUT_MS
        LinkPhase.NEGOTIATE -> NEGOTIATE_TIMEOUT_MS
    }
}
