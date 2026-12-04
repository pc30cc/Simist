// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/test/java/app/twotell/telecom/CallScreenTest.kt,
// android/app/src/test/java/app/twotell/data/DeviceRepoTest.kt and android/app/src/test/java/app/twotell/data/PhoneLabelsTest.kt
package com.example.simcompanion.gateway.telephony

import android.provider.ContactsContract.CommonDataKinds.Phone
import android.telephony.ServiceState
import android.telephony.TelephonyDisplayInfo
import android.telephony.TelephonyManager
import com.example.simcompanion.gateway.telephony.calls.BlockList
import com.example.simcompanion.gateway.telephony.calls.BlockStore
import com.example.simcompanion.gateway.telephony.calls.CallAction
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallNotice
import com.example.simcompanion.gateway.telephony.calls.CallScreenRules
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.gateway.telephony.calls.CallStates
import com.example.simcompanion.gateway.telephony.calls.DialPolicy
import com.example.simcompanion.gateway.telephony.calls.ScreeningDecision
import com.example.simcompanion.gateway.telephony.calls.SystemBlockedNumbers
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.numberKey
import com.example.simcompanion.gateway.telephony.contacts.PhoneKind
import com.example.simcompanion.gateway.telephony.contacts.PhoneLabels
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.NetworkLabels
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.device.SignalBucket
import com.example.simcompanion.gateway.telephony.device.SimChoice
import com.example.simcompanion.gateway.telephony.device.SimSelection
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The original's call-screen rules on our snapshots. */
class CallScreenRulesTest {
    private fun call(id: String, state: CallState, hold: Boolean = true, num: String = Synthetic.NUMBER_A,
                     dir: CallDirection = CallDirection.INCOMING) =
        CallSnapshot(id, 1, dir, state, null, num, CallStates.actions(state, hold), null, null, null, null)

    @Test fun theShownCallIsNeverTheHeldOrEndedOneWhileAnotherIsGoing() {
        assertEquals("b", CallScreenRules.main(listOf(call("a", CallState.HELD), call("b", CallState.ACTIVE)))?.callId)
        assertEquals("b", CallScreenRules.main(listOf(call("a", CallState.ENDED), call("b", CallState.ACTIVE)))?.callId)
        assertEquals("a", CallScreenRules.main(listOf(call("a", CallState.HELD), call("b", CallState.ENDED)))?.callId)
        assertNull(CallScreenRules.main(listOf(call("a", CallState.ENDED))))
    }

    @Test fun aWaitingCallIsShownWithTheActiveOneBeside() {
        val calls = listOf(call("a", CallState.ACTIVE), call("b", CallState.RINGING_IN))
        val main = CallScreenRules.main(calls)!!
        assertEquals("b", main.callId)
        assertEquals("a", CallScreenRules.other(calls, main)?.callId)
        assertEquals(listOf(CallScreenRules.Answer.HOLD_AND_ANSWER, CallScreenRules.Answer.END_AND_ANSWER),
            CallScreenRules.answers(main, CallScreenRules.other(calls, main)))
    }

    @Test fun answersFollowWhatTheActiveCallCanDo() {
        val ringing = call("b", CallState.RINGING_IN)
        assertEquals(listOf(CallScreenRules.Answer.ANSWER), CallScreenRules.answers(ringing, null))
        assertEquals(listOf(CallScreenRules.Answer.END_AND_ANSWER),
            CallScreenRules.answers(ringing, call("a", CallState.ACTIVE, hold = false)))
        assertEquals(listOf(CallScreenRules.Answer.ANSWER), CallScreenRules.answers(ringing, call("a", CallState.HELD)))
        assertTrue(CallScreenRules.answers(call("a", CallState.ACTIVE), null).isEmpty())
        assertTrue(CallScreenRules.canSwap(call("a", CallState.ACTIVE), call("b", CallState.HELD)))
    }

    @Test fun mmiCodesGetNoCallScreen() {
        assertNull(CallScreenRules.main(listOf(call("a", CallState.CONNECTING, num = "*123#", dir = CallDirection.OUTGOING))))
        assertEquals("a", CallScreenRules.main(listOf(call("a", CallState.RINGING_IN, num = "#31#")))?.callId)
    }

    @Test fun callStyleOnlyWithAFullScreenIntent() {
        assertTrue(CallNotice.usesCallStyle(true))
        assertFalse(CallNotice.usesCallStyle(false))
    }
}

class DialPolicyTest {
    @Test fun cleaningKeepsWhatIsDialed() {
        assertEquals(Synthetic.NUMBER_A, DialPolicy.clean("+1 (000) 000-0001"))
        assertEquals("+10000000001,,2", DialPolicy.clean("+10000000001,,2"))
        assertNull(DialPolicy.clean("abc"))
        assertNull(DialPolicy.clean("*#"))
    }

    @Test fun serviceCodesAndUssd() {
        assertTrue(DialPolicy.isMmi("*123#"))
        assertTrue(DialPolicy.isMmi("*#21#"))
        assertFalse(DialPolicy.isMmi(Synthetic.NUMBER_A))
        assertFalse(DialPolicy.isMmi("*123"))
        assertTrue(DialPolicy.isServiceCode("*123"))
        assertFalse("hash after a pause is DTMF", DialPolicy.isServiceCode("+10000000001,1#"))
        assertTrue(DialPolicy.isUssdCode("*140*1#"))
        assertFalse(DialPolicy.isUssdCode("*140*+1#"))
        assertFalse(DialPolicy.isUssdCode(Synthetic.NUMBER_A))
    }
}

class SimSelectionTest {
    @Test fun neverSilentlySwitchesSim() {
        val both = listOf(Synthetic.SUB_A, Synthetic.SUB_B)
        assertEquals(SimChoice.Use(Synthetic.SUB_B), SimSelection.resolve(Synthetic.SUB_B, both, Synthetic.SUB_A))
        assertEquals(SimChoice.Refuse(Refusal.SIM_UNAVAILABLE), SimSelection.resolve(99, both, Synthetic.SUB_A))
        assertEquals(SimChoice.Use(Synthetic.SUB_A), SimSelection.resolve(null, both, Synthetic.SUB_A))
        assertEquals(SimChoice.Refuse(Refusal.SIM_REQUIRED), SimSelection.resolve(null, both, null))
        assertEquals("a default that is not active is no default", SimChoice.Refuse(Refusal.SIM_REQUIRED),
            SimSelection.resolve(null, both, 99))
        assertEquals(SimChoice.Use(Synthetic.SUB_B), SimSelection.resolve(null, listOf(Synthetic.SUB_B), null))
        assertEquals(SimChoice.Refuse(Refusal.SIM_UNAVAILABLE), SimSelection.resolve(null, emptyList(), Synthetic.SUB_A))
    }
}

class BlockListTest {
    private class FakeSystem(var available: Boolean = true, var refuse: Boolean = false) : SystemBlockedNumbers {
        val list = ArrayList<String>()
        override fun available() = available
        override fun all() = list.toList()
        private fun same(a: String, b: String) = numberKey(a).let { k -> if (k.isEmpty()) a.equals(b, true) else k == numberKey(b) }
        override fun isBlocked(number: String) = list.any { same(it, number) }
        override fun add(number: String) { if (refuse) throw SecurityException("no"); list += number }
        override fun remove(number: String) { if (refuse) throw SecurityException("no"); list.removeAll { same(it, number) } }
    }

    private val system = FakeSystem()
    private val store = MemoryKeyValueStore()
    private val log = RecordingLog()
    private val blocks = BlockList(system, store, log)

    @Test fun blockingUsesTheSystemListAndMirrorsIt() {
        assertEquals(BlockStore.SYSTEM, blocks.setBlocked(Synthetic.NUMBER_A, true))
        assertTrue(blocks.isBlocked("0000000001".let { "+1$it" }))
        system.available = false // the role was lost later
        assertTrue("the app's own copy still blocks", blocks.isBlocked(Synthetic.NUMBER_A))
        assertEquals(listOf(Synthetic.NUMBER_A), blocks.blocked())
    }

    @Test fun withoutTheSystemListTheAppKeepsItsOwn() {
        system.available = false
        assertEquals(BlockStore.APP_ONLY, blocks.setBlocked(Synthetic.NUMBER_B, true))
        assertTrue(system.list.isEmpty())
        assertTrue(blocks.isBlocked(Synthetic.NUMBER_B))
        blocks.setBlocked(Synthetic.NUMBER_B, false)
        assertFalse(blocks.isBlocked(Synthetic.NUMBER_B))
    }

    @Test fun aRefusedSystemWriteFallsBackAndIsLogged() {
        system.refuse = true
        assertEquals(BlockStore.APP_ONLY, blocks.setBlocked(Synthetic.NUMBER_A, true))
        assertTrue(blocks.isBlocked(Synthetic.NUMBER_A))
        assertTrue(log.all.contains("PROVIDER_REFUSED"))
        assertFalse(log.all.contains("0000000"))
    }

    @Test fun alphanumericSendersMatchOnlyExactlyAndBlanksNever() {
        blocks.setBlocked("Bank", true)
        assertTrue(blocks.isBlocked("bank"))
        assertFalse(blocks.isBlocked("Shop"))
        assertFalse(blocks.isBlocked(null))
        assertNull(blocks.setBlocked(" ", true))
    }

    @Test fun screeningRejectsOnlyBlockedIncomingCalls() {
        assertTrue(ScreeningDecision.of(incoming = true, blocked = true).reject)
        assertFalse(ScreeningDecision.of(incoming = false, blocked = true).reject)
        assertFalse(ScreeningDecision.of(incoming = true, blocked = false).reject)
    }
}

class SmallRulesTest {
    @Test fun numberKeyMatchesSpellingsOfOneNumber() {
        assertEquals(numberKey("+1 000 000 0001"), numberKey(Synthetic.NUMBER_A))
        assertEquals(numberKey("۰۰۰۰۰۰۰۰۱"), numberKey(Synthetic.NUMBER_A))
        assertEquals("7000", numberKey("7000"))
        assertEquals("", numberKey("Bank"))
    }

    @Test fun networkLabels() {
        assertEquals("5G", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_LTE, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA))
        assertEquals("LTE+", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_LTE, TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_LTE_CA))
        assertEquals("LTE", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_LTE, 0))
        assertEquals("H+", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_HSPAP, 0))
        assertEquals("3G", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_UMTS, 0))
        assertEquals("E", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_EDGE, 0))
        assertEquals("2G", NetworkLabels.of(TelephonyManager.NETWORK_TYPE_GPRS, 0))
        assertNull(NetworkLabels.of(TelephonyManager.NETWORK_TYPE_UNKNOWN, 0))
        assertEquals(ServiceBucket.IN_SERVICE, NetworkLabels.service(ServiceState.STATE_IN_SERVICE))
        assertEquals(ServiceBucket.RADIO_OFF, NetworkLabels.service(ServiceState.STATE_POWER_OFF))
        assertEquals(ServiceBucket.NO_SERVICE, NetworkLabels.service(ServiceState.STATE_OUT_OF_SERVICE))
    }

    @Test fun buckets() {
        assertEquals(BatteryBucket.CRITICAL, BatteryBucket.of(5))
        assertEquals(BatteryBucket.LOW, BatteryBucket.of(20))
        assertEquals(BatteryBucket.MEDIUM, BatteryBucket.of(21))
        assertEquals(BatteryBucket.HIGH, BatteryBucket.of(94))
        assertEquals(BatteryBucket.FULL, BatteryBucket.of(100))
        assertNull(SignalBucket.of(null))
        assertEquals(SignalBucket.NONE, SignalBucket.of(0))
        assertEquals(SignalBucket.GREAT, SignalBucket.of(4))
    }

    @Test fun phoneLabels() {
        assertEquals(PhoneKind.MOBILE, PhoneLabels.kindOf(Phone.TYPE_MOBILE))
        assertEquals(PhoneKind.WORK, PhoneLabels.kindOf(Phone.TYPE_WORK_MOBILE))
        assertEquals(PhoneKind.OTHER, PhoneLabels.kindOf(Phone.TYPE_CUSTOM))
        assertEquals("Studio", PhoneLabels.labelOf(Phone.TYPE_CUSTOM, "Studio"))
        assertNull(PhoneLabels.labelOf(Phone.TYPE_HOME, "Studio"))
        assertNull(PhoneLabels.labelOf(Phone.TYPE_CUSTOM, " "))
    }

    @Test fun ringingCallsOfferRejectButNotDtmf() {
        assertFalse(CallAction.DTMF in CallStates.actions(CallState.RINGING_IN, true))
    }
}
