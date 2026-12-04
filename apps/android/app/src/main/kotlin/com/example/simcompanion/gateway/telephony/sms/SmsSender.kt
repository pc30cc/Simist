// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/SmsRepo.kt
package com.example.simcompanion.gateway.telephony.sms

import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.Cancellable
import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyClock
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyScheduler
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import com.example.simcompanion.gateway.telephony.device.SimChoice
import com.example.simcompanion.gateway.telephony.device.SimDirectory
import com.example.simcompanion.gateway.telephony.device.SimSelection
import com.example.simcompanion.gateway.telephony.journal.CommandContext
import com.example.simcompanion.gateway.telephony.journal.CommandResult
import com.example.simcompanion.gateway.telephony.journal.IntentFingerprinter
import com.example.simcompanion.gateway.telephony.journal.JournalEntry
import com.example.simcompanion.gateway.telephony.journal.JournalWriteException
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationKey
import com.example.simcompanion.gateway.telephony.journal.OperationKind
import com.example.simcompanion.gateway.telephony.journal.OperationState
import java.util.concurrent.CopyOnWriteArrayList

/** A send request from the companion. [subscriptionId] null: the default SMS SIM, or the only one. */
data class SmsSendCommand(val destination: String, val body: String, val subscriptionId: Int?)

/** SmsManager for one SIM. [send] submits all [parts] at once, with per-segment sent and delivery callbacks. */
interface SmsTransport {
    fun divide(subscriptionId: Int, body: String): List<String>
    fun send(subscriptionId: Int, destination: String, parts: List<String>, requestCode: Int)
}

/** A delivery report's status (TP-Status of the status report PDU, 3GPP TS 23.040). */
sealed interface DeliveryStatus {
    data object Delivered : DeliveryStatus
    /** The network is still trying: not a report yet. */
    data object Pending : DeliveryStatus
    data class NotDelivered(val status: Int) : DeliveryStatus
    /** The callback carried no readable report: nothing is concluded from it. */
    data object Unreadable : DeliveryStatus

    companion object {
        fun classify(status: Int?): DeliveryStatus = when {
            status == null || status < 0 -> Unreadable
            status < 0x20 -> Delivered          // 0x00–0x1F: short message received (or transaction completed)
            status < 0x40 -> Pending            // 0x20–0x3F: temporary error, SC still trying
            else -> NotDelivered(status)        // 0x40 and above: permanent error / SC gave up
        }
    }
}

data class SmsTimeouts(
    /** How long all sent callbacks may take before the outcome is unknown. Delivery reports have no deadline. */
    val sentMillis: Long = 180_000,
    val maxSegments: Int = 20,
)

/**
 * Sends SMS through the operation journal (spec §13, §17): accepted → submitting → submitted → sent-reported →
 * delivery-reported, or failed, or outcome unknown after a crash, a reboot or a missing sent callback. One operation id
 * is submitted at most once, also across restarts; a retry with the same id returns the stored state, a retry with a
 * different message under the same id is refused (INTENT_MISMATCH) and sends nothing.
 *
 * As a non-default SMS app, Android writes the sent message into the provider itself (the original's observation).
 */
class SmsSendExecutor(
    private val journal: OperationJournal,
    private val fingerprints: IntentFingerprinter,
    private val access: AccessStatus,
    private val sims: SimDirectory,
    private val transport: SmsTransport,
    private val scheduler: TelephonyScheduler,
    private val clock: TelephonyClock,
    private val log: TelephonyLog,
    private val timeouts: SmsTimeouts = SmsTimeouts(),
) {
    private val listeners = CopyOnWriteArrayList<(CommandResult) -> Unit>()
    private val timers = HashMap<OperationKey, Cancellable>()

    /** Every later change of an SMS operation (sent, delivered, failed, unknown), for the companion. */
    fun addResultListener(l: (CommandResult) -> Unit) { listeners += l }

    /** Re-arms the sent deadline of SMS operations a previous process left SUBMITTED in this boot. */
    @Synchronized
    fun resume() {
        val now = clock.elapsedMillis()
        for (e in journal.all()) {
            if (e.key.kind != OperationKind.SMS_SEND || e.state != OperationState.SUBMITTED) continue
            arm(e.key, ((e.deadlineElapsedMillis ?: now) - now).coerceAtLeast(0))
        }
    }

    @Synchronized
    fun execute(ctx: CommandContext, cmd: SmsSendCommand): CommandResult {
        val key = OperationKey(ctx.peerId, OperationKind.SMS_SEND, ctx.operationId)
        if (journal.unavailable) return CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)
        val result = try {
            val fp = fingerprints.of("sms", cmd.destination, cmd.body, cmd.subscriptionId?.toString())
            when (val b = journal.begin(key, fp)) {
                is OperationJournal.Begin.Existing -> CommandResult.of(b.entry, replayed = true)
                is OperationJournal.Begin.Mismatch -> CommandResult.refusedUnjournaled(key, Refusal.INTENT_MISMATCH)
                is OperationJournal.Begin.New -> submit(ctx, key, cmd)
            }
        } catch (e: JournalWriteException) {
            CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)
        }
        log.event(TelEvent.SMS_SUBMIT, LogField.id("op", ctx.operationId), LogField.enum("state", result.state),
            LogField.enum("refusal", result.refusal), LogField.flag("replayed", result.replayed))
        return result
    }

    private fun submit(ctx: CommandContext, key: OperationKey, cmd: SmsSendCommand): CommandResult {
        refusalFor(ctx, cmd)?.let { return CommandResult.of(journal.refuse(key, it)!!) }
        val sub = when (val c = SimSelection.resolve(cmd.subscriptionId, sims.activeSubscriptionIds(), sims.defaultSmsSubscriptionId())) {
            is SimChoice.Refuse -> return CommandResult.of(journal.refuse(key, c.refusal)!!)
            is SimChoice.Use -> c.subscriptionId
        }
        val parts = try {
            transport.divide(sub, cmd.body)
        } catch (e: RuntimeException) {
            return CommandResult.of(journal.refuse(key, Refusal.TELEPHONY_UNAVAILABLE)!!)
        }
        if (parts.isEmpty() || parts.size > timeouts.maxSegments) return CommandResult.of(journal.refuse(key, Refusal.INVALID_ARGUMENT)!!)
        val rc = journal.allocateRequestCode()
        journal.markSubmitting(key, timeouts.sentMillis) {
            it.copy(requestCode = rc, payload = SmsSegments(parts.size).encode())
        }
        try {
            transport.send(sub, cmd.destination, parts, rc)
        } catch (e: IllegalArgumentException) {
            return CommandResult.of(fail(key, Failure(FailurePhase.NOT_SUBMITTED))!!)
        } catch (e: SecurityException) {
            return CommandResult.of(fail(key, Failure(FailurePhase.NOT_SUBMITTED))!!)
        } catch (e: RuntimeException) {
            return CommandResult.of(journal.transition(key, OperationState.OUTCOME_UNKNOWN) {
                it.copy(uncertain = UncertainReason.PLATFORM_ERROR_DURING_SUBMIT, deadlineElapsedMillis = null)
            }!!)
        }
        val e = journal.transition(key, OperationState.SUBMITTED)!!
        arm(key, timeouts.sentMillis)
        return CommandResult.of(e)
    }

    private fun refusalFor(ctx: CommandContext, cmd: SmsSendCommand): Refusal? = when {
        !ctx.fresh -> Refusal.STALE_COMMAND
        !access.granted(TelephonyPermission.SEND_SMS) -> Refusal.PERMISSION_MISSING
        cmd.destination.isBlank() || cmd.body.isEmpty() -> Refusal.INVALID_ARGUMENT
        else -> null
    }

    /** The platform's sent callback for one segment. [error] null: RESULT_OK; otherwise the result code. */
    @Synchronized
    fun onSent(requestCode: Int, part: Int, count: Int, error: Int?) =
        apply(requestCode) { it.onSent(part, count, error) }

    /** The platform's delivery callback for one segment. */
    @Synchronized
    fun onDelivery(requestCode: Int, part: Int, count: Int, status: DeliveryStatus) {
        val error = when (status) {
            DeliveryStatus.Delivered -> null
            is DeliveryStatus.NotDelivered -> status.status
            DeliveryStatus.Pending, DeliveryStatus.Unreadable -> return
        }
        apply(requestCode) { it.onDelivery(part, count, error) }
    }

    private fun apply(requestCode: Int, step: (SmsSegments) -> Pair<SmsSegments, List<SmsSegments.Result>>) {
        val entry = journal.byRequestCode(requestCode) ?: return
        if (entry.key.kind != OperationKind.SMS_SEND) return
        val seg = SmsSegments.decode(entry.payload) ?: return
        val (next, results) = step(seg)
        if (next == seg) return
        journal.update(entry.key) { it.copy(payload = next.encode()) }
        for (r in results) {
            val updated = when (r) {
                SmsSegments.Result.Sent -> journal.transition(entry.key, OperationState.SENT_REPORTED) {
                    it.copy(uncertain = null, deadlineElapsedMillis = null)
                }
                is SmsSegments.Result.SendFailed -> fail(entry.key, Failure(FailurePhase.SEND, r.error))
                SmsSegments.Result.Delivered -> journal.transition(entry.key, OperationState.DELIVERY_REPORTED) {
                    it.copy(uncertain = null, deadlineElapsedMillis = null)
                }
                is SmsSegments.Result.DeliveryFailed -> fail(entry.key, Failure(FailurePhase.DELIVERY, r.error))
            } ?: continue
            if (updated.state.settled) timers.remove(entry.key)?.cancel()
            log.event(TelEvent.SMS_RESULT, LogField.id("op", entry.key.operationId), LogField.enum("state", updated.state))
            notify(updated)
        }
    }

    private fun fail(key: OperationKey, f: Failure): JournalEntry? =
        journal.transition(key, OperationState.FAILED) { it.copy(failure = f, uncertain = null, deadlineElapsedMillis = null) }

    private fun arm(key: OperationKey, delay: Long) {
        timers.remove(key)?.cancel()
        timers[key] = scheduler.schedule(delay) {
            val expired = synchronized(this) {
                timers.remove(key)
                journal.expireDeadlines()
            }
            expired.filter { it.key.kind == OperationKind.SMS_SEND }.forEach(::notify)
        }
    }

    private fun notify(e: JournalEntry) {
        val r = CommandResult.of(e)
        listeners.forEach { it(r) }
    }
}
