package com.example.simcompanion.gateway.command

import com.example.simcompanion.gateway.telephony.calllog.CallLogEntry
import com.example.simcompanion.gateway.telephony.calllog.CallLogType
import com.example.simcompanion.gateway.telephony.calls.CallAction
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.gateway.telephony.calls.EndCause
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.contacts.ContactRecord
import com.example.simcompanion.gateway.telephony.contacts.PhoneKind
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.journal.JournalEntry
import com.example.simcompanion.gateway.telephony.journal.OperationKind
import com.example.simcompanion.gateway.telephony.journal.OperationState
import com.example.simcompanion.gateway.telephony.sms.SmsBox
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.sms.SmsSegments
import com.example.simcompanion.protocol.v1.CallLogType as WireCallLogType
import com.example.simcompanion.protocol.v1.CallAction as WireCallAction
import com.example.simcompanion.protocol.v1.CallDirection as WireCallDirection
import com.example.simcompanion.protocol.v1.CallStatus
import com.example.simcompanion.protocol.v1.CellularServiceState
import com.example.simcompanion.protocol.v1.DisconnectCause
import com.example.simcompanion.protocol.v1.ErrorCode
import com.example.simcompanion.protocol.v1.GatewayRole
import com.example.simcompanion.protocol.v1.NumberPresentation
import com.example.simcompanion.protocol.v1.OperationKind as WireKind
import com.example.simcompanion.protocol.v1.OperationState as WireState
import com.example.simcompanion.protocol.v1.PhoneType
import com.example.simcompanion.protocol.v1.RecoveryAction
import com.example.simcompanion.protocol.v1.SmsBox as WireBox
import com.example.simcompanion.protocol.v1.Contact as WireContact
import com.example.simcompanion.protocol.v1.ContactPhone as WireContactPhone
import com.example.simcompanion.protocol.v1.CallLogEntry as WireCallLogEntry
import com.example.simcompanion.protocol.v1.CallState as WireCallState
import com.example.simcompanion.protocol.v1.SmsMessage as WireSms
import com.google.protobuf.ByteString

/**
 * Maps the telephony layer's journal and models onto the catalogue's wire bodies (MESSAGES.md). Every string is
 * brought inside its catalogue rule here (charset, length), because the peer's validator would otherwise reject the
 * whole message. Nothing here logs.
 */
object WireMapping {
    const val MAX_ADDRESS = 64
    const val MAX_BODY = 4000
    const val MAX_NAME = 128
    const val MAX_LABEL = 32
    const val MAX_NUMBER = 40
    const val MAX_CARRIER = 64
    const val MAX_SIM_LABEL = 32
    const val MAX_USSD_TEXT = 512
    const val MAX_PHONES = 16
    const val STABLE_ID_BYTES = 16

    fun wireKind(k: OperationKind): WireKind = when (k) {
        OperationKind.SMS_SEND -> WireKind.OPERATION_KIND_SMS_SEND
        OperationKind.CALL_PLACE -> WireKind.OPERATION_KIND_CALL_DIAL
        OperationKind.CALL_ANSWER -> WireKind.OPERATION_KIND_CALL_ANSWER
        OperationKind.CALL_REJECT -> WireKind.OPERATION_KIND_CALL_REJECT
        OperationKind.CALL_END -> WireKind.OPERATION_KIND_CALL_END
        OperationKind.CALL_HOLD -> WireKind.OPERATION_KIND_CALL_HOLD
        OperationKind.CALL_UNHOLD -> WireKind.OPERATION_KIND_CALL_UNHOLD
        OperationKind.CALL_DTMF -> WireKind.OPERATION_KIND_CALL_DTMF
        OperationKind.USSD -> WireKind.OPERATION_KIND_USSD
    }

    fun wireState(s: OperationState): WireState = when (s) {
        // SUBMITTING is persisted just before the platform call: not yet "attempted" on the wire.
        OperationState.ACCEPTED, OperationState.SUBMITTING -> WireState.OPERATION_STATE_ACCEPTED
        OperationState.SUBMITTED -> WireState.OPERATION_STATE_SUBMITTED
        OperationState.SENT_REPORTED -> WireState.OPERATION_STATE_SENT_REPORTED
        OperationState.DELIVERY_REPORTED -> WireState.OPERATION_STATE_DELIVERY_REPORTED
        OperationState.COMPLETED -> WireState.OPERATION_STATE_COMPLETED
        OperationState.FAILED -> WireState.OPERATION_STATE_FAILED
        OperationState.REFUSED -> WireState.OPERATION_STATE_REFUSED
        OperationState.OUTCOME_UNKNOWN -> WireState.OPERATION_STATE_OUTCOME_UNKNOWN
    }

    /**
     * The longest path from ACCEPTED in the journal's state graph (`OperationState.canMoveTo`), which is acyclic: every
     * allowed transition strictly increases it. With the SMS segment progress inside a state this gives an update
     * revision that only grows and needs no storage, so it survives a process restart (MESSAGES.md §5.2).
     */
    fun rank(s: OperationState): Int = when (s) {
        OperationState.ACCEPTED -> 1
        OperationState.SUBMITTING, OperationState.REFUSED -> 2
        OperationState.SUBMITTED -> 3
        OperationState.OUTCOME_UNKNOWN -> 4
        OperationState.SENT_REPORTED, OperationState.COMPLETED -> 5
        OperationState.DELIVERY_REPORTED, OperationState.FAILED -> 6
    }

    /** No transition leaves these states: an operation in one of them needs no further update. */
    fun terminal(s: OperationState) = s in setOf(OperationState.DELIVERY_REPORTED, OperationState.COMPLETED,
        OperationState.FAILED, OperationState.REFUSED)

    fun segments(e: JournalEntry): SmsSegments? = if (e.key.kind == OperationKind.SMS_SEND) SmsSegments.decode(e.payload) else null

    fun revision(e: JournalEntry): Int = rank(e.state) * 64 + (segments(e)?.sent?.size ?: 0).coerceAtMost(63)

    fun errorFor(r: Refusal): ErrorCode = when (r) {
        Refusal.ROLE_NOT_HELD -> ErrorCode.ERROR_CODE_ROLE_REQUIRED
        Refusal.PERMISSION_MISSING -> ErrorCode.ERROR_CODE_PERMISSION_REVOKED
        Refusal.UNKNOWN_CALL, Refusal.CALL_ENDED -> ErrorCode.ERROR_CODE_TARGET_NOT_FOUND
        Refusal.ACTION_NOT_SUPPORTED -> ErrorCode.ERROR_CODE_UNSUPPORTED_CAPABILITY
        Refusal.INVALID_ARGUMENT, Refusal.SERVICE_CODE, Refusal.NOT_A_SERVICE_CODE -> ErrorCode.ERROR_CODE_INVALID_TARGET
        Refusal.SIM_UNAVAILABLE, Refusal.SIM_REQUIRED -> ErrorCode.ERROR_CODE_SIM_UNAVAILABLE
        // Fail closed: a number that could not be checked is treated as one that must use the phone's own flow.
        Refusal.EMERGENCY_NUMBER, Refusal.EMERGENCY_CHECK_UNAVAILABLE -> ErrorCode.ERROR_CODE_EMERGENCY_NUMBER_REFUSED
        Refusal.STALE_COMMAND -> ErrorCode.ERROR_CODE_COMMAND_EXPIRED
        Refusal.INTENT_MISMATCH -> ErrorCode.ERROR_CODE_OPERATION_CONFLICT
        Refusal.CONSENT_REQUIRED -> ErrorCode.ERROR_CODE_CONSENT_REQUIRED
        Refusal.TELEPHONY_UNAVAILABLE -> ErrorCode.ERROR_CODE_NO_SERVICE
        Refusal.JOURNAL_UNAVAILABLE -> ErrorCode.ERROR_CODE_STORE_UNAVAILABLE
    }

    fun errorFor(e: JournalEntry): ErrorCode = when (e.state) {
        OperationState.REFUSED -> e.refusal?.let(::errorFor) ?: ErrorCode.ERROR_CODE_UNSUPPORTED_CAPABILITY
        OperationState.FAILED -> when (e.failure?.phase) {
            FailurePhase.SEND, FailurePhase.DELIVERY -> ErrorCode.ERROR_CODE_CARRIER_REJECTED
            FailurePhase.NOT_SUBMITTED -> ErrorCode.ERROR_CODE_INVALID_TARGET
            // The gateway's process ended before submission: provably not sent, but no better code exists.
            FailurePhase.INTERRUPTED_BEFORE_SUBMIT, null -> ErrorCode.ERROR_CODE_STORE_UNAVAILABLE
            FailurePhase.PLATFORM -> when (e.key.kind) {
                OperationKind.SMS_SEND, OperationKind.CALL_PLACE, OperationKind.USSD -> ErrorCode.ERROR_CODE_CARRIER_REJECTED
                else -> ErrorCode.ERROR_CODE_TARGET_NOT_FOUND // the call ended instead of reaching the expected state
            }
        }
        OperationState.OUTCOME_UNKNOWN -> ErrorCode.ERROR_CODE_OUTCOME_UNKNOWN
        else -> ErrorCode.ERROR_CODE_UNSPECIFIED
    }

    fun recoveryFor(c: ErrorCode): RecoveryAction = when (c) {
        ErrorCode.ERROR_CODE_ROLE_REQUIRED -> RecoveryAction.RECOVERY_ACTION_REQUEST_ROLE
        ErrorCode.ERROR_CODE_PERMISSION_REVOKED -> RecoveryAction.RECOVERY_ACTION_GRANT_PERMISSION
        ErrorCode.ERROR_CODE_SIM_UNAVAILABLE -> RecoveryAction.RECOVERY_ACTION_SELECT_SIM
        ErrorCode.ERROR_CODE_EMERGENCY_NUMBER_REFUSED -> RecoveryAction.RECOVERY_ACTION_USE_ANDROID_PHONE
        ErrorCode.ERROR_CODE_CURSOR_INVALID, ErrorCode.ERROR_CODE_BUSY, ErrorCode.ERROR_CODE_STORE_UNAVAILABLE,
        ErrorCode.ERROR_CODE_NO_SERVICE -> RecoveryAction.RECOVERY_ACTION_RETRY_LATER
        else -> RecoveryAction.RECOVERY_ACTION_NONE
    }

    /** Localization key for an ErrorReport (`[a-z0-9_.]`, never free text). */
    fun messageKey(c: ErrorCode) = "error." + c.name.removePrefix("ERROR_CODE_").lowercase()

    // ---- text rules (MESSAGES.md §3) ----

    private fun isControl(cp: Int) = cp in 0x00..0x1F || cp in 0x7F..0x9F

    /** Plain text: control characters removed, at most [max] code points. */
    fun plain(s: String?, max: Int): String = cut(s.orEmpty().codePoints().filter { !isControl(it) }.toArray(), max)

    /** Body text: control characters other than TAB, LF, CR removed, at most [max] code points. */
    fun body(s: String?, max: Int): String =
        cut(s.orEmpty().codePoints().filter { !isControl(it) || it == 9 || it == 10 || it == 13 }.toArray(), max)

    private fun cut(cps: IntArray, max: Int) = String(cps, 0, cps.size.coerceAtMost(max))

    /** Observed number (`[0-9+*#]`, <= 40): other characters dropped; too long → empty (withheld rather than wrong). */
    fun observedNumber(s: String?): String {
        val n = s.orEmpty().filter { it in "0123456789+*#" }
        return if (n.length > MAX_NUMBER) "" else n
    }

    /** Stored contact number (`[0-9+*#,;() ./-]`, 1..40), or null when nothing usable remains. */
    fun storedNumber(s: String): String? =
        s.filter { it in "0123456789+*#,;() ./-" }.trim().take(MAX_NUMBER).ifEmpty { null }

    fun presentation(number: String) =
        if (number.isEmpty()) NumberPresentation.NUMBER_PRESENTATION_UNKNOWN else NumberPresentation.NUMBER_PRESENTATION_ALLOWED

    // ---- calls ----

    fun callState(s: CallSnapshot, callRef: ByteArray, simRef: ByteArray?, operationId: ByteArray?): WireCallState {
        val number = observedNumber(s.number)
        val status = when (s.state) {
            CallState.RINGING_IN -> CallStatus.CALL_STATUS_RINGING_IN
            CallState.DIALING -> CallStatus.CALL_STATUS_DIALING
            CallState.CONNECTING -> CallStatus.CALL_STATUS_CONNECTING
            CallState.ACTIVE -> CallStatus.CALL_STATUS_ACTIVE
            CallState.HELD -> CallStatus.CALL_STATUS_HELD
            CallState.ENDING -> CallStatus.CALL_STATUS_ENDING
            CallState.ENDED, CallState.FAILED -> CallStatus.CALL_STATUS_ENDED
            CallState.STATE_UNKNOWN -> CallStatus.CALL_STATUS_UNKNOWN
        }
        val b = WireCallState.newBuilder()
            .setCallRef(ByteString.copyFrom(callRef))
            .setRevision(s.revision.coerceAtLeast(1))
            .setDirection(when (s.direction) {
                CallDirection.INCOMING -> WireCallDirection.CALL_DIRECTION_INCOMING
                CallDirection.OUTGOING -> WireCallDirection.CALL_DIRECTION_OUTGOING
                // No "unknown" on the wire; an informational fallback value the companion shows without a direction.
                CallDirection.UNKNOWN -> WireCallDirection.CALL_DIRECTION_UNSPECIFIED
            })
            .setStatus(status)
            .setNumber(number)
            .setPresentation(presentation(number))
            .setConnectedMs(s.connectedAtWallMillis ?: 0)
        if (s.direction == CallDirection.UNKNOWN) b.directionValue = UNKNOWN_ENUM
        simRef?.let { b.setSimRef(ByteString.copyFrom(it)) }
        operationId?.let { b.setOperationId(ByteString.copyFrom(it)) }
        if (status == CallStatus.CALL_STATUS_ENDED) {
            b.setEndCause(if (s.state == CallState.FAILED) DisconnectCause.DISCONNECT_CAUSE_ERROR else endCause(s.endCause))
        } else {
            s.supportedActions.sortedBy { it.ordinal }.forEach { b.addSupportedActions(action(it)) }
        }
        return b.build()
    }

    fun action(a: CallAction): WireCallAction = when (a) {
        CallAction.ANSWER -> WireCallAction.CALL_ACTION_ANSWER
        CallAction.REJECT -> WireCallAction.CALL_ACTION_REJECT
        CallAction.END -> WireCallAction.CALL_ACTION_END
        CallAction.HOLD -> WireCallAction.CALL_ACTION_HOLD
        CallAction.UNHOLD -> WireCallAction.CALL_ACTION_UNHOLD
        CallAction.DTMF -> WireCallAction.CALL_ACTION_DTMF
    }

    fun endCause(c: EndCause?): DisconnectCause = when (c) {
        EndCause.LOCAL -> DisconnectCause.DISCONNECT_CAUSE_LOCAL
        EndCause.REMOTE -> DisconnectCause.DISCONNECT_CAUSE_REMOTE
        EndCause.BUSY -> DisconnectCause.DISCONNECT_CAUSE_BUSY
        EndCause.REJECTED -> DisconnectCause.DISCONNECT_CAUSE_REJECTED
        EndCause.MISSED -> DisconnectCause.DISCONNECT_CAUSE_MISSED
        EndCause.ERROR -> DisconnectCause.DISCONNECT_CAUSE_ERROR
        EndCause.CANCELED -> DisconnectCause.DISCONNECT_CAUSE_CANCELED
        EndCause.ANSWERED_ELSEWHERE -> DisconnectCause.DISCONNECT_CAUSE_ANSWERED_ELSEWHERE
        else -> DisconnectCause.DISCONNECT_CAUSE_OTHER
    }

    // ---- SMS, contacts, call log ----

    fun sms(m: SmsMessage, simRef: ByteArray?): WireSms = WireSms.newBuilder()
        .setId(m.providerId)
        .setThreadId(m.threadId.coerceAtLeast(0))
        .setAddress(plain(m.address, MAX_ADDRESS))
        .setBoxValue(when (m.box) {
            SmsBox.INBOX -> WireBox.SMS_BOX_INBOX_VALUE
            SmsBox.SENT -> WireBox.SMS_BOX_SENT_VALUE
            SmsBox.DRAFT -> WireBox.SMS_BOX_DRAFT_VALUE
            SmsBox.OUTBOX -> WireBox.SMS_BOX_OUTBOX_VALUE
            SmsBox.FAILED -> WireBox.SMS_BOX_FAILED_VALUE
            SmsBox.QUEUED -> WireBox.SMS_BOX_QUEUED_VALUE
            SmsBox.OTHER -> UNKNOWN_ENUM
        })
        .setBody(body(m.body, MAX_BODY))
        .setTimestampMs(m.dateMillis.coerceAtLeast(1))
        .setRead(m.read)
        .also { b -> simRef?.let { b.setSimRef(ByteString.copyFrom(it)) } }
        .build()

    /**
     * A value of an informational enum that no peer knows (MESSAGES.md §3, ENVELOPE.md fallbacks): the companion shows
     * "other" / "unknown" and offers no action. Used where the gateway has no matching wire value.
     */
    const val UNKNOWN_ENUM = 99

    /**
     * A contact on the wire. `stable_id` is the reader's opaque id (16 bytes; never the lookup key), left empty unless it
     * is exactly that long; `revision` changes with the contact (MESSAGES.md §5.3 "Contact identity").
     */
    fun contact(c: ContactRecord): WireContact = WireContact.newBuilder()
        .setId(c.contactId)
        .setDisplayName(plain(c.displayName, MAX_NAME))
        .setStarred(c.starred)
        .setRevision(c.revision.coerceAtLeast(0))
        .setStableId(c.stableId.unhex()?.takeIf { it.size == STABLE_ID_BYTES }?.let(ByteString::copyFrom) ?: ByteString.EMPTY)
        .addAllPhones(c.phones.mapNotNull { p ->
            val n = storedNumber(p.number) ?: return@mapNotNull null
            val label = p.label?.let { plain(it, MAX_LABEL) }?.ifEmpty { null }
            WireContactPhone.newBuilder().setNumber(n)
                .setType(if (label != null) PhoneType.PHONE_TYPE_CUSTOM else when (p.kind) {
                    PhoneKind.MOBILE -> PhoneType.PHONE_TYPE_MOBILE
                    PhoneKind.HOME -> PhoneType.PHONE_TYPE_HOME
                    PhoneKind.WORK -> PhoneType.PHONE_TYPE_WORK
                    PhoneKind.MAIN -> PhoneType.PHONE_TYPE_MAIN
                    PhoneKind.OTHER -> PhoneType.PHONE_TYPE_OTHER
                })
                .setLabel(label.orEmpty()).build()
        }.take(MAX_PHONES))
        .build()

    fun callLogEntry(e: CallLogEntry, simRef: ByteArray?): WireCallLogEntry {
        val number = observedNumber(e.number)
        return WireCallLogEntry.newBuilder()
            .setId(e.providerId)
            .setNumber(number)
            .setPresentation(presentation(number))
            .setType(when (e.type) {
                CallLogType.INCOMING -> WireCallLogType.CALL_LOG_TYPE_INCOMING
                CallLogType.OUTGOING -> WireCallLogType.CALL_LOG_TYPE_OUTGOING
                CallLogType.MISSED -> WireCallLogType.CALL_LOG_TYPE_MISSED
                CallLogType.VOICEMAIL -> WireCallLogType.CALL_LOG_TYPE_VOICEMAIL
                CallLogType.REJECTED -> WireCallLogType.CALL_LOG_TYPE_REJECTED
                CallLogType.BLOCKED -> WireCallLogType.CALL_LOG_TYPE_BLOCKED
                CallLogType.ANSWERED_EXTERNALLY -> WireCallLogType.CALL_LOG_TYPE_ANSWERED_EXTERNALLY
                CallLogType.OTHER -> WireCallLogType.CALL_LOG_TYPE_UNSPECIFIED
            })
            .also { if (e.type == CallLogType.OTHER) it.typeValue = UNKNOWN_ENUM }
            .setStartedMs(e.dateMillis.coerceAtLeast(1))
            .setDurationS(e.durationSeconds.coerceIn(0, Int.MAX_VALUE.toLong()).toInt())
            .also { b -> simRef?.let { b.setSimRef(ByteString.copyFrom(it)) } }
            .build()
    }

    // ---- device status ----

    /** The bucket's upper bound, a multiple of 5 (MESSAGES.md §5.1: a bucket, never a precise value). */
    fun batteryPercent(b: BatteryBucket): Int = when (b) {
        BatteryBucket.CRITICAL -> 5
        BatteryBucket.LOW -> 20
        BatteryBucket.MEDIUM -> 60
        BatteryBucket.HIGH -> 90
        BatteryBucket.FULL -> 100
    }

    /** Wire value of the service state; a state not yet observed is an unknown value (non-zero, shown as unknown). */
    fun serviceValue(s: ServiceBucket?): Int = if (s == null) UNKNOWN_ENUM else service(s).number

    fun service(s: ServiceBucket): CellularServiceState = when (s) {
        ServiceBucket.IN_SERVICE -> CellularServiceState.CELLULAR_SERVICE_STATE_IN_SERVICE
        ServiceBucket.EMERGENCY_ONLY -> CellularServiceState.CELLULAR_SERVICE_STATE_EMERGENCY_ONLY
        ServiceBucket.NO_SERVICE -> CellularServiceState.CELLULAR_SERVICE_STATE_NO_SERVICE
        ServiceBucket.RADIO_OFF -> CellularServiceState.CELLULAR_SERVICE_STATE_RADIO_OFF
    }

    fun role(r: TelephonyRole): GatewayRole = when (r) {
        TelephonyRole.DIALER -> GatewayRole.GATEWAY_ROLE_DIALER
        TelephonyRole.SMS -> GatewayRole.GATEWAY_ROLE_SMS
        TelephonyRole.CALL_SCREENING -> GatewayRole.GATEWAY_ROLE_CALL_SCREENING
    }
}
