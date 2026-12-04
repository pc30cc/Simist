// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
package com.example.simcompanion.gateway.telephony.calls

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
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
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

/** A call command from the companion. Actions name a call by its opaque id, never by its number (spec §13). */
sealed interface CallCommand {
    data class Answer(val callId: String) : CallCommand
    data class Reject(val callId: String) : CallCommand
    data class End(val callId: String) : CallCommand
    data class Hold(val callId: String) : CallCommand
    data class Unhold(val callId: String) : CallCommand
    /** One keypad digit (0–9, *, #). The digit is never logged or stored (spec §16, §23). */
    data class Dtmf(val callId: String, val digit: Char) : CallCommand
    /** Place a carrier call. [subscriptionId] null: the default voice SIM or the only one. */
    data class Place(val number: String, val subscriptionId: Int?) : CallCommand
}

/** `TelecomManager.placeCall` for one SIM; throws as the platform does. */
fun interface CallPlacer {
    fun placeCall(number: String, subscriptionId: Int, operationId: String)
}

data class CallTimeouts(
    /** How long an answer/reject/end/hold/unhold may take to show in the call's observed state. */
    val actionMillis: Long = 10_000,
    /** How long a placed call may take to appear in Telecom. */
    val placeMillis: Long = 15_000,
    /** How long one DTMF tone plays (spec §16 "DTMF ends on release, cancel, timeout, call end"). */
    val dtmfToneMillis: Long = 250,
)

/**
 * Executes call commands with idempotency keys (spec §13): each operation id runs at most once; the outcome is what
 * Telecom then reports for the call (COMPLETED), a definite failure, or OUTCOME_UNKNOWN when nothing was observed
 * before the deadline. A dial is never repeated automatically, also not after a restart.
 */
class CallCommandExecutor(
    private val registry: CallRegistry,
    private val journal: OperationJournal,
    private val fingerprints: IntentFingerprinter,
    private val access: AccessStatus,
    private val sims: SimDirectory,
    private val placer: CallPlacer,
    private val emergency: EmergencyNumbers,
    private val scheduler: TelephonyScheduler,
    private val clock: TelephonyClock,
    private val log: TelephonyLog,
    private val timeouts: CallTimeouts = CallTimeouts(),
) {
    private data class Expectation(val key: OperationKey, val callId: String?, val target: Set<CallState>)

    private val pending = LinkedHashMap<OperationKey, Expectation>()
    private val timers = HashMap<OperationKey, Cancellable>()
    private val tones = HashMap<String, Cancellable>()

    init {
        registry.addObserver(CallObserver { onCall(it) })
    }

    /**
     * Re-arms deadlines for SUBMITTED call operations a previous process left (same boot, see [OperationJournal.recover]).
     * Their calls had other ids in that process, so they can only expire to OUTCOME_UNKNOWN; nothing is redone.
     */
    fun resume() {
        val now = clock.elapsedMillis()
        for (e in journal.all()) {
            if (e.state != OperationState.SUBMITTED || e.key.kind == OperationKind.SMS_SEND || e.key.kind == OperationKind.USSD) continue
            val left = ((e.deadlineElapsedMillis ?: now) - now).coerceAtLeast(0)
            arm(e.key, left)
        }
    }

    @Synchronized
    fun execute(ctx: CommandContext, cmd: CallCommand): CommandResult {
        val key = OperationKey(ctx.peerId, kindOf(cmd), ctx.operationId)
        if (journal.unavailable) return CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)
        return try {
            when (val b = journal.begin(key, fingerprint(cmd))) {
                is OperationJournal.Begin.Existing -> CommandResult.of(b.entry, replayed = true)
                is OperationJournal.Begin.Mismatch -> CommandResult.refusedUnjournaled(key, Refusal.INTENT_MISMATCH)
                is OperationJournal.Begin.New -> run(ctx, key, cmd)
            }
        } catch (e: JournalWriteException) {
            CommandResult.refusedUnjournaled(key, Refusal.JOURNAL_UNAVAILABLE)
        }.also {
            log.event(TelEvent.CALL_COMMAND, LogField.id("op", ctx.operationId), LogField.enum("kind", key.kind),
                LogField.enum("state", it.state), LogField.enum("refusal", it.refusal), LogField.flag("replayed", it.replayed))
        }
    }

    /**
     * An action from the phone's own screen or call notification: a person's direct intent on the gateway, so no
     * journal; the same checks. Returns the refusal, or null when submitted.
     */
    @Synchronized
    fun local(cmd: CallCommand): Refusal? {
        if (cmd is CallCommand.Place) return Refusal.INVALID_ARGUMENT // the dial pad places calls itself
        val (call, refusal) = checkAction(cmd)
        if (refusal != null) return refusal
        return try {
            perform(call!!, cmd)
            null
        } catch (e: RuntimeException) {
            Refusal.TELEPHONY_UNAVAILABLE
        }
    }

    private fun run(ctx: CommandContext, key: OperationKey, cmd: CallCommand): CommandResult {
        if (!ctx.fresh) return refuse(key, Refusal.STALE_COMMAND)
        if (cmd is CallCommand.Place) return place(key, cmd)
        val (call, refusal) = checkAction(cmd)
        if (refusal != null) return refuse(key, refusal)
        val callId = callIdOf(cmd)!!
        val isDtmf = cmd is CallCommand.Dtmf
        journal.markSubmitting(key, if (isDtmf) null else timeouts.actionMillis) { it.copy(callId = callId) }
        try {
            perform(call!!, cmd)
        } catch (e: RuntimeException) {
            return result(journal.transition(key, OperationState.OUTCOME_UNKNOWN) {
                it.copy(uncertain = UncertainReason.PLATFORM_ERROR_DURING_SUBMIT, deadlineElapsedMillis = null)
            }, key)
        }
        // DTMF has no observable confirmation: COMPLETED means Telecom took the tone request.
        if (isDtmf) return result(journal.transition(key, OperationState.COMPLETED), key)
        val target = when (cmd) {
            is CallCommand.Answer, is CallCommand.Unhold -> setOf(CallState.ACTIVE)
            is CallCommand.Hold -> setOf(CallState.HELD)
            else -> setOf(CallState.ENDED, CallState.FAILED)
        }
        journal.transition(key, OperationState.SUBMITTED)
        pending[key] = Expectation(key, callId, target)
        arm(key, timeouts.actionMillis)
        // The state may already have changed synchronously (fakes, or a very fast Telecom).
        registry.snapshot(callId)?.let { settle(it) }
        return result(journal.get(key), key)
    }

    private fun place(key: OperationKey, cmd: CallCommand.Place): CommandResult {
        if (!access.granted(TelephonyPermission.CALL_PHONE)) return refuse(key, Refusal.PERMISSION_MISSING)
        val number = DialPolicy.clean(cmd.number) ?: return refuse(key, Refusal.INVALID_ARGUMENT)
        if (DialPolicy.isServiceCode(number)) return refuse(key, Refusal.SERVICE_CODE)
        val isEmergency = try {
            emergency.isEmergency(number.substringBefore(',').substringBefore(';'))
        } catch (e: RuntimeException) {
            return refuse(key, Refusal.EMERGENCY_CHECK_UNAVAILABLE)
        }
        if (isEmergency) return refuse(key, Refusal.EMERGENCY_NUMBER)
        val sub = when (val c = SimSelection.resolve(cmd.subscriptionId, sims.activeSubscriptionIds(), sims.defaultVoiceSubscriptionId())) {
            is SimChoice.Refuse -> return refuse(key, c.refusal)
            is SimChoice.Use -> c.subscriptionId
        }
        journal.markSubmitting(key, timeouts.placeMillis)
        try {
            placer.placeCall(number, sub, key.operationId)
        } catch (e: SecurityException) {
            return result(journal.transition(key, OperationState.FAILED) {
                it.copy(failure = Failure(FailurePhase.NOT_SUBMITTED), deadlineElapsedMillis = null)
            }, key)
        } catch (e: IllegalArgumentException) {
            return result(journal.transition(key, OperationState.FAILED) {
                it.copy(failure = Failure(FailurePhase.NOT_SUBMITTED), deadlineElapsedMillis = null)
            }, key)
        } catch (e: RuntimeException) {
            return result(journal.transition(key, OperationState.OUTCOME_UNKNOWN) {
                it.copy(uncertain = UncertainReason.PLATFORM_ERROR_DURING_SUBMIT, deadlineElapsedMillis = null)
            }, key)
        }
        journal.transition(key, OperationState.SUBMITTED)
        pending[key] = Expectation(key, null, setOf(CallState.DIALING, CallState.CONNECTING, CallState.ACTIVE))
        arm(key, timeouts.placeMillis)
        // The call may have been added synchronously.
        registry.list().filter { it.originatingOperationId == key.operationId }.forEach { settle(it) }
        return result(journal.get(key), key)
    }

    private fun checkAction(cmd: CallCommand): Pair<PlatformCall?, Refusal?> {
        if (!access.holds(TelephonyRole.DIALER)) return null to Refusal.ROLE_NOT_HELD
        val callId = callIdOf(cmd)!!
        if (registry.isEnded(callId)) return null to Refusal.CALL_ENDED
        val call = registry.call(callId) ?: return null to Refusal.UNKNOWN_CALL
        val snap = registry.onChanged(call) ?: registry.snapshot(callId) ?: return null to Refusal.UNKNOWN_CALL
        if (snap.state.ended) return null to Refusal.CALL_ENDED
        if (cmd is CallCommand.Dtmf && cmd.digit !in "0123456789*#") return null to Refusal.INVALID_ARGUMENT
        if (actionOf(cmd) !in snap.supportedActions) return null to Refusal.ACTION_NOT_SUPPORTED
        return call to null
    }

    private fun perform(call: PlatformCall, cmd: CallCommand) {
        when (cmd) {
            is CallCommand.Answer -> call.answer()
            is CallCommand.Reject -> call.reject()
            // A call still ringing is rejected: disconnect only silences it on some builds (kept from the original).
            is CallCommand.End -> if (call.platformState == android.telecom.Call.STATE_RINGING) call.reject() else call.disconnect()
            is CallCommand.Hold -> call.hold()
            is CallCommand.Unhold -> call.unhold()
            is CallCommand.Dtmf -> {
                tones.remove(cmd.callId)?.cancel()
                call.playDtmf(cmd.digit)
                tones[cmd.callId] = scheduler.schedule(timeouts.dtmfToneMillis) {
                    synchronized(this) { tones.remove(cmd.callId) }
                    runCatching { call.stopDtmf() }
                }
            }
            is CallCommand.Place -> error("not an action")
        }
    }

    @Synchronized
    private fun onCall(snap: CallSnapshot) {
        if (snap.state.ended) tones.remove(snap.callId)?.cancel() // a tone stops with its call
        settle(snap)
    }

    private fun settle(snap: CallSnapshot) {
        for (exp in pending.values.toList()) {
            val matches = if (exp.key.kind == OperationKind.CALL_PLACE) {
                snap.direction == CallDirection.OUTGOING && correlate(exp, snap)
            } else exp.callId == snap.callId
            if (!matches) continue
            when {
                snap.state in exp.target -> finish(exp.key, OperationState.COMPLETED, snap.callId, null)
                snap.state.ended -> finish(exp.key, OperationState.FAILED, snap.callId, Failure(FailurePhase.PLATFORM))
            }
        }
    }

    /** A placed call carries its operation id in its extras; if Telecom dropped them, the only pending dial takes it. */
    private fun correlate(exp: Expectation, snap: CallSnapshot): Boolean {
        if (snap.originatingOperationId == exp.key.operationId) return true
        if (snap.originatingOperationId != null || snap.revision != 1L) return false
        val dials = pending.values.count { it.key.kind == OperationKind.CALL_PLACE }
        if (dials != 1) return false
        registry.attachOrigin(snap.callId, exp.key.operationId)
        return true
    }

    private fun finish(key: OperationKey, state: OperationState, callId: String, failure: Failure?) {
        pending.remove(key)
        timers.remove(key)?.cancel()
        journal.transition(key, state) { it.copy(callId = callId, failure = failure, deadlineElapsedMillis = null) }
    }

    private fun arm(key: OperationKey, delay: Long) {
        timers.remove(key)?.cancel()
        timers[key] = scheduler.schedule(delay) {
            synchronized(this) {
                timers.remove(key)
                pending.remove(key)
                journal.expireDeadlines()
            }
        }
    }

    private fun refuse(key: OperationKey, r: Refusal): CommandResult = result(journal.refuse(key, r), key)

    private fun result(entry: com.example.simcompanion.gateway.telephony.journal.JournalEntry?, key: OperationKey) =
        entry?.let { CommandResult.of(it) } ?: CommandResult.of(journal.get(key)!!)

    private fun fingerprint(cmd: CallCommand): String = when (cmd) {
        is CallCommand.Place -> fingerprints.of("place", cmd.number, cmd.subscriptionId?.toString())
        is CallCommand.Dtmf -> fingerprints.of("dtmf", cmd.callId, cmd.digit.toString())
        else -> fingerprints.of(kindOf(cmd).name, callIdOf(cmd))
    }

    companion object {
        fun kindOf(cmd: CallCommand): OperationKind = when (cmd) {
            is CallCommand.Answer -> OperationKind.CALL_ANSWER
            is CallCommand.Reject -> OperationKind.CALL_REJECT
            is CallCommand.End -> OperationKind.CALL_END
            is CallCommand.Hold -> OperationKind.CALL_HOLD
            is CallCommand.Unhold -> OperationKind.CALL_UNHOLD
            is CallCommand.Dtmf -> OperationKind.CALL_DTMF
            is CallCommand.Place -> OperationKind.CALL_PLACE
        }

        fun actionOf(cmd: CallCommand): CallAction? = when (cmd) {
            is CallCommand.Answer -> CallAction.ANSWER
            is CallCommand.Reject -> CallAction.REJECT
            is CallCommand.End -> CallAction.END
            is CallCommand.Hold -> CallAction.HOLD
            is CallCommand.Unhold -> CallAction.UNHOLD
            is CallCommand.Dtmf -> CallAction.DTMF
            is CallCommand.Place -> null
        }

        fun callIdOf(cmd: CallCommand): String? = when (cmd) {
            is CallCommand.Answer -> cmd.callId
            is CallCommand.Reject -> cmd.callId
            is CallCommand.End -> cmd.callId
            is CallCommand.Hold -> cmd.callId
            is CallCommand.Unhold -> cmd.callId
            is CallCommand.Dtmf -> cmd.callId
            is CallCommand.Place -> null
        }
    }
}
