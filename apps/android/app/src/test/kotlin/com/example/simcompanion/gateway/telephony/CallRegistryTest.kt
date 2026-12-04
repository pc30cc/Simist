// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/test/java/app/twotell/telecom/CallTableTest.kt,
// android/app/src/test/java/app/twotell/telecom/CallToneTest.kt and android/app/src/test/java/app/twotell/telecom/MissedCallsTest.kt
package com.example.simcompanion.gateway.telephony

import android.media.ToneGenerator
import android.telecom.Call
import android.telecom.DisconnectCause
import com.example.simcompanion.gateway.telephony.calls.CallAction
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.gateway.telephony.calls.CallStates
import com.example.simcompanion.gateway.telephony.calls.CallTable
import com.example.simcompanion.gateway.telephony.calls.CallTone
import com.example.simcompanion.gateway.telephony.calls.EndCause
import com.example.simcompanion.gateway.telephony.calls.EndTone
import com.example.simcompanion.gateway.telephony.calls.MissedCall
import com.example.simcompanion.gateway.telephony.calls.MissedCallTracker
import com.example.simcompanion.gateway.telephony.calls.MissedCalls
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CallTableTest {
    private var n = 0
    private val table = CallTable<String> { "id${++n}" }

    @Test fun aLookupNeverAddsACall() {
        val id = table.register("call")
        assertEquals(id, table.register("call"))
        table.remove("call")
        assertNull(table.idOf("call"))
        assertTrue(table.values().isEmpty())
    }

    @Test fun callsAndroidNoLongerHasArePruned() {
        val a = table.register("a"); table.register("b")
        assertEquals(listOf("b" to "id2"), table.pruneTo(listOf("a")))
        assertEquals(listOf("a"), table.values())
        assertEquals("a", table[a])
        assertEquals("no in-call service: Android has no calls", 1, table.pruneTo(emptyList()).size)
        assertTrue(table.values().isEmpty())
    }
}

class CallRegistryTest {
    private val log = RecordingLog()
    private var ids = 0
    private val live = ArrayList<FakeCall>()
    private val registry = CallRegistry({ "c${++ids}" }, log, endedMemory = 2).also { it.liveCalls = { live.toList() } }
    private val seen = ArrayList<CallSnapshot>()

    init { registry.addObserver { seen += it } }

    private fun add(state: Int = Call.STATE_RINGING, dir: Int = Call.Details.DIRECTION_INCOMING) =
        FakeCall(state, dir).also { live += it; registry.onAdded(it) }

    @Test fun revisionsGrowOnlyOnRealChanges() {
        val c = add()
        registry.onChanged(c) // nothing changed
        c.state = Call.STATE_ACTIVE
        registry.onChanged(c)
        assertEquals(listOf(1L, 2L), seen.map { it.revision })
        assertEquals(listOf(CallState.RINGING_IN, CallState.ACTIVE), seen.map { it.state })
    }

    @Test fun aLateCallbackForARemovedCallIsIgnored() {
        val c = add()
        c.state = Call.STATE_DISCONNECTED; c.disconnectCode = DisconnectCause.REMOTE
        registry.onRemoved(c)
        val before = seen.size
        c.state = Call.STATE_ACTIVE
        assertNull(registry.onChanged(c))
        assertEquals(before, seen.size)
        assertTrue(registry.isEnded("c1"))
        assertTrue(registry.list().isEmpty())
    }

    @Test fun aRemovedCallEndsEvenWithoutADisconnectState() {
        val c = add(Call.STATE_ACTIVE)
        val s = registry.onRemoved(c)!!
        assertEquals(CallState.ENDED, s.state)
        assertTrue(s.supportedActions.isEmpty())
    }

    @Test fun aCallAndroidNoLongerListsIsPruned() {
        val c = add(Call.STATE_ACTIVE)
        live.remove(c)
        assertTrue(registry.list().isEmpty())
        assertEquals(CallState.ENDED, seen.last().state)
        assertTrue(log.all.contains("CALL_PRUNED"))
    }

    @Test fun withoutAnInCallServiceThereAreNoCalls() {
        add(Call.STATE_ACTIVE)
        registry.liveCalls = null
        assertFalse(registry.serviceBound)
        assertTrue(registry.list().isEmpty())
    }

    @Test fun endedCallsAreRememberedBoundedly() {
        repeat(3) { val c = add(); registry.onRemoved(c) }
        assertFalse(registry.isEnded("c1"))
        assertTrue(registry.isEnded("c2"))
        assertTrue(registry.isEnded("c3"))
    }

    @Test fun snapshotCarriesEndCauseToneAndMappedFields() {
        val c = add(Call.STATE_DIALING, Call.Details.DIRECTION_OUTGOING)
        c.state = Call.STATE_DISCONNECTED; c.disconnectCode = DisconnectCause.BUSY; c.disconnectTone = ToneGenerator.TONE_SUP_BUSY
        val s = registry.onChanged(c)!!
        assertEquals(CallDirection.OUTGOING, s.direction)
        assertEquals(EndCause.BUSY, s.endCause)
        assertEquals(EndTone.BUSY, s.endTone)
        assertEquals(Synthetic.SUB_A, s.subscriptionId)
        c.disconnectCode = DisconnectCause.ERROR
        assertEquals(CallState.FAILED, registry.onChanged(c)!!.state)
    }

    @Test fun logsHoldIdsNotNumbers() {
        add()
        assertFalse(log.all.contains("0000000"))
    }
}

class CallStatesTest {
    @Test fun platformStatesMapToTheModel() {
        assertEquals(CallState.RINGING_IN, CallStates.of(Call.STATE_RINGING, null))
        assertEquals(CallState.RINGING_IN, CallStates.of(Call.STATE_SIMULATED_RINGING, null))
        assertEquals(CallState.DIALING, CallStates.of(Call.STATE_DIALING, null))
        assertEquals(CallState.CONNECTING, CallStates.of(Call.STATE_SELECT_PHONE_ACCOUNT, null))
        assertEquals(CallState.CONNECTING, CallStates.of(Call.STATE_NEW, null))
        assertEquals(CallState.ACTIVE, CallStates.of(Call.STATE_ACTIVE, null))
        assertEquals(CallState.HELD, CallStates.of(Call.STATE_HOLDING, null))
        assertEquals(CallState.ENDING, CallStates.of(Call.STATE_DISCONNECTING, null))
        assertEquals(CallState.ENDED, CallStates.of(Call.STATE_DISCONNECTED, DisconnectCause.LOCAL))
        assertEquals(CallState.FAILED, CallStates.of(Call.STATE_DISCONNECTED, DisconnectCause.ERROR))
        assertEquals(CallState.STATE_UNKNOWN, CallStates.of(99, null))
    }

    @Test fun actionsFollowStateAndCapability() {
        assertEquals(setOf(CallAction.ANSWER, CallAction.REJECT, CallAction.END), CallStates.actions(CallState.RINGING_IN, true))
        assertEquals(setOf(CallAction.END, CallAction.DTMF, CallAction.HOLD), CallStates.actions(CallState.ACTIVE, true))
        assertEquals(setOf(CallAction.END, CallAction.DTMF), CallStates.actions(CallState.ACTIVE, false))
        assertEquals(setOf(CallAction.END, CallAction.UNHOLD), CallStates.actions(CallState.HELD, true))
        assertTrue(CallStates.actions(CallState.ENDED, true).isEmpty())
    }

    @Test fun disconnectCodes() {
        assertNull(CallStates.endCause(null))
        assertEquals(EndCause.MISSED, CallStates.endCause(DisconnectCause.MISSED))
        assertEquals(EndCause.ANSWERED_ELSEWHERE, CallStates.endCause(DisconnectCause.ANSWERED_ELSEWHERE))
        assertEquals(EndCause.OTHER, CallStates.endCause(1234))
    }
}

/** The end tone of a call: a busy or failed call used to vanish from the iPhone without a sound (original, 2026-11-28). */
class CallToneTest {
    @Test fun busyFailedAndEndedTonesMap() {
        assertEquals(EndTone.BUSY, CallTone.of(17))                 // TONE_SUP_BUSY, as Telephony gives for DisconnectCause.BUSY
        assertEquals(EndTone.BUSY, CallTone.of(ToneGenerator.TONE_CDMA_NETWORK_BUSY))
        assertEquals(EndTone.CONGESTION, CallTone.of(18))           // TONE_SUP_CONGESTION
        assertEquals(EndTone.CONGESTION, CallTone.of(21))           // TONE_SUP_ERROR (unobtainable / invalid number)
        assertEquals(EndTone.CONGESTION, CallTone.of(ToneGenerator.TONE_CDMA_REORDER))
        assertEquals(EndTone.ENDED, CallTone.of(27))                // TONE_PROP_PROMPT
        assertEquals(EndTone.ENDED, CallTone.of(ToneGenerator.TONE_CDMA_CALLDROP_LITE))
        assertNull("no tone", CallTone.of(CallTone.NONE))
        assertNull("a DTMF digit is no end tone", CallTone.of(ToneGenerator.TONE_DTMF_5))
    }
}

class MissedCallsTest {
    @Test fun noneLeftTakesTheNotificationBack() {
        assertNull(MissedCalls.plan(0, null, false))
    }

    @Test fun oneCallFromANumberCanBeCalledBack() {
        val p = MissedCalls.plan(1, Synthetic.NUMBER_A, true)!!
        assertEquals(Synthetic.NUMBER_A, p.number)
        assertTrue(p.callBack)
    }

    @Test fun aWithheldNumberOrSeveralCallsHaveNoCallBack() {
        assertFalse(MissedCalls.plan(1, "", true)!!.callBack)
        assertFalse(MissedCalls.plan(1, "-2", true)!!.callBack)
        val many = MissedCalls.plan(3, Synthetic.NUMBER_A, true)!!
        assertEquals(3, many.count)
        assertNull(many.number)
        assertFalse(many.callBack)
    }

    @Test fun theTrackerReportsEachObservedMissedCallOnce() {
        val registry = CallRegistry({ "m1" }, RecordingLog())
        val tracker = MissedCallTracker()
        registry.addObserver(tracker)
        val got = ArrayList<MissedCall>()
        val counts = ArrayList<Int>()
        tracker.addListener(object : MissedCallTracker.Listener {
            override fun onMissed(call: MissedCall) { got += call }
            override fun onTelecomCount(count: Int) { counts += count }
        })
        val c = FakeCall(Call.STATE_RINGING, Call.Details.DIRECTION_INCOMING)
        registry.onAdded(c)
        c.state = Call.STATE_DISCONNECTED; c.disconnectCode = DisconnectCause.MISSED
        registry.onChanged(c)
        registry.onRemoved(c)
        assertEquals(listOf(MissedCall("m1", Synthetic.SUB_A, Synthetic.NUMBER_A)), got)
        tracker.onTelecomCount(2); tracker.onTelecomCount(-1)
        assertEquals(listOf(2, 0), counts)
    }
}
