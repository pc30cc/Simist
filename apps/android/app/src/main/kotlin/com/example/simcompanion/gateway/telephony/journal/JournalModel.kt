package com.example.simcompanion.gateway.telephony.journal

import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.UncertainReason

/** Sensitive command kinds that go through the journal. */
enum class OperationKind {
    SMS_SEND, CALL_PLACE, CALL_ANSWER, CALL_REJECT, CALL_END, CALL_HOLD, CALL_UNHOLD, CALL_DTMF, USSD,
}

/**
 * The state of one journaled operation (spec §13 "SMS state model", generalised to calls and USSD).
 *
 * ```
 * ACCEPTED ──► SUBMITTING ──► SUBMITTED ──► SENT_REPORTED ──► DELIVERY_REPORTED
 *    │             │              │               └─────────► FAILED (delivery)
 *    │             │              ├──► COMPLETED (call/USSD effect observed)
 *    │             │              ├──► FAILED
 *    │             │              └──► OUTCOME_UNKNOWN (deadline, reboot) ──► late trustworthy evidence only
 *    │             ├──► FAILED (refused by the platform before submission)
 *    │             └──► OUTCOME_UNKNOWN (crash during submit, unexpected platform error)
 *    ├──► REFUSED (never submitted)
 *    └──► FAILED (process ended before submission: INTERRUPTED_BEFORE_SUBMIT)
 * ```
 * Nothing is ever submitted twice for one operation id. OUTCOME_UNKNOWN is left only on trustworthy evidence (a
 * late SMS sent/delivery callback, an observed call); a resend needs a new user decision and a new operation id.
 */
enum class OperationState {
    ACCEPTED, SUBMITTING, SUBMITTED, SENT_REPORTED, DELIVERY_REPORTED, COMPLETED, FAILED, REFUSED, OUTCOME_UNKNOWN;

    /** No further automatic transition is expected (late evidence may still move OUTCOME_UNKNOWN and SENT_REPORTED). */
    val settled: Boolean
        get() = this in setOf(SENT_REPORTED, DELIVERY_REPORTED, COMPLETED, FAILED, REFUSED, OUTCOME_UNKNOWN)

    fun canMoveTo(next: OperationState): Boolean = next in ALLOWED.getValue(this)

    private companion object {
        val ALLOWED: Map<OperationState, Set<OperationState>> = mapOf(
            ACCEPTED to setOf(SUBMITTING, REFUSED, FAILED),
            SUBMITTING to setOf(SUBMITTED, COMPLETED, FAILED, OUTCOME_UNKNOWN),
            SUBMITTED to setOf(SENT_REPORTED, DELIVERY_REPORTED, COMPLETED, FAILED, OUTCOME_UNKNOWN),
            SENT_REPORTED to setOf(DELIVERY_REPORTED, FAILED),
            OUTCOME_UNKNOWN to setOf(SENT_REPORTED, DELIVERY_REPORTED, COMPLETED, FAILED),
            DELIVERY_REPORTED to emptySet(),
            COMPLETED to emptySet(),
            FAILED to emptySet(),
            REFUSED to emptySet(),
        )
    }
}

/**
 * Deduplication scope: the authenticated peer's stable identity, the operation kind and the peer's operation id
 * (spec §13 "Scope operation IDs to stable authenticated pair identity and operation kind").
 */
data class OperationKey(val peerId: String, val kind: OperationKind, val operationId: String)

/**
 * One operation in the journal. Content-minimal (spec §18 "Command journal: minimal content"): no number, message
 * text, digit or USSD code is stored; [fingerprint] is an HMAC of the canonical intent under a key that never leaves
 * this phone, used only to tell "same intent" from "different intent". [payload] holds kind-specific progress (SMS
 * segment results), also without content.
 */
data class JournalEntry(
    val key: OperationKey,
    val fingerprint: String,
    val state: OperationState,
    val createdWallMillis: Long,
    val updatedWallMillis: Long,
    /** Boot of [deadlineElapsedMillis]; null when unknown (then treated as another boot). */
    val bootId: Long? = null,
    /** Monotonic deadline for the result of a submitted operation; null when nothing is awaited. */
    val deadlineElapsedMillis: Long? = null,
    val refusal: Refusal? = null,
    val uncertain: UncertainReason? = null,
    val failure: Failure? = null,
    /** PendingIntent request code of an SMS send (correlates the platform's callbacks after a process restart). */
    val requestCode: Int? = null,
    /** The gateway's opaque call id: the call an action targeted, or the call a CALL_PLACE produced. */
    val callId: String? = null,
    val payload: String? = null,
)

/** What the journal persists. */
data class JournalSnapshot(val nextRequestCode: Int, val entries: List<JournalEntry>)

/** Durable storage for the journal (spec §13 "Retention outlives transport sessions and process restarts"). */
interface JournalStore {
    fun load(): JournalSnapshot
    fun save(snapshot: JournalSnapshot)
}

/** Journal settings. */
data class JournalPolicy(
    /** How long settled entries are kept. Must exceed the companion's command retry horizon (spec §13). */
    val retentionMillis: Long = 7L * 24 * 60 * 60 * 1000,
    /** Upper bound on entries; the oldest settled ones go first, unsettled ones are never dropped. */
    val maxEntries: Int = 5000,
)
