package com.example.simcompanion.gateway.telephony

import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import com.example.simcompanion.gateway.telephony.journal.CommandContext
import com.example.simcompanion.gateway.telephony.journal.CommandResult
import com.example.simcompanion.gateway.telephony.journal.JournalPolicy
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationState
import com.example.simcompanion.gateway.telephony.sms.DeliveryStatus
import com.example.simcompanion.gateway.telephony.sms.SmsSendCommand
import com.example.simcompanion.gateway.telephony.sms.SmsSendExecutor
import com.example.simcompanion.gateway.telephony.sms.SmsTimeouts
import com.example.simcompanion.gateway.telephony.sms.SmsTransport
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * SMS through the journal (spec §13 acceptance: fault injection before and after submission, duplicates across
 * sessions, restarts, cleanup, changed payload, loss of the final callback).
 */
class SmsSendExecutorTest {
    private val clock = FakeClock()
    private val scheduler = ManualScheduler(clock)
    private val log = RecordingLog()
    private val store = MemoryJournalStore()
    private val access = FakeAccess()
    private val sims = FakeSims()

    /** Records sends; splits a body into 10-character segments. */
    private inner class Transport : SmsTransport {
        val sends = ArrayList<Triple<Int, String, Int>>() // sub, destination, request code
        var segmentsOf: (String) -> List<String> = { it.chunked(10) }
        var throwOnSend: RuntimeException? = null
        override fun divide(subscriptionId: Int, body: String) = segmentsOf(body)
        override fun send(subscriptionId: Int, destination: String, parts: List<String>, requestCode: Int) {
            throwOnSend?.let { throw it }
            sends += Triple(subscriptionId, destination, requestCode)
        }
    }

    private val transport = Transport()
    private val results = ArrayList<CommandResult>()

    /** A "process": a journal loaded from the shared store and an executor over it. */
    private fun process(recover: Boolean = true): SmsSendExecutor {
        val j = OperationJournal(store, clock, log, JournalPolicy())
        if (recover) j.recover()
        return SmsSendExecutor(j, fingerprinter(), access, sims, transport, scheduler, clock, log, SmsTimeouts(sentMillis = 60_000))
            .also { it.addResultListener { r -> results += r } }
    }

    private fun ctx(id: String = "op-1", fresh: Boolean = true) = CommandContext(Synthetic.PEER, id, fresh)
    private val msg = SmsSendCommand(Synthetic.NUMBER_A, Synthetic.BODY, null)

    @Test fun acceptedSubmittedSentDelivered() {
        val ex = process()
        val r = ex.execute(ctx(), msg)
        assertEquals(OperationState.SUBMITTED, r.state)
        assertEquals(1, transport.sends.size)
        val rc = transport.sends[0].third
        val parts = Synthetic.BODY.chunked(10).size
        for (p in 0 until parts) ex.onSent(rc, p, parts, null)
        ex.onDelivery(rc, parts - 1, parts, DeliveryStatus.Delivered)
        assertEquals(listOf(OperationState.SENT_REPORTED, OperationState.DELIVERY_REPORTED), results.map { it.state })
        assertEquals("the sent deadline is cancelled", 0, scheduler.pending)
    }

    @Test fun duplicateIdReturnsStoredStateAndNeverSendsTwiceEvenInANewProcess() {
        process().execute(ctx(), msg)
        val again = process().execute(ctx(), msg)
        assertTrue(again.replayed)
        assertEquals(OperationState.SUBMITTED, again.state)
        assertEquals(1, transport.sends.size)
    }

    @Test fun sameIdWithAnotherMessageIsRefusedAndSendsNothing() {
        val ex = process()
        ex.execute(ctx(), msg)
        val r = ex.execute(ctx(), msg.copy(body = "another synthetic text"))
        assertEquals(Refusal.INTENT_MISMATCH, r.refusal)
        assertEquals(1, transport.sends.size)
        assertEquals("the original entry is unchanged", OperationState.SUBMITTED, ex.execute(ctx(), msg).state)
    }

    @Test fun crashBeforeSubmissionIsReportedAsNotSubmitted() {
        // Fault injection: the process dies after ACCEPTED was persisted, before SUBMITTING.
        val j = OperationJournal(store, clock, log)
        j.begin(com.example.simcompanion.gateway.telephony.journal.OperationKey(Synthetic.PEER,
            com.example.simcompanion.gateway.telephony.journal.OperationKind.SMS_SEND, "op-1"),
            fingerprinter().of("sms", msg.destination, msg.body, null))
        val r = process().execute(ctx(), msg)
        assertEquals(OperationState.FAILED, r.state)
        assertEquals(FailurePhase.INTERRUPTED_BEFORE_SUBMIT, r.failure!!.phase)
        assertTrue("nothing was or is sent", transport.sends.isEmpty())
    }

    @Test fun crashRightAfterSubmissionIsUnknownAndARetryDoesNotResend() {
        // Fault injection: the platform accepted the send, then the process died before SUBMITTED was persisted.
        transport.throwOnSend = null
        val ex = process()
        store.failSaves = false
        ex.execute(ctx(), msg)
        // Rewind the stored state to SUBMITTING, as if the crash came before the next write.
        store.text = store.text!!.replace("\tSUBMITTED\t", "\tSUBMITTING\t")
        val r = process().execute(ctx(), msg)
        assertEquals(OperationState.OUTCOME_UNKNOWN, r.state)
        assertEquals(UncertainReason.INTERRUPTED_DURING_SUBMIT, r.uncertain)
        assertEquals(1, transport.sends.size)
    }

    @Test fun lateSentCallbackReconcilesAnUnknownOutcome() {
        val ex1 = process()
        ex1.execute(ctx(), msg)
        val rc = transport.sends[0].third
        store.text = store.text!!.replace("\tSUBMITTED\t", "\tSUBMITTING\t")
        val ex2 = process()
        val n = Synthetic.BODY.chunked(10).size
        for (p in 0 until n) ex2.onSent(rc, p, n, null)
        val r = ex2.execute(ctx(), msg)
        assertEquals("the platform's own callback is trustworthy evidence", OperationState.SENT_REPORTED, r.state)
        assertNull(r.uncertain)
    }

    @Test fun lossOfTheFinalSentCallbackEndsUnknownAtTheDeadline() {
        val ex = process()
        ex.execute(ctx(), msg)
        val rc = transport.sends[0].third
        ex.onSent(rc, 0, Synthetic.BODY.chunked(10).size, null) // one segment reported, the others never
        scheduler.advance(60_000)
        assertEquals(OperationState.OUTCOME_UNKNOWN, results.last().state)
        assertEquals(UncertainReason.NO_RESULT_BEFORE_DEADLINE, results.last().uncertain)
        assertEquals(1, transport.sends.size)
    }

    @Test fun segmentProgressSurvivesAProcessRestartBetweenCallbacks() {
        transport.segmentsOf = { listOf("a", "b", "c") }
        process().execute(ctx(), msg)
        val rc = transport.sends[0].third
        process().onSent(rc, 0, 3, null)
        process().onSent(rc, 2, 3, null)
        val ex = process()
        ex.onSent(rc, 1, 3, null)
        assertEquals(OperationState.SENT_REPORTED, ex.execute(ctx(), msg).state)
    }

    @Test fun aRebootWhileWaitingIsUnknownAndResumeArmsSameBootDeadlines() {
        process().execute(ctx("a"), msg)
        clock.advance(10_000)
        val ex = process()
        ex.resume()
        scheduler.advance(50_000)
        assertEquals("deadline re-armed from the stored monotonic deadline", OperationState.OUTCOME_UNKNOWN,
            ex.execute(ctx("a"), msg).state)
        process().execute(ctx("b"), msg)
        clock.boot = 99
        assertEquals(UncertainReason.REBOOTED_BEFORE_RESULT, process().execute(ctx("b"), msg).uncertain)
    }

    @Test fun partialSegmentFailureFailsTheMessageWithoutAutomaticResend() {
        transport.segmentsOf = { listOf("a", "b") }
        val ex = process()
        ex.execute(ctx(), msg)
        val rc = transport.sends[0].third
        ex.onSent(rc, 0, 2, null)
        ex.onSent(rc, 1, 2, 4) // RESULT_ERROR_NO_SERVICE on one segment
        val r = results.last()
        assertEquals(OperationState.FAILED, r.state)
        assertEquals(FailurePhase.SEND, r.failure!!.phase)
        assertEquals(4, r.failure!!.code)
        assertEquals(1, transport.sends.size)
    }

    @Test fun deliveryReportsPendingAndUnreadableChangeNothing() {
        transport.segmentsOf = { listOf("a") }
        val ex = process()
        ex.execute(ctx(), msg)
        val rc = transport.sends[0].third
        ex.onSent(rc, 0, 1, null)
        ex.onDelivery(rc, 0, 1, DeliveryStatus.Pending)
        ex.onDelivery(rc, 0, 1, DeliveryStatus.Unreadable)
        assertEquals(OperationState.SENT_REPORTED, ex.execute(ctx(), msg).state)
        ex.onDelivery(rc, 0, 1, DeliveryStatus.NotDelivered(0x41))
        val r = ex.execute(ctx(), msg)
        assertEquals(OperationState.FAILED, r.state)
        assertEquals(FailurePhase.DELIVERY, r.failure!!.phase)
    }

    @Test fun deliveryStatusClassification() {
        assertEquals(DeliveryStatus.Delivered, DeliveryStatus.classify(0))
        assertEquals(DeliveryStatus.Delivered, DeliveryStatus.classify(0x02))
        assertEquals(DeliveryStatus.Pending, DeliveryStatus.classify(0x20))
        assertEquals(DeliveryStatus.Pending, DeliveryStatus.classify(0x3F))
        assertEquals(DeliveryStatus.NotDelivered(0x40), DeliveryStatus.classify(0x40))
        assertEquals(DeliveryStatus.Unreadable, DeliveryStatus.classify(null))
        assertEquals(DeliveryStatus.Unreadable, DeliveryStatus.classify(-1))
    }

    @Test fun refusalsAreJournaledAndTouchNothing() {
        access.permissions -= TelephonyPermission.SEND_SMS
        assertEquals(Refusal.PERMISSION_MISSING, process().execute(ctx("p"), msg).refusal)
        assertEquals("a retry of the refused id stays refused", Refusal.PERMISSION_MISSING,
            process().execute(ctx("p"), msg).refusal)
        access.permissions += TelephonyPermission.SEND_SMS
        assertEquals(Refusal.STALE_COMMAND, process().execute(ctx("s", fresh = false), msg).refusal)
        assertEquals(Refusal.INVALID_ARGUMENT, process().execute(ctx("e"), msg.copy(body = "")).refusal)
        assertEquals(Refusal.INVALID_ARGUMENT, process().execute(ctx("d"), msg.copy(destination = " ")).refusal)
        sims.active = listOf(Synthetic.SUB_A, Synthetic.SUB_B); sims.sms = null
        assertEquals(Refusal.SIM_REQUIRED, process().execute(ctx("m"), msg).refusal)
        assertEquals("no silent switch to another SIM", Refusal.SIM_UNAVAILABLE,
            process().execute(ctx("g"), msg.copy(subscriptionId = 99)).refusal)
        sims.active = emptyList()
        assertEquals(Refusal.SIM_UNAVAILABLE, process().execute(ctx("n"), msg).refusal)
        transport.segmentsOf = { List(21) { "x" } }
        sims.active = listOf(Synthetic.SUB_A)
        assertEquals(Refusal.INVALID_ARGUMENT, process().execute(ctx("long"), msg).refusal)
        assertTrue(transport.sends.isEmpty())
    }

    @Test fun usesTheRequestedSimOrTheDefaultSmsSim() {
        sims.active = listOf(Synthetic.SUB_A, Synthetic.SUB_B); sims.sms = Synthetic.SUB_B
        process().execute(ctx("1"), msg)
        process().execute(ctx("2"), msg.copy(subscriptionId = Synthetic.SUB_A))
        assertEquals(listOf(Synthetic.SUB_B, Synthetic.SUB_A), transport.sends.map { it.first })
    }

    @Test fun aPersianMultipartMessageIsOneOperation() {
        transport.segmentsOf = { it.chunked(70) } // UCS-2 segments
        val ex = process()
        ex.execute(ctx(), msg.copy(body = Synthetic.PERSIAN_LONG))
        val n = Synthetic.PERSIAN_LONG.chunked(70).size
        assertTrue(n > 1)
        val rc = transport.sends.single().third
        for (p in (0 until n).reversed()) ex.onSent(rc, p, n, null) // out of order
        assertEquals(listOf(OperationState.SENT_REPORTED), results.map { it.state })
    }

    @Test fun platformErrorsBeforeAndDuringSubmission() {
        transport.throwOnSend = IllegalArgumentException("bad destination")
        process().execute(ctx("ia"), msg).let {
            assertEquals(OperationState.FAILED, it.state)
            assertEquals(FailurePhase.NOT_SUBMITTED, it.failure!!.phase)
        }
        transport.throwOnSend = IllegalStateException("radio glitch")
        process().execute(ctx("ise"), msg).let {
            assertEquals(OperationState.OUTCOME_UNKNOWN, it.state)
            assertEquals(UncertainReason.PLATFORM_ERROR_DURING_SUBMIT, it.uncertain)
        }
    }

    @Test fun anUnavailableJournalRefusesEveryNewSend() {
        val ex = process()
        store.failSaves = true
        assertEquals(Refusal.JOURNAL_UNAVAILABLE, ex.execute(ctx(), msg).refusal)
        assertEquals(Refusal.JOURNAL_UNAVAILABLE, ex.execute(ctx("other"), msg).refusal)
        assertTrue(transport.sends.isEmpty())
    }

    @Test fun oldEntriesAreCleanedUpAfterRetention() {
        process().execute(ctx(), msg).let { assertEquals(OperationState.SUBMITTED, it.state) }
        val rc = transport.sends[0].third
        val ex = process()
        val n = Synthetic.BODY.chunked(10).size
        for (p in 0 until n) ex.onSent(rc, p, n, null)
        clock.advance(8L * 24 * 60 * 60 * 1000)
        val j = OperationJournal(store, clock, log)
        assertEquals(1, j.prune())
        assertTrue(j.all().isEmpty())
    }

    @Test fun logsCarryNoNumberOrText() {
        val ex = process()
        ex.execute(ctx(), msg)
        ex.execute(ctx("x"), msg.copy(destination = Synthetic.NUMBER_B, body = Synthetic.PERSIAN_LONG))
        assertFalse(log.all.contains("10000000001"))
        assertFalse(log.all.contains("10000000002"))
        assertFalse(log.all.contains("synthetic"))
        assertFalse(log.all.contains("پیام"))
        assertFalse(store.text!!.contains("10000000001"))
        assertFalse(store.text!!.contains("synthetic"))
    }
}
