package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.CallState
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.IdRange
import com.example.simcompanion.protocol.v1.SimStatus
import com.example.simcompanion.protocol.v1.SmsMessage
import com.google.protobuf.ByteString

/** Mirrors constants.json `catalogue` (MESSAGES.md). CatalogueTest fails if they drift. PROPOSED defaults. */
object CatalogueLimits {
    const val PROTOCOL_MINOR: Int = 1
    const val MAX_CURSOR_BYTES: Int = 64
    const val MAX_PAGE_ITEMS: Int = 50
    const val MAX_ID_RANGES: Int = 256
    const val MAX_MODIFY_IDS: Int = 100
    const val MIN_REF_BYTES: Int = 8
    const val MAX_REF_BYTES: Int = 16
    const val MAX_SMS_BODY_CHARS: Int = 4_000
    const val MAX_SMS_SEGMENTS: Int = 255
    const val MAX_ADDRESS_CHARS: Int = 64
    const val MAX_NUMBER_CHARS: Int = 40
    const val MAX_DESTINATION_DIGITS: Int = 20
    const val MAX_NAME_CHARS: Int = 128
    const val MAX_LABEL_CHARS: Int = 32
    const val MAX_CONTACT_PHONES: Int = 16
    const val CONTACT_STABLE_ID_BYTES: Int = 16
    const val MAX_CARRIER_NAME_CHARS: Int = 64
    const val MAX_SIGNAL_LEVEL: Int = 4
    const val MAX_SLOT_INDEX: Int = 3
    const val MAX_ROLES: Int = 4
    const val MAX_FEATURES: Int = 32
    const val MAX_CALLS: Int = 4
    const val MAX_CALL_ACTIONS: Int = 8
    const val MAX_DTMF_DIGITS: Int = 32
    const val MAX_USSD_CODE_CHARS: Int = 32
    const val MAX_USSD_TEXT_CHARS: Int = 512
    const val L2CAP_MIN_PSM: Int = 128
    const val L2CAP_MAX_PSM: Int = 255
    const val MAX_L2CAP_OFFER_VALID_MS: Int = 30_000
}

/**
 * Admission and body rules of the application message catalogue (packages/protocol/MESSAGES.md §2, §4),
 * called by [EnvelopeReceiver] after the EV1 binding checks. Decisions on parsed values only.
 */
object CatalogueValidator {
    enum class Flow { GATEWAY_TO_COMPANION, COMPANION_TO_GATEWAY, BOTH }

    class Admission(val flow: Flow, val channels: Set<Int>)

    private val C = Channel.CHANNEL_CONTROL.number
    private val B = Channel.CHANNEL_BULK.number
    private val M = Channel.CHANNEL_MEDIA.number
    private fun g2c(vararg ch: Int) = Admission(Flow.GATEWAY_TO_COMPANION, ch.toSet())
    private fun c2g(vararg ch: Int) = Admission(Flow.COMPANION_TO_GATEWAY, ch.toSet())

    /** MESSAGES.md §2 (constants.json `catalogue.bodies`). */
    val ADMISSION: Map<Envelope.BodyCase, Admission> = mapOf(
        Envelope.BodyCase.L2CAP_OFFER to g2c(C),
        Envelope.BodyCase.L2CAP_BIND to c2g(C, B, M),
        Envelope.BodyCase.L2CAP_RELEASE to Admission(Flow.BOTH, setOf(C)),
        Envelope.BodyCase.OPERATION_UPDATE to g2c(C),
        Envelope.BodyCase.STATUS_REQUEST to c2g(C),
        Envelope.BodyCase.SMS_PAGE to g2c(C, B),
        Envelope.BodyCase.SMS_EVENT to g2c(C),
        Envelope.BodyCase.SMS_SEND to c2g(C),
        Envelope.BodyCase.SMS_MODIFY to c2g(C),
        Envelope.BodyCase.CALL_STATE to g2c(C),
        Envelope.BodyCase.CALL_SNAPSHOT to g2c(C),
        Envelope.BodyCase.CALL_COMMAND to c2g(C),
        Envelope.BodyCase.CALL_DIAL to c2g(C),
        Envelope.BodyCase.MISSED_CALL to g2c(C),
        Envelope.BodyCase.SYNC_REQUEST to c2g(C, B),
        Envelope.BodyCase.RECONCILE_REQUEST to c2g(C, B),
        Envelope.BodyCase.RECONCILE_RESULT to g2c(C, B),
        Envelope.BodyCase.DATASET_CHANGED to g2c(C),
        Envelope.BodyCase.CONTACTS_PAGE to g2c(C, B),
        Envelope.BodyCase.CALL_LOG_PAGE to g2c(C, B),
        Envelope.BodyCase.USSD_REQUEST to c2g(C),
        Envelope.BodyCase.USSD_RESPONSE to g2c(C),
        Envelope.BodyCase.USSD_SESSION_ENDED to g2c(C),
        Envelope.BodyCase.SYNTHETIC_EVENT to g2c(C), // debug builds only (MESSAGES.md §12)
    )

    private val OPERATION_BODIES = setOf(
        Envelope.BodyCase.SMS_SEND, Envelope.BodyCase.SMS_MODIFY, Envelope.BodyCase.CALL_COMMAND,
        Envelope.BodyCase.CALL_DIAL, Envelope.BodyCase.USSD_REQUEST,
    )
    private val CORRELATED_BODIES = setOf(
        Envelope.BodyCase.SMS_PAGE, Envelope.BodyCase.CONTACTS_PAGE, Envelope.BodyCase.CALL_LOG_PAGE,
        Envelope.BodyCase.RECONCILE_RESULT,
    )

    fun isCatalogue(body: Envelope.BodyCase): Boolean = body in ADMISSION

    /** MESSAGES.md §2: channel, direction and minor. */
    fun admitted(e: Envelope): Boolean {
        val a = ADMISSION[e.bodyCase] ?: return false
        val directionOk = when (a.flow) {
            Flow.GATEWAY_TO_COMPANION -> e.directionValue == Direction.DIRECTION_GATEWAY_TO_COMPANION.number
            Flow.COMPANION_TO_GATEWAY -> e.directionValue == Direction.DIRECTION_COMPANION_TO_GATEWAY.number
            Flow.BOTH -> true
        }
        return e.channelValue in a.channels && directionOk && e.protocolMinor.toUInt() >= CatalogueLimits.PROTOCOL_MINOR.toUInt()
    }

    // ---- binding enums (MESSAGES.md §3): only these values are accepted ----
    private val KNOWN_DATASET = 1..3
    private val KNOWN_SMS_EVENT_KIND = 1..3
    private val KNOWN_MODIFY_ACTION = 1..2
    private val KNOWN_CALL_ACTION = 1..6
    private val KNOWN_L2CAP_PURPOSE = 1..2

    private const val STATE_FAILED = 6
    private const val STATE_REFUSED = 8
    private val STATE_NO_ERROR = 1..5
    private const val CALL_ENDED = 8
    private val CALL_STATUS_KNOWN = 1..9
    private const val ACTION_DTMF = 6
    private const val PRESENTATION_ALLOWED = 1
    private const val PHONE_TYPE_CUSTOM = 6
    private const val EVENT_REMOVED = 3

    private val DESTINATION = Regex("\\+?[0-9]{1,${CatalogueLimits.MAX_DESTINATION_DIGITS}}")
    private val OBSERVED_NUMBER = Regex("[0-9+*#]*")
    private val STORED_NUMBER = Regex("[0-9+*#,;() ./\\-]+")
    private val DTMF = Regex("[0-9*#A-D]+")
    private val USSD = Regex("[*#][0-9*#]+#")

    /** First violated rule of MESSAGES.md §4 for a catalogue body, or null. */
    fun violation(e: Envelope): String? {
        val name = e.bodyCase.name.lowercase()
        if (e.bodyCase in OPERATION_BODIES && e.operationId.size() != ProtocolLimits.OPERATION_ID_BYTES) return "$name.operation_id"
        if (e.bodyCase in CORRELATED_BODIES && e.correlationId.isEmpty) return "$name.correlation_id"
        return when (e.bodyCase) {
            Envelope.BodyCase.L2CAP_OFFER -> with(e.l2CapOffer) {
                when {
                    offerId.size() != 16 -> "l2cap_offer.offer_id"
                    psm !in CatalogueLimits.L2CAP_MIN_PSM..CatalogueLimits.L2CAP_MAX_PSM -> "l2cap_offer.psm"
                    purposeValue !in KNOWN_L2CAP_PURPOSE -> "l2cap_offer.purpose"
                    validForMs !in 1..CatalogueLimits.MAX_L2CAP_OFFER_VALID_MS -> "l2cap_offer.valid_for_ms"
                    else -> null
                }
            }
            Envelope.BodyCase.L2CAP_BIND -> with(e.l2CapBind) {
                when {
                    offerId.size() != 16 -> "l2cap_bind.offer_id"
                    purposeValue !in KNOWN_L2CAP_PURPOSE -> "l2cap_bind.purpose"
                    else -> null
                }
            }
            Envelope.BodyCase.SYNTHETIC_EVENT -> if (e.syntheticEvent.seq == 0) "synthetic_event.seq" else null
            Envelope.BodyCase.L2CAP_RELEASE -> with(e.l2CapRelease) {
                when {
                    offerId.size() != 16 -> "l2cap_release.offer_id"
                    reasonValue == 0 -> "l2cap_release.reason"
                    else -> null
                }
            }
            Envelope.BodyCase.OPERATION_UPDATE -> operationUpdate(e)
            Envelope.BodyCase.STATUS_REQUEST -> null
            Envelope.BodyCase.SMS_PAGE -> with(e.smsPage) {
                if (messagesCount > CatalogueLimits.MAX_PAGE_ITEMS) return "sms_page.messages"
                val seen = HashSet<Long>()
                for (m in messagesList) smsMessage("sms_page.messages", m, seen)?.let { return it }
                if (!cursor(nextCursor, required = true)) "sms_page.next_cursor" else null
            }
            Envelope.BodyCase.SMS_EVENT -> with(e.smsEvent) {
                if (kindValue !in KNOWN_SMS_EVENT_KIND) return "sms_event.kind"
                if (kindValue != EVENT_REMOVED) {
                    if (!hasMessage()) return "sms_event.message"
                    smsMessage("sms_event.message", message, null)?.let { return it }
                    if (removedId != 0L) return "sms_event.removed_id"
                } else {
                    if (hasMessage()) return "sms_event.message"
                    if (removedId == 0L) return "sms_event.removed_id"
                }
                if (eventSeq == 0L) "sms_event.event_seq" else null
            }
            Envelope.BodyCase.SMS_SEND -> with(e.smsSend) {
                when {
                    !ref(simRef, optional = false) -> "sms_send.sim_ref"
                    !DESTINATION.matches(destination) -> "sms_send.destination"
                    !bodyText(body, 1, CatalogueLimits.MAX_SMS_BODY_CHARS) -> "sms_send.body"
                    else -> null
                }
            }
            Envelope.BodyCase.SMS_MODIFY -> with(e.smsModify) {
                when {
                    actionValue !in KNOWN_MODIFY_ACTION -> "sms_modify.action"
                    idsCount !in 1..CatalogueLimits.MAX_MODIFY_IDS || !uniqueNonZero(idsList) -> "sms_modify.ids"
                    else -> null
                }
            }
            Envelope.BodyCase.CALL_STATE -> callState("call_state", e.callState, null)
            Envelope.BodyCase.CALL_SNAPSHOT -> with(e.callSnapshot) {
                if (callsCount > CatalogueLimits.MAX_CALLS) return "call_snapshot.calls"
                val seen = HashSet<ByteString>()
                for (c in callsList) callState("call_snapshot.calls", c, seen)?.let { return it }
                null
            }
            Envelope.BodyCase.CALL_COMMAND -> with(e.callCommand) {
                when {
                    !ref(callRef, optional = false) -> "call_command.call_ref"
                    actionValue !in KNOWN_CALL_ACTION -> "call_command.action"
                    actionValue == ACTION_DTMF &&
                        !(codePoints(dtmfDigits) <= CatalogueLimits.MAX_DTMF_DIGITS && DTMF.matches(dtmfDigits)) ->
                        "call_command.dtmf_digits"
                    actionValue != ACTION_DTMF && dtmfDigits.isNotEmpty() -> "call_command.dtmf_digits"
                    else -> null
                }
            }
            Envelope.BodyCase.CALL_DIAL -> with(e.callDial) {
                when {
                    !ref(simRef, optional = false) -> "call_dial.sim_ref"
                    !DESTINATION.matches(number) -> "call_dial.number"
                    else -> null
                }
            }
            Envelope.BodyCase.MISSED_CALL -> with(e.missedCall) {
                when {
                    !ref(callRef, optional = false) -> "missed_call.call_ref"
                    else -> presentedNumber("missed_call", number, presentationValue) ?: when {
                        !ref(simRef, optional = true) -> "missed_call.sim_ref"
                        startedMs == 0L -> "missed_call.started_ms"
                        else -> null
                    }
                }
            }
            Envelope.BodyCase.SYNC_REQUEST -> with(e.syncRequest) {
                when {
                    datasetValue !in KNOWN_DATASET -> "sync_request.dataset"
                    !cursor(cursor, required = false) -> "sync_request.cursor"
                    pageSize !in 1..CatalogueLimits.MAX_PAGE_ITEMS -> "sync_request.page_size"
                    !ranges(fetchIdsList, null) || (fetchIdsCount > 0 && !cursor.isEmpty) -> "sync_request.fetch_ids"
                    else -> null
                }
            }
            Envelope.BodyCase.RECONCILE_REQUEST -> with(e.reconcileRequest) {
                when {
                    datasetValue !in KNOWN_DATASET -> "reconcile_request.dataset"
                    !hasWindow() || !window(window) -> "reconcile_request.window"
                    !ranges(heldList, window) -> "reconcile_request.held"
                    else -> null
                }
            }
            Envelope.BodyCase.RECONCILE_RESULT -> with(e.reconcileResult) {
                when {
                    datasetValue !in KNOWN_DATASET -> "reconcile_result.dataset"
                    !hasWindow() || !window(window) -> "reconcile_result.window"
                    !ranges(removedList, window) -> "reconcile_result.removed"
                    !ranges(missingList, window) -> "reconcile_result.missing"
                    else -> null
                }
            }
            Envelope.BodyCase.DATASET_CHANGED -> with(e.datasetChanged) {
                when {
                    datasetValue == 0 -> "dataset_changed.dataset"
                    eventSeq == 0L -> "dataset_changed.event_seq"
                    else -> null
                }
            }
            Envelope.BodyCase.CONTACTS_PAGE -> contactsPage(e)
            Envelope.BodyCase.CALL_LOG_PAGE -> callLogPage(e)
            Envelope.BodyCase.USSD_REQUEST -> with(e.ussdRequest) {
                when {
                    !ref(simRef, optional = false) -> "ussd_request.sim_ref"
                    !(codePoints(code) <= CatalogueLimits.MAX_USSD_CODE_CHARS && USSD.matches(code)) -> "ussd_request.code"
                    else -> null
                }
            }
            Envelope.BodyCase.USSD_RESPONSE -> with(e.ussdResponse) {
                when {
                    operationId.size() != ProtocolLimits.OPERATION_ID_BYTES -> "ussd_response.operation_id"
                    !bodyText(text, 0, CatalogueLimits.MAX_USSD_TEXT_CHARS) -> "ussd_response.text"
                    else -> null
                }
            }
            Envelope.BodyCase.USSD_SESSION_ENDED -> with(e.ussdSessionEnded) {
                when {
                    operationId.size() != ProtocolLimits.OPERATION_ID_BYTES -> "ussd_session_ended.operation_id"
                    reasonValue == 0 -> "ussd_session_ended.reason"
                    else -> null
                }
            }
            else -> throw IllegalArgumentException("not a catalogue body: ${e.bodyCase}")
        }
    }

    /** Minor-1 rules of device_status (MESSAGES.md §4.1), after the EV1 1.0 rules. */
    fun deviceStatusExtension(sims: List<SimStatus>, rolesHeld: List<Int>, features: List<Int>): String? {
        for (s in sims) {
            if (s.hasSlotIndex() && s.slotIndex.toUInt() > CatalogueLimits.MAX_SLOT_INDEX.toUInt()) return "device_status.sims.slot_index"
            if (!plainText(s.carrierName, 0, CatalogueLimits.MAX_CARRIER_NAME_CHARS)) return "device_status.sims.carrier_name"
            if (s.hasSignalLevel() && s.signalLevel.toUInt() > CatalogueLimits.MAX_SIGNAL_LEVEL.toUInt()) return "device_status.sims.signal_level"
        }
        if (rolesHeld.size > CatalogueLimits.MAX_ROLES || !uniqueNonZero(rolesHeld)) return "device_status.roles_held"
        if (features.size > CatalogueLimits.MAX_FEATURES || !uniqueNonZero(features)) return "device_status.features"
        return null
    }

    private fun operationUpdate(e: Envelope): String? = with(e.operationUpdate) {
        val n = segmentCount.toUInt()
        when {
            operationId.size() != ProtocolLimits.OPERATION_ID_BYTES ||
                (!e.operationId.isEmpty && e.operationId != operationId) -> "operation_update.operation_id"
            kindValue == 0 -> "operation_update.kind"
            stateValue == 0 -> "operation_update.state"
            revision == 0 -> "operation_update.revision"
            (stateValue == STATE_FAILED || stateValue == STATE_REFUSED) && errorCodeValue == 0 -> "operation_update.error_code"
            stateValue in STATE_NO_ERROR && errorCodeValue != 0 -> "operation_update.error_code"
            !ref(callRef, optional = true) -> "operation_update.call_ref"
            n > CatalogueLimits.MAX_SMS_SEGMENTS.toUInt() -> "operation_update.segment_count"
            segmentsSent.toUInt() > n || segmentsDelivered.toUInt() > n || segmentsFailed.toUInt() > n ||
                segmentsSent.toUInt().toULong() + segmentsFailed.toUInt().toULong() > n.toULong() -> "operation_update.segments"
            else -> null
        }
    }

    private fun smsMessage(p: String, m: SmsMessage, seen: MutableSet<Long>?): String? {
        if (m.id == 0L || (seen != null && !seen.add(m.id))) return "$p.id"
        return when {
            !plainText(m.address, 0, CatalogueLimits.MAX_ADDRESS_CHARS) -> "$p.address"
            m.boxValue == 0 -> "$p.box"
            !bodyText(m.body, 0, CatalogueLimits.MAX_SMS_BODY_CHARS) -> "$p.body"
            m.timestampMs == 0L -> "$p.timestamp_ms"
            !ref(m.simRef, optional = true) -> "$p.sim_ref"
            !(m.operationId.isEmpty || m.operationId.size() == ProtocolLimits.OPERATION_ID_BYTES) -> "$p.operation_id"
            m.segmentCount.toUInt() > CatalogueLimits.MAX_SMS_SEGMENTS.toUInt() -> "$p.segment_count"
            else -> null
        }
    }

    private fun callState(p: String, c: CallState, seen: MutableSet<ByteString>?): String? {
        if (!ref(c.callRef, optional = false) || (seen != null && !seen.add(c.callRef))) return "$p.call_ref"
        val actions = c.supportedActionsValueList
        return when {
            c.revision == 0L -> "$p.revision"
            c.directionValue == 0 -> "$p.direction"
            c.statusValue == 0 -> "$p.status"
            !ref(c.simRef, optional = true) -> "$p.sim_ref"
            !numberCharset(c.number) -> "$p.number"
            c.presentationValue == 0 -> "$p.presentation"
            c.number.isNotEmpty() && c.presentationValue != PRESENTATION_ALLOWED -> "$p.number"
            actions.size > CatalogueLimits.MAX_CALL_ACTIONS || !uniqueNonZero(actions) -> "$p.supported_actions"
            c.statusValue == CALL_ENDED && c.endCauseValue == 0 -> "$p.end_cause"
            c.statusValue in CALL_STATUS_KNOWN && c.statusValue != CALL_ENDED && c.endCauseValue != 0 -> "$p.end_cause"
            !(c.operationId.isEmpty || c.operationId.size() == ProtocolLimits.OPERATION_ID_BYTES) -> "$p.operation_id"
            c.emergency && actions.isNotEmpty() -> "$p.emergency"
            else -> null
        }
    }

    private fun presentedNumber(p: String, number: String, presentation: Int): String? = when {
        !numberCharset(number) -> "$p.number"
        presentation == 0 -> "$p.presentation"
        number.isNotEmpty() && presentation != PRESENTATION_ALLOWED -> "$p.number"
        else -> null
    }

    private fun contactsPage(e: Envelope): String? {
        val page = e.contactsPage
        if (page.contactsCount > CatalogueLimits.MAX_PAGE_ITEMS) return "contacts_page.contacts"
        val seen = HashSet<Long>()
        val seenStable = HashSet<com.google.protobuf.ByteString>()
        val p = "contacts_page.contacts"
        for (c in page.contactsList) {
            if (c.id == 0L || !seen.add(c.id)) return "$p.id"
            if (!plainText(c.displayName, 0, CatalogueLimits.MAX_NAME_CHARS)) return "$p.display_name"
            if (!plainText(c.organization, 0, CatalogueLimits.MAX_NAME_CHARS)) return "$p.organization"
            if (c.phonesCount > CatalogueLimits.MAX_CONTACT_PHONES) return "$p.phones"
            for (ph in c.phonesList) {
                if (!(codePoints(ph.number) <= CatalogueLimits.MAX_NUMBER_CHARS && STORED_NUMBER.matches(ph.number))) {
                    return "$p.phones.number"
                }
                if (ph.typeValue == 0) return "$p.phones.type"
                if (!plainText(ph.label, 0, CatalogueLimits.MAX_LABEL_CHARS) ||
                    (ph.label.isNotEmpty() && ph.typeValue != PHONE_TYPE_CUSTOM)
                ) {
                    return "$p.phones.label"
                }
            }
            // Empty (a gateway built before the field) or exactly CONTACT_STABLE_ID_BYTES; unique when set.
            val sid = c.stableId
            if ((sid.size() != 0 && sid.size() != CatalogueLimits.CONTACT_STABLE_ID_BYTES) ||
                (!sid.isEmpty && !seenStable.add(sid))
            ) {
                return "$p.stable_id"
            }
        }
        return if (!cursor(page.nextCursor, required = true)) "contacts_page.next_cursor" else null
    }

    private fun callLogPage(e: Envelope): String? {
        val page = e.callLogPage
        if (page.entriesCount > CatalogueLimits.MAX_PAGE_ITEMS) return "call_log_page.entries"
        val seen = HashSet<Long>()
        val p = "call_log_page.entries"
        for (c in page.entriesList) {
            if (c.id == 0L || !seen.add(c.id)) return "$p.id"
            presentedNumber(p, c.number, c.presentationValue)?.let { return it }
            if (c.typeValue == 0) return "$p.type"
            if (c.startedMs == 0L) return "$p.started_ms"
            if (!ref(c.simRef, optional = true)) return "$p.sim_ref"
        }
        return if (!cursor(page.nextCursor, required = true)) "call_log_page.next_cursor" else null
    }

    // ---- helpers (MESSAGES.md §3) ----

    private fun codePoints(s: String) = s.codePointCount(0, s.length)
    private fun isControl(cp: Int) = cp < 0x20 || cp in 0x7F..0x9F

    /** min..max code points, no C0/C1 control characters. */
    private fun plainText(s: String, min: Int, max: Int) = codePoints(s) in min..max && s.codePoints().noneMatch(::isControl)

    /** min..max code points; control characters other than TAB, LF, CR are not allowed. */
    private fun bodyText(s: String, min: Int, max: Int) =
        codePoints(s) in min..max && s.codePoints().noneMatch { isControl(it) && it != 0x09 && it != 0x0A && it != 0x0D }

    private fun ref(b: ByteString, optional: Boolean) =
        (optional && b.isEmpty) || b.size() in CatalogueLimits.MIN_REF_BYTES..CatalogueLimits.MAX_REF_BYTES

    private fun cursor(b: ByteString, required: Boolean) = b.size() in (if (required) 1 else 0)..CatalogueLimits.MAX_CURSOR_BYTES

    private fun numberCharset(s: String) = codePoints(s) <= CatalogueLimits.MAX_NUMBER_CHARS && OBSERVED_NUMBER.matches(s)

    private fun <T> uniqueNonZero(values: List<T>): Boolean =
        values.none { it == 0 || it == 0L } && values.toSet().size == values.size

    private fun window(w: IdRange) = w.first.toULong() >= 1uL && w.first.toULong() <= w.last.toULong()

    /** count <= max_id_ranges; each 1 <= first <= last; strictly ascending, not overlapping; inside the window. */
    private fun ranges(list: List<IdRange>, window: IdRange?): Boolean {
        if (list.size > CatalogueLimits.MAX_ID_RANGES) return false
        var prev: ULong? = null
        for (r in list) {
            val a = r.first.toULong()
            val b = r.last.toULong()
            if (a < 1uL || a > b) return false
            if (prev != null && a <= prev) return false
            if (window != null && (a < window.first.toULong() || b > window.last.toULong())) return false
            prev = b
        }
        return true
    }
}

/**
 * The explicit intent of a sensitive command (ENVELOPE.md §9, MESSAGES.md §6), compared as parsed values
 * when an operation id is seen again: equal → return the recorded outcome; different → OPERATION_CONFLICT.
 * Never a hash of serialized bytes. `null` for bodies that are not journaled commands.
 */
data class OperationIntent(val body: Envelope.BodyCase, val fields: List<Any>) {
    companion object {
        fun of(e: Envelope): OperationIntent? = when (e.bodyCase) {
            Envelope.BodyCase.SMS_SEND -> with(e.smsSend) {
                OperationIntent(e.bodyCase, listOf(simRef, destination, body, requestDeliveryReport))
            }
            // The ids are a set: order and the wire form do not change the intent.
            Envelope.BodyCase.SMS_MODIFY -> with(e.smsModify) { OperationIntent(e.bodyCase, listOf(actionValue, idsList.toSet())) }
            Envelope.BodyCase.CALL_COMMAND -> with(e.callCommand) {
                OperationIntent(e.bodyCase, listOf(callRef, actionValue, dtmfDigits))
            }
            Envelope.BodyCase.CALL_DIAL -> with(e.callDial) { OperationIntent(e.bodyCase, listOf(simRef, number)) }
            Envelope.BodyCase.USSD_REQUEST -> with(e.ussdRequest) { OperationIntent(e.bodyCase, listOf(simRef, code)) }
            else -> null
        }
    }
}
