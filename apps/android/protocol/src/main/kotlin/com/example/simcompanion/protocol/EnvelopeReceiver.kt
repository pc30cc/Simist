package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.CapabilityId
import com.example.simcompanion.protocol.v1.CapabilityState
import com.example.simcompanion.protocol.v1.CellularServiceState
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.CloseReason
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.ErrorCategory
import com.example.simcompanion.protocol.v1.ErrorCode
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.RecoveryAction
import com.google.protobuf.ByteString
import com.google.protobuf.InvalidProtocolBufferException

/** EV1 rejection reasons, in check order (packages/protocol/ENVELOPE.md §3; constants.json). */
enum class EnvelopeRejection {
    FAILED,
    PAYLOAD_TOO_LARGE,
    MALFORMED_ENCODING,
    PROTOCOL_MAJOR_UNSUPPORTED,
    BAD_MESSAGE_ID,
    BAD_CORRELATION_ID,
    SESSION_MISMATCH,
    BAD_DIRECTION,
    BAD_CHANNEL,
    SEQUENCE_REPLAY,
    BAD_OPERATION_ID,
    MISSING_BODY,
    BODY_NOT_ALLOWED,
    INVALID_BODY,
}

sealed interface EnvelopeVerdict {
    data class Accepted(val envelope: Envelope) : EnvelopeVerdict

    /** Binding checks passed; the body is unusable. The session stays open. */
    data class RejectedMessage(
        val reason: EnvelopeRejection,
        val field: String,
        val messageId: ByteString,
    ) : EnvelopeVerdict

    /** The receiver is now FAILED; the session owner must close the session. */
    data class RejectedFatal(val reason: EnvelopeRejection) : EnvelopeVerdict
}

/**
 * EV1 envelope receiver for one authenticated session (ENVELOPE.md).
 *
 * Input must be the authenticated plaintext of one secure record (WP-B02); this class never
 * authenticates anything itself. Not thread-safe: the session's serialized owner calls it.
 * Fail-closed: after a fatal rejection every later call returns FAILED.
 *
 * @param arrivalChannel in [accept] is the LF1 channel byte the record arrived on.
 */
class EnvelopeReceiver(
    localRole: PeerRole,
    sessionId: ByteArray,
    initialLastSequence: ULong = 0uL,
) {
    enum class State { OPEN, FAILED }

    private val inboundDirection: Direction
    private val senderRole: PeerRole
    private val sessionId: ByteString

    init {
        require(sessionId.size == ProtocolLimits.SESSION_ID_BYTES) { "session id must be ${ProtocolLimits.SESSION_ID_BYTES} bytes" }
        when (localRole) {
            PeerRole.PEER_ROLE_IOS_COMPANION -> {
                inboundDirection = Direction.DIRECTION_GATEWAY_TO_COMPANION
                senderRole = PeerRole.PEER_ROLE_ANDROID_GATEWAY
            }
            PeerRole.PEER_ROLE_ANDROID_GATEWAY -> {
                inboundDirection = Direction.DIRECTION_COMPANION_TO_GATEWAY
                senderRole = PeerRole.PEER_ROLE_IOS_COMPANION
            }
            else -> throw IllegalArgumentException("local role must be gateway or companion")
        }
        this.sessionId = ByteString.copyFrom(sessionId)
    }

    var state: State = State.OPEN
        private set

    var lastSequence: ULong = initialLastSequence
        private set

    fun accept(arrivalChannel: Int, payload: ByteArray): EnvelopeVerdict {
        if (state == State.FAILED) return EnvelopeVerdict.RejectedFatal(EnvelopeRejection.FAILED)
        if (payload.size > ProtocolLimits.MAX_LOGICAL_PAYLOAD_BYTES) return fatal(EnvelopeRejection.PAYLOAD_TOO_LARGE)
        val e = try {
            Envelope.parseFrom(payload)
        } catch (_: InvalidProtocolBufferException) {
            return fatal(EnvelopeRejection.MALFORMED_ENCODING)
        }
        if (e.protocolMajor != ProtocolVersion.MAJOR) return fatal(EnvelopeRejection.PROTOCOL_MAJOR_UNSUPPORTED)
        if (e.messageId.size() != ProtocolLimits.MESSAGE_ID_BYTES) return fatal(EnvelopeRejection.BAD_MESSAGE_ID)
        if (!emptyOr(e.correlationId, ProtocolLimits.MESSAGE_ID_BYTES)) return fatal(EnvelopeRejection.BAD_CORRELATION_ID)
        if (e.sessionId != sessionId) return fatal(EnvelopeRejection.SESSION_MISMATCH)
        if (e.directionValue != inboundDirection.number) return fatal(EnvelopeRejection.BAD_DIRECTION)
        if (!known(e.channelValue, Channel::forNumber) || e.channelValue != arrivalChannel) {
            return fatal(EnvelopeRejection.BAD_CHANNEL)
        }
        val sequence = e.sequence.toULong()
        if (sequence == 0uL || sequence <= lastSequence) return fatal(EnvelopeRejection.SEQUENCE_REPLAY)
        if (!emptyOr(e.operationId, ProtocolLimits.OPERATION_ID_BYTES)) return fatal(EnvelopeRejection.BAD_OPERATION_ID)

        lastSequence = sequence
        if (e.bodyCase == Envelope.BodyCase.BODY_NOT_SET) return message(EnvelopeRejection.MISSING_BODY, "", e)
        if (e.channelValue != Channel.CHANNEL_CONTROL.number ||
            (e.bodyCase == Envelope.BodyCase.DEVICE_STATUS && e.directionValue != Direction.DIRECTION_GATEWAY_TO_COMPANION.number)
        ) {
            return message(EnvelopeRejection.BODY_NOT_ALLOWED, "", e)
        }
        val field = bodyViolation(e)
        return if (field != null) message(EnvelopeRejection.INVALID_BODY, field, e) else EnvelopeVerdict.Accepted(e)
    }

    private fun fatal(reason: EnvelopeRejection): EnvelopeVerdict {
        state = State.FAILED
        return EnvelopeVerdict.RejectedFatal(reason)
    }

    private fun message(reason: EnvelopeRejection, field: String, e: Envelope) =
        EnvelopeVerdict.RejectedMessage(reason, field, e.messageId)

    /** First violated rule of ENVELOPE.md §5, or null. */
    private fun bodyViolation(e: Envelope): String? = when (e.bodyCase) {
        Envelope.BodyCase.HELLO -> with(e.hello) {
            when {
                roleValue != senderRole.number -> "hello.role"
                minProtocolMajor.toUInt() < 1u || minProtocolMajor.toUInt() > maxProtocolMajor.toUInt() -> "hello.min_protocol_major"
                !boundedText(appVersion, 1, ProtocolLimits.MAX_APP_VERSION_CHARS) -> "hello.app_version"
                maxRecordBytes.toUInt() !in ProtocolLimits.MIN_PEER_MAX_RECORD_BYTES.toUInt()..ProtocolLimits.MAX_RECORD_BYTES.toUInt() ->
                    "hello.max_record_bytes"
                else -> null
            }
        }
        Envelope.BodyCase.CAPABILITIES -> capabilitiesViolation(e)
        Envelope.BodyCase.CLOSE -> if (!known(e.close.reasonValue, CloseReason::forNumber)) "close.reason" else null
        Envelope.BodyCase.PING -> if (!nonceOk(e.ping.nonce)) "ping.nonce" else null
        Envelope.BodyCase.PONG -> when {
            !nonceOk(e.pong.nonce) -> "pong.nonce"
            e.correlationId.isEmpty -> "pong.correlation_id"
            else -> null
        }
        Envelope.BodyCase.ERROR -> with(e.error) {
            when {
                !known(codeValue, ErrorCode::forNumber) -> "error.code"
                !known(categoryValue, ErrorCategory::forNumber) -> "error.category"
                !emptyOr(operationId, ProtocolLimits.OPERATION_ID_BYTES) -> "error.operation_id"
                !keyed(safeUserMessageKey, 1, ProtocolLimits.MAX_USER_MESSAGE_KEY_CHARS, USER_MESSAGE_KEY) -> "error.safe_user_message_key"
                !known(recoveryActionValue, RecoveryAction::forNumber) -> "error.recovery_action"
                !keyed(diagnosticId, 0, ProtocolLimits.MAX_DIAGNOSTIC_ID_CHARS, DIAGNOSTIC_ID) -> "error.diagnostic_id"
                else -> null
            }
        }
        Envelope.BodyCase.DEVICE_STATUS -> deviceStatusViolation(e)
        Envelope.BodyCase.READY, Envelope.BodyCase.HEARTBEAT, Envelope.BodyCase.REVOKE -> null
        Envelope.BodyCase.BODY_NOT_SET, null -> error("unreachable: body presence checked earlier")
    }

    private fun capabilitiesViolation(e: Envelope): String? {
        val reports = e.capabilities.reportsList
        if (reports.size > ProtocolLimits.MAX_CAPABILITY_REPORTS) return "capabilities.reports"
        val seen = HashSet<Int>()
        for (r in reports) {
            if (!known(r.idValue, CapabilityId::forNumber) || !seen.add(r.idValue)) return "capabilities.reports.id"
            if (!known(r.stateValue, CapabilityState::forNumber)) return "capabilities.reports.state"
            val keys = r.missingPrerequisitesList
            if (keys.size > ProtocolLimits.MAX_CAPABILITY_PREREQUISITES ||
                keys.any { !keyed(it, 1, ProtocolLimits.MAX_PREREQUISITE_KEY_CHARS, PREREQUISITE_KEY) }
            ) {
                return "capabilities.reports.missing_prerequisites"
            }
        }
        return null
    }

    private fun deviceStatusViolation(e: Envelope): String? {
        val d = e.deviceStatus
        if (d.hasBatteryPercent() && d.batteryPercent.toUInt() > 100u) return "device_status.battery_percent"
        if (d.simsCount > ProtocolLimits.MAX_SIMS) return "device_status.sims"
        val refs = HashSet<ByteString>()
        for (s in d.simsList) {
            if (s.simRef.size() !in ProtocolLimits.MIN_SIM_REF_BYTES..ProtocolLimits.MAX_SIM_REF_BYTES || !refs.add(s.simRef)) {
                return "device_status.sims.sim_ref"
            }
            if (!boundedText(s.userLabel, 0, ProtocolLimits.MAX_SIM_LABEL_CHARS)) return "device_status.sims.user_label"
            if (!known(s.serviceStateValue, CellularServiceState::forNumber)) return "device_status.sims.service_state"
        }
        return null
    }

    private companion object {
        val PREREQUISITE_KEY = Regex("[A-Za-z0-9_:.\\-]+")
        val USER_MESSAGE_KEY = Regex("[a-z0-9_.]+")
        val DIAGNOSTIC_ID = Regex("[A-Za-z0-9_\\-]*")

        /** A defined, non-UNSPECIFIED value of a proto3 open enum. */
        fun <T> known(value: Int, forNumber: (Int) -> T?): Boolean = value != 0 && forNumber(value) != null

        fun emptyOr(b: ByteString, size: Int) = b.isEmpty || b.size() == size

        fun nonceOk(b: ByteString) = b.size() in 1..ProtocolLimits.MAX_PING_NONCE_BYTES

        fun codePoints(s: String) = s.codePointCount(0, s.length)

        fun isControl(cp: Int) = cp < 0x20 || cp in 0x7F..0x9F

        /** Length in code points within [min, max], no C0/C1 control characters. */
        fun boundedText(s: String, min: Int, max: Int) =
            codePoints(s) in min..max && s.codePoints().noneMatch(::isControl)

        fun keyed(s: String, min: Int, max: Int, pattern: Regex) =
            codePoints(s) in min..max && (s.isEmpty() || pattern.matches(s))
    }
}
