package com.example.simcompanion.gateway.telephony

import android.telecom.Call
import android.telecom.DisconnectCause
import com.example.simcompanion.gateway.telephony.calls.CallCommand
import com.example.simcompanion.gateway.telephony.calls.CallCommandExecutor
import com.example.simcompanion.gateway.telephony.calls.CallPlacer
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.gateway.telephony.calls.CallTimeouts
import com.example.simcompanion.gateway.telephony.calls.EmergencyNumbers
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import com.example.simcompanion.gateway.telephony.journal.CommandContext
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationState
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Call commands with idempotency keys and observed outcomes (spec §13 "Calls", §16). */
class CallCommandsTest {
    private val clock = FakeClock()
    private val scheduler = ManualScheduler(clock)
    private val log = RecordingLog()
    private val store = MemoryJournalStore()
    private val access = FakeAccess()
    private val sims = FakeSims()
    private var ids = 0
    private val registry = CallRegistry({ "call-${++ids}" }, log).also { r -> r.liveCalls = { live.toList() } }
    private val live = ArrayList<FakeCall>()

    private val placed = ArrayList<Triple<String, Int, String>>()
    private var placeThrows: RuntimeException? = null
    /** What Telecom does after placeCall: by default nothing (the test adds the call). */
    private var onPlace: (String, Int, String) -> Unit = { _, _, _ -> }
    private val placer = CallPlacer { n, s, op ->
        placeThrows?.let { throw it }
        placed += Triple(n, s, op)
        onPlace(n, s, op)
    }
    private var emergency = EmergencyNumbers { it == "112" || it == "911" }

    private fun executor(recover: Boolean = false): CallCommandExecutor {
        val j = OperationJournal(store, clock, log)
        if (recover) j.recover()
        return CallCommandExecutor(registry, j, fingerprinter(), access, sims, placer, { emergency.isEmergency(it) },
            scheduler, clock, log, CallTimeouts(actionMillis = 10_000, placeMillis = 15_000, dtmfToneMillis = 250))
    }

    private fun ctx(id: String) = CommandContext(Synthetic.PEER, id)

    private fun ringing(): Pair<FakeCall, String> {
        val c = FakeCall(Call.STATE_RINGING, Call.Details.DIRECTION_INCOMING)
        live += c
        return c to registry.onAdded(c).callId
    }

    private fun FakeCall.becomes(state: Int, cause: Int? = null) {
        this.state = state
        this.disconnectCode = cause
        registry.onChanged(this)
    }

    @Test fun answerCompletesWhenTheCallIsObservedActive() {
        val ex = executor()
        val (c, id) = ringing()
        val r = ex.execute(ctx("a1"), CallCommand.Answer(id))
        assertEquals(OperationState.SUBMITTED, r.state)
        assertEquals(listOf("answer"), c.actions)
        c.becomes(Call.STATE_ACTIVE)
        val again = ex.execute(ctx("a1"), CallCommand.Answer(id))
        assertEquals(OperationState.COMPLETED, again.state)
        assertTrue(again.replayed)
        assertEquals("answered once", listOf("answer"), c.actions)
    }

    @Test fun callerHangsUpDuringAnswer() {
        val ex = executor()
        val (c, id) = ringing()
        ex.execute(ctx("a1"), CallCommand.Answer(id))
        c.becomes(Call.STATE_DISCONNECTED, DisconnectCause.MISSED)
        registry.onRemoved(c)
        val r = ex.execute(ctx("a1"), CallCommand.Answer(id))
        assertEquals(OperationState.FAILED, r.state)
        assertEquals(FailurePhase.PLATFORM, r.failure!!.phase)
    }

    @Test fun noObservedChangeBeforeTheDeadlineIsUnknown() {
        val ex = executor()
        val (_, id) = ringing()
        ex.execute(ctx("h"), CallCommand.Answer(id))
        scheduler.advance(10_000)
        val r = ex.execute(ctx("h"), CallCommand.Answer(id))
        assertEquals(OperationState.OUTCOME_UNKNOWN, r.state)
        assertEquals(UncertainReason.NO_RESULT_BEFORE_DEADLINE, r.uncertain)
    }

    @Test fun aLateCommandForAnEndedCallNeverTouchesTheNextCall() {
        val ex = executor()
        val (first, firstId) = ringing()
        first.becomes(Call.STATE_DISCONNECTED, DisconnectCause.MISSED)
        registry.onRemoved(first); live.remove(first)
        val (second, _) = ringing()
        val r = ex.execute(ctx("late"), CallCommand.Reject(firstId))
        assertEquals(Refusal.CALL_ENDED, r.refusal)
        assertTrue(second.actions.isEmpty())
        assertEquals("an id this process never issued is unknown, not 'the only call'", Refusal.UNKNOWN_CALL,
            ex.execute(ctx("x"), CallCommand.End("from-an-old-process")).refusal)
        assertTrue(second.actions.isEmpty())
    }

    @Test fun onlyActionsTheCallOffersAreExecuted() {
        val ex = executor()
        val (c, id) = ringing()
        assertEquals(Refusal.ACTION_NOT_SUPPORTED, ex.execute(ctx("1"), CallCommand.Hold(id)).refusal)
        assertEquals(Refusal.ACTION_NOT_SUPPORTED, ex.execute(ctx("2"), CallCommand.Dtmf(id, '5')).refusal)
        c.becomes(Call.STATE_ACTIVE)
        c.canHold = false
        registry.onChanged(c)
        assertEquals(Refusal.ACTION_NOT_SUPPORTED, ex.execute(ctx("3"), CallCommand.Hold(id)).refusal)
        assertEquals(Refusal.INVALID_ARGUMENT, ex.execute(ctx("4"), CallCommand.Dtmf(id, 'A')).refusal)
        assertTrue(c.actions.isEmpty())
    }

    @Test fun holdAndUnholdFollowTheObservedState() {
        val ex = executor()
        val (c, id) = ringing()
        c.becomes(Call.STATE_ACTIVE)
        ex.execute(ctx("h"), CallCommand.Hold(id))
        c.becomes(Call.STATE_HOLDING)
        assertEquals(OperationState.COMPLETED, ex.execute(ctx("h"), CallCommand.Hold(id)).state)
        ex.execute(ctx("u"), CallCommand.Unhold(id))
        c.becomes(Call.STATE_ACTIVE)
        assertEquals(OperationState.COMPLETED, ex.execute(ctx("u"), CallCommand.Unhold(id)).state)
    }

    @Test fun endOnARingingCallRejectsIt() {
        val ex = executor()
        val (c, id) = ringing()
        ex.execute(ctx("e"), CallCommand.End(id))
        assertEquals(listOf("reject"), c.actions)
        c.becomes(Call.STATE_DISCONNECTED, DisconnectCause.REJECTED)
        assertEquals(OperationState.COMPLETED, ex.execute(ctx("e"), CallCommand.End(id)).state)
    }

    @Test fun dtmfPlaysOneBoundedToneAndStopsWithTheCall() {
        val ex = executor()
        val (c, id) = ringing()
        c.becomes(Call.STATE_ACTIVE)
        assertEquals(OperationState.COMPLETED, ex.execute(ctx("d1"), CallCommand.Dtmf(id, '7')).state)
        scheduler.advance(250)
        assertEquals(listOf("dtmf-start", "dtmf-stop"), c.actions)
        ex.execute(ctx("d2"), CallCommand.Dtmf(id, '#'))
        c.becomes(Call.STATE_DISCONNECTED, DisconnectCause.REMOTE)
        scheduler.advance(250)
        assertEquals("the tone's stop is cancelled with the call", listOf("dtmf-start", "dtmf-stop", "dtmf-start"), c.actions)
        assertFalse("digits are never logged", log.lines.any { it.contains("'7'") || it.contains("=7 ") || it.endsWith("=7") || it.contains("#") })
    }

    @Test fun withoutTheDialerRoleNothingIsExecuted() {
        access.roles -= TelephonyRole.DIALER
        val ex = executor()
        val (c, id) = ringing()
        assertEquals(Refusal.ROLE_NOT_HELD, ex.execute(ctx("r"), CallCommand.Answer(id)).refusal)
        assertTrue(c.actions.isEmpty())
    }

    @Test fun placeCompletesWhenTheCallAppearsWithItsOperationId() {
        onPlace = { n, s, op ->
            val c = FakeCall(Call.STATE_DIALING, Call.Details.DIRECTION_OUTGOING, number = n, subscriptionId = s,
                operationIdExtra = op)
            live += c
            registry.onAdded(c)
        }
        val ex = executor()
        val r = ex.execute(ctx("p1"), CallCommand.Place("+1 000 000 0001", null))
        assertEquals(OperationState.COMPLETED, r.state)
        assertEquals("call-1", r.callId)
        assertEquals(Triple(Synthetic.NUMBER_A, Synthetic.SUB_A, "p1"), placed.single())
        assertEquals("p1", registry.snapshot("call-1")!!.originatingOperationId)
    }

    @Test fun placeCorrelatesTheOnlyPendingDialWhenTelecomDropsTheExtra() {
        val ex = executor()
        assertEquals(OperationState.SUBMITTED, ex.execute(ctx("p1"), CallCommand.Place(Synthetic.NUMBER_A, null)).state)
        val c = FakeCall(Call.STATE_CONNECTING, Call.Details.DIRECTION_OUTGOING)
        live += c
        registry.onAdded(c)
        val r = ex.execute(ctx("p1"), CallCommand.Place(Synthetic.NUMBER_A, null))
        assertEquals(OperationState.COMPLETED, r.state)
        assertEquals("p1", registry.snapshot(r.callId!!)!!.originatingOperationId)
        assertEquals("the republished record has a newer revision", 2L, registry.snapshot(r.callId!!)!!.revision)
    }

    @Test fun aDialIsNeverRepeatedAfterACrashOrOnRetry() {
        executor().execute(ctx("p1"), CallCommand.Place(Synthetic.NUMBER_A, null))
        store.text = store.text!!.replace("\tSUBMITTED\t", "\tSUBMITTING\t") // the crash came before SUBMITTED
        val r = executor(recover = true).execute(ctx("p1"), CallCommand.Place(Synthetic.NUMBER_A, null))
        assertEquals(OperationState.OUTCOME_UNKNOWN, r.state)
        assertEquals(UncertainReason.INTERRUPTED_DURING_SUBMIT, r.uncertain)
        assertEquals(1, placed.size)
        assertEquals(Refusal.INTENT_MISMATCH, executor().execute(ctx("p1"), CallCommand.Place(Synthetic.NUMBER_B, null)).refusal)
        assertEquals(1, placed.size)
    }

    @Test fun placeTimesOutUnknownWhenNoCallAppears() {
        val ex = executor()
        ex.execute(ctx("p"), CallCommand.Place(Synthetic.NUMBER_A, null))
        scheduler.advance(15_000)
        assertEquals(OperationState.OUTCOME_UNKNOWN, ex.execute(ctx("p"), CallCommand.Place(Synthetic.NUMBER_A, null)).state)
    }

    @Test fun emergencyNumbersAndServiceCodesNeverReachTheRemoteDial() {
        val ex = executor()
        assertEquals(Refusal.EMERGENCY_NUMBER, ex.execute(ctx("e1"), CallCommand.Place("112", null)).refusal)
        assertEquals(Refusal.EMERGENCY_NUMBER, ex.execute(ctx("e2"), CallCommand.Place("9 1 1", null)).refusal)
        assertEquals(Refusal.SERVICE_CODE, ex.execute(ctx("s1"), CallCommand.Place("*123#", null)).refusal)
        assertEquals(Refusal.SERVICE_CODE, ex.execute(ctx("s2"), CallCommand.Place("**21*+10000000001#", null)).refusal)
        assertEquals(Refusal.SERVICE_CODE, ex.execute(ctx("s3"), CallCommand.Place("#31#10000000001", null)).refusal)
        emergency = EmergencyNumbers { throw IllegalStateException("radio off") }
        assertEquals("fail closed", Refusal.EMERGENCY_CHECK_UNAVAILABLE,
            ex.execute(ctx("e3"), CallCommand.Place(Synthetic.NUMBER_A, null)).refusal)
        assertEquals(Refusal.INVALID_ARGUMENT, ex.execute(ctx("i"), CallCommand.Place("call me", null)).refusal)
        assertTrue(placed.isEmpty())
    }

    @Test fun pausesAfterTheNumberAreAllowed() {
        val ex = executor()
        assertEquals(OperationState.SUBMITTED, ex.execute(ctx("v"), CallCommand.Place("+10000000001,,1#", null)).state)
        assertEquals("+10000000001,,1#", placed.single().first)
    }

    @Test fun placeChecksPermissionSimAndPlatformRefusal() {
        access.permissions -= TelephonyPermission.CALL_PHONE
        assertEquals(Refusal.PERMISSION_MISSING, executor().execute(ctx("1"), CallCommand.Place(Synthetic.NUMBER_A, null)).refusal)
        access.permissions += TelephonyPermission.CALL_PHONE
        sims.active = listOf(Synthetic.SUB_A, Synthetic.SUB_B); sims.voice = null
        assertEquals(Refusal.SIM_REQUIRED, executor().execute(ctx("2"), CallCommand.Place(Synthetic.NUMBER_A, null)).refusal)
        assertEquals(Refusal.SIM_UNAVAILABLE, executor().execute(ctx("3"), CallCommand.Place(Synthetic.NUMBER_A, 77)).refusal)
        placeThrows = SecurityException("denied")
        executor().execute(ctx("4"), CallCommand.Place(Synthetic.NUMBER_A, Synthetic.SUB_B)).let {
            assertEquals(OperationState.FAILED, it.state)
            assertEquals(FailurePhase.NOT_SUBMITTED, it.failure!!.phase)
        }
        placeThrows = IllegalStateException("telecom busy")
        assertEquals(OperationState.OUTCOME_UNKNOWN, executor().execute(ctx("5"), CallCommand.Place(Synthetic.NUMBER_A, Synthetic.SUB_B)).state)
    }

    @Test fun staleCommandsAreRefused() {
        val (_, id) = ringing()
        assertEquals(Refusal.STALE_COMMAND, executor().execute(CommandContext(Synthetic.PEER, "s", fresh = false), CallCommand.Answer(id)).refusal)
    }

    @Test fun localActionsUseTheSameChecksWithoutTheJournal() {
        val ex = executor()
        val (c, id) = ringing()
        assertNull(ex.local(CallCommand.Answer(id)))
        assertEquals(Refusal.UNKNOWN_CALL, ex.local(CallCommand.End("nope")))
        assertEquals(Refusal.INVALID_ARGUMENT, ex.local(CallCommand.Place(Synthetic.NUMBER_A, null)))
        assertEquals(listOf("answer"), c.actions)
        assertTrue(store.text == null || !store.text!!.contains("CALL_ANSWER"))
    }

    @Test fun replayAcrossSessionsReturnsTheSameResult() {
        val (c, id) = ringing()
        executor().execute(ctx("a"), CallCommand.Answer(id))
        c.becomes(Call.STATE_ACTIVE)
        val first = executor().execute(ctx("a"), CallCommand.Answer(id))
        assertEquals(CallState.ACTIVE, registry.snapshot(id)!!.state)
        assertTrue(first.replayed)
        assertEquals(1, c.actions.size)
    }

    @Test fun logsCarryNoNumber() {
        onPlace = { n, s, op ->
            live += FakeCall(Call.STATE_DIALING, Call.Details.DIRECTION_OUTGOING, number = n, subscriptionId = s,
                operationIdExtra = op).also { registry.onAdded(it) }
        }
        executor().execute(ctx("p"), CallCommand.Place(Synthetic.NUMBER_B, null))
        ringing()
        assertFalse(log.all.contains("0000000"))
        assertFalse(store.text!!.contains("0000000"))
    }
}
