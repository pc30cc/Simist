// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/Ussd.kt
// (the TelephonyManager.sendUssdRequest path only)
package com.example.simcompanion.gateway.telephony.ussd

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.telephony.TelephonyManager
import com.example.simcompanion.gateway.telephony.calls.DialPolicy
import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.Cancellable
import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelEvent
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
import com.example.simcompanion.gateway.telephony.journal.JournalWriteException
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationKey
import com.example.simcompanion.gateway.telephony.journal.OperationKind
import com.example.simcompanion.gateway.telephony.journal.OperationState

/** `TelephonyManager.sendUssdRequest` for one SIM; the callbacks may come on any thread. */
interface UssdTransport {
    fun send(subscriptionId: Int, code: String, onResponse: (CharSequence) -> Unit, onFailure: (Int) -> Unit)
}

/** The final answer of a USSD request. [responseText] is held only in memory and handed to the caller; never stored or logged. */
data class UssdResult(val command: CommandResult, val responseText: CharSequence? = null)

/**
 * USSD through `TelephonyManager.sendUssdRequest` only. The original's fallback that drives the system dialog with
 * `uiautomator dump` and `input tap` (UssdRoute/UssdScreen/UssdDialer) is FORBIDDEN and not taken (comparison §3).
 *
 * A USSD code can buy a package or change carrier settings, so it is a separately consented capability (spec §16)
 * and journaled like any sensitive command: one operation id is sent at most once; no answer before the deadline is
 * OUTCOME_UNKNOWN (the carrier may have acted), never a resend. The answer text is not journaled, so a replay of the
 * same id returns the state without the text.
 */
class UssdExecutor(
    private val journal: OperationJournal,
    private val fingerprints: IntentFingerprinter,
    private val access: AccessStatus,
    private val sims: SimDirectory,
    private val transport: UssdTransport,
    private val scheduler: TelephonyScheduler,
    private val log: TelephonyLog,
    private val consentGiven: () -> Boolean,
    private val timeoutMillis: Long = 30_000,
) {
    private val timers = HashMap<OperationKey, Cancellable>()

    /** Runs [code] and reports the result once to [onResult] (at once for a refusal or replay). */
    @Synchronized
    fun execute(ctx: CommandContext, code: String, subscriptionId: Int?, onResult: (UssdResult) -> Unit) {
        val key = OperationKey(ctx.peerId, OperationKind.USSD, ctx.operationId)
        if (journal.unavailable) return onResult(UssdResult(CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)))
        try {
            when (val b = journal.begin(key, fingerprints.of("ussd", code, subscriptionId?.toString()))) {
                is OperationJournal.Begin.Existing -> return onResult(UssdResult(CommandResult.of(b.entry, replayed = true)))
                is OperationJournal.Begin.Mismatch ->
                    return onResult(UssdResult(CommandResult.refusedUnjournaled(key, Refusal.INTENT_MISMATCH)))
                is OperationJournal.Begin.New -> Unit
            }
            val refusal = when {
                !ctx.fresh -> Refusal.STALE_COMMAND
                !consentGiven() -> Refusal.CONSENT_REQUIRED
                !access.granted(TelephonyPermission.CALL_PHONE) -> Refusal.PERMISSION_MISSING
                !DialPolicy.isUssdCode(code) -> Refusal.NOT_A_SERVICE_CODE
                else -> null
            }
            if (refusal != null) return onResult(UssdResult(CommandResult.of(journal.refuse(key, refusal)!!)))
            val sub = when (val c = SimSelection.resolve(subscriptionId, sims.activeSubscriptionIds(), sims.defaultVoiceSubscriptionId())) {
                is SimChoice.Refuse -> return onResult(UssdResult(CommandResult.of(journal.refuse(key, c.refusal)!!)))
                is SimChoice.Use -> c.subscriptionId
            }
            journal.markSubmitting(key, timeoutMillis)
            var done = false
            fun finish(state: OperationState, text: CharSequence?, failure: Failure?, uncertain: UncertainReason?) {
                val e = synchronized(this) {
                    if (done) return
                    done = true
                    timers.remove(key)?.cancel()
                    journal.transition(key, state) { it.copy(failure = failure, uncertain = uncertain, deadlineElapsedMillis = null) }
                } ?: journal.get(key) ?: return
                log.event(TelEvent.USSD, LogField.id("op", key.operationId), LogField.enum("state", e.state))
                onResult(UssdResult(CommandResult.of(e), text))
            }
            try {
                transport.send(sub, code,
                    onResponse = { finish(OperationState.COMPLETED, it, null, null) },
                    onFailure = { f -> finish(OperationState.FAILED, null, Failure(FailurePhase.PLATFORM, f), null) })
            } catch (e: SecurityException) {
                return finish(OperationState.FAILED, null, Failure(FailurePhase.NOT_SUBMITTED), null)
            } catch (e: RuntimeException) {
                return finish(OperationState.OUTCOME_UNKNOWN, null, null, UncertainReason.PLATFORM_ERROR_DURING_SUBMIT)
            }
            synchronized(this) {
                if (!done) {
                    journal.transition(key, OperationState.SUBMITTED)
                    timers[key] = scheduler.schedule(timeoutMillis) {
                        finish(OperationState.OUTCOME_UNKNOWN, null, null, UncertainReason.NO_RESULT_BEFORE_DEADLINE)
                    }
                }
            }
        } catch (e: JournalWriteException) {
            onResult(UssdResult(CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)))
        }
    }
}

class AndroidUssdTransport(private val context: Context) : UssdTransport {
    @SuppressLint("MissingPermission") // CALL_PHONE is checked by the executor
    override fun send(subscriptionId: Int, code: String, onResponse: (CharSequence) -> Unit, onFailure: (Int) -> Unit) {
        val tm = (context.getSystemService(TelephonyManager::class.java) ?: throw IllegalStateException("no telephony"))
            .createForSubscriptionId(subscriptionId)
        tm.sendUssdRequest(code, object : TelephonyManager.UssdResponseCallback() {
            override fun onReceiveUssdResponse(telephonyManager: TelephonyManager, request: String, response: CharSequence) =
                onResponse(response)

            override fun onReceiveUssdResponseFailed(telephonyManager: TelephonyManager, request: String, failureCode: Int) =
                onFailure(failureCode)
        }, Handler(Looper.getMainLooper()))
    }
}
