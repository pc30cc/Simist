package com.example.simcompanion.gateway.telephony

import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import com.example.simcompanion.gateway.telephony.journal.CommandContext
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationState
import com.example.simcompanion.gateway.telephony.ussd.UssdExecutor
import com.example.simcompanion.gateway.telephony.ussd.UssdResult
import com.example.simcompanion.gateway.telephony.ussd.UssdTransport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** USSD through sendUssdRequest only, consented, journaled, never resent. */
class UssdExecutorTest {
    private val clock = FakeClock()
    private val scheduler = ManualScheduler(clock)
    private val log = RecordingLog()
    private val store = MemoryJournalStore()
    private val access = FakeAccess()
    private var consent = true

    private inner class Transport : UssdTransport {
        val sent = ArrayList<Pair<Int, String>>()
        var response: ((CharSequence) -> Unit)? = null
        var failure: ((Int) -> Unit)? = null
        override fun send(subscriptionId: Int, code: String, onResponse: (CharSequence) -> Unit, onFailure: (Int) -> Unit) {
            sent += subscriptionId to code
            response = onResponse; failure = onFailure
        }
    }

    private val transport = Transport()
    private val results = ArrayList<UssdResult>()
    private fun ex() = UssdExecutor(OperationJournal(store, clock, log).also { it.recover() }, fingerprinter(), access,
        FakeSims(), transport, scheduler, log, { consent }, timeoutMillis = 30_000)

    private fun run(id: String, code: String = "*140#") = ex().execute(CommandContext(Synthetic.PEER, id), code, null) { results += it }

    @Test fun anAnswerCompletesAndItsTextIsOnlyHandedOver() {
        run("u1")
        assertEquals(OperationState.SUBMITTED, store.load().entries.single().state)
        transport.response!!("Synthetic balance answer")
        assertEquals(OperationState.COMPLETED, results.single().command.state)
        assertEquals("Synthetic balance answer", results.single().responseText.toString())
        assertFalse(store.text!!.contains("balance"))
        assertFalse(log.all.contains("balance"))
        assertFalse(log.all.contains("140"))
        run("u1")
        assertTrue("a replay returns the state, without text", results.last().command.replayed)
        assertNull(results.last().responseText)
        assertEquals(1, transport.sent.size)
    }

    @Test fun noAnswerIsUnknownAndNeverResent() {
        run("u2")
        scheduler.advance(30_000)
        assertEquals(OperationState.OUTCOME_UNKNOWN, results.single().command.state)
        assertEquals(UncertainReason.NO_RESULT_BEFORE_DEADLINE, results.single().command.uncertain)
        transport.response!!("late") // a late answer after the deadline is not reported twice
        assertEquals(1, results.size)
        run("u2")
        assertEquals(1, transport.sent.size)
    }

    @Test fun aCarrierFailureIsAFailure() {
        run("u3")
        transport.failure!!(-1)
        assertEquals(OperationState.FAILED, results.single().command.state)
        assertEquals(FailurePhase.PLATFORM, results.single().command.failure!!.phase)
    }

    @Test fun refusals() {
        consent = false
        run("c")
        assertEquals(Refusal.CONSENT_REQUIRED, results.last().command.refusal)
        consent = true
        run("n", Synthetic.NUMBER_A)
        assertEquals(Refusal.NOT_A_SERVICE_CODE, results.last().command.refusal)
        access.permissions -= TelephonyPermission.CALL_PHONE
        run("p")
        assertEquals(Refusal.PERMISSION_MISSING, results.last().command.refusal)
        assertTrue(transport.sent.isEmpty())
    }
}
