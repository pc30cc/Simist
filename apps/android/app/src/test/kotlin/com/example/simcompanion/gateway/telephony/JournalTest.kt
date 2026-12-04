package com.example.simcompanion.gateway.telephony

import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import com.example.simcompanion.gateway.telephony.journal.FileJournalStore
import com.example.simcompanion.gateway.telephony.journal.IntentFingerprinter
import com.example.simcompanion.gateway.telephony.journal.JournalCodec
import com.example.simcompanion.gateway.telephony.journal.JournalEntry
import com.example.simcompanion.gateway.telephony.journal.JournalPolicy
import com.example.simcompanion.gateway.telephony.journal.JournalSnapshot
import com.example.simcompanion.gateway.telephony.journal.JournalWriteException
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationKey
import com.example.simcompanion.gateway.telephony.journal.OperationKind
import com.example.simcompanion.gateway.telephony.journal.OperationState
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The operation journal (spec §13): dedup, the state machine, restart recovery, deadlines, retention, file format. */
class JournalTest {
    private val clock = FakeClock()
    private val log = RecordingLog()
    private val store = MemoryJournalStore()
    private fun journal(policy: JournalPolicy = JournalPolicy()) = OperationJournal(store, clock, log, policy)
    private fun key(id: String = "op-1", kind: OperationKind = OperationKind.SMS_SEND) = OperationKey(Synthetic.PEER, kind, id)

    @Test fun sameIdSameIntentIsExistingAndDifferentIntentIsMismatch() {
        val j = journal()
        assertTrue(j.begin(key(), "fp-a") is OperationJournal.Begin.New)
        assertTrue(j.begin(key(), "fp-a") is OperationJournal.Begin.Existing)
        val mm = j.begin(key(), "fp-b")
        assertTrue(mm is OperationJournal.Begin.Mismatch)
        assertEquals("the mismatch leaves the entry unchanged", "fp-a", j.get(key())!!.fingerprint)
    }

    @Test fun idsAreScopedByPeerAndKind() {
        val j = journal()
        j.begin(key("x", OperationKind.SMS_SEND), "fp")
        assertTrue(j.begin(key("x", OperationKind.CALL_PLACE), "fp") is OperationJournal.Begin.New)
        assertTrue(j.begin(OperationKey("other-peer", OperationKind.SMS_SEND, "x"), "fp") is OperationJournal.Begin.New)
    }

    @Test fun stateMachineRejectsIllegalAndLateTransitions() {
        val j = journal()
        j.begin(key(), "fp")
        assertNull("ACCEPTED cannot jump to SENT_REPORTED", j.transition(key(), OperationState.SENT_REPORTED))
        j.markSubmitting(key(), 1000)
        j.transition(key(), OperationState.SUBMITTED)
        j.transition(key(), OperationState.FAILED)
        assertNull("FAILED is final", j.transition(key(), OperationState.SENT_REPORTED))
        assertEquals(OperationState.FAILED, j.get(key())!!.state)
        assertTrue(log.all.contains("JOURNAL_IGNORED"))
        assertNull("unknown key", j.transition(key("nope"), OperationState.SUBMITTING))
    }

    @Test fun everyChangeIsPersistedBeforeReturning() {
        val j = journal()
        j.begin(key(), "fp")
        val before = store.saves
        j.markSubmitting(key(), 1000)
        assertEquals(before + 1, store.saves)
        assertEquals(OperationState.SUBMITTING, OperationJournal(store, clock, log).get(key())!!.state)
    }

    @Test fun recoveryAfterACrashNeverResubmitsAndSaysWhatIsKnown() {
        val j = journal()
        j.begin(key("accepted"), "fp")
        j.begin(key("submitting"), "fp"); j.markSubmitting(key("submitting"), 1000)
        j.begin(key("waiting"), "fp"); j.markSubmitting(key("waiting"), 60_000); j.transition(key("waiting"), OperationState.SUBMITTED)
        j.begin(key("done"), "fp"); j.markSubmitting(key("done"), 1000); j.transition(key("done"), OperationState.SUBMITTED)
        j.transition(key("done"), OperationState.SENT_REPORTED)

        // A new process, same boot.
        val j2 = journal()
        val changed = j2.recover()
        assertEquals(2, changed.size)
        j2.get(key("accepted"))!!.let {
            assertEquals(OperationState.FAILED, it.state)
            assertEquals(FailurePhase.INTERRUPTED_BEFORE_SUBMIT, it.failure!!.phase)
        }
        j2.get(key("submitting"))!!.let {
            assertEquals(OperationState.OUTCOME_UNKNOWN, it.state)
            assertEquals(UncertainReason.INTERRUPTED_DURING_SUBMIT, it.uncertain)
        }
        assertEquals("same boot: callbacks may still arrive", OperationState.SUBMITTED, j2.get(key("waiting"))!!.state)
        assertEquals(OperationState.SENT_REPORTED, j2.get(key("done"))!!.state)
        assertTrue(j2.begin(key("submitting"), "fp") is OperationJournal.Begin.Existing)
    }

    @Test fun aRebootTurnsWaitingOperationsUnknown() {
        val j = journal()
        j.begin(key(), "fp"); j.markSubmitting(key(), 60_000); j.transition(key(), OperationState.SUBMITTED)
        clock.boot = 8L
        clock.elapsed = 1_000
        val j2 = journal()
        j2.recover()
        assertEquals(UncertainReason.REBOOTED_BEFORE_RESULT, j2.get(key())!!.uncertain)
        assertEquals(OperationState.OUTCOME_UNKNOWN, j2.get(key())!!.state)
    }

    @Test fun anUnknownBootIsTreatedAsAnotherBoot() {
        clock.boot = null
        val j = journal()
        j.begin(key(), "fp"); j.markSubmitting(key(), 60_000); j.transition(key(), OperationState.SUBMITTED)
        assertEquals(OperationState.OUTCOME_UNKNOWN, journal().also { it.recover() }.get(key())!!.state)
    }

    @Test fun deadlinesUseMonotonicTimeNotWallTime() {
        val j = journal()
        j.begin(key(), "fp"); j.markSubmitting(key(), 10_000); j.transition(key(), OperationState.SUBMITTED)
        clock.wall += 3_600_000 // the user changed the wall clock: no effect
        assertTrue(j.expireDeadlines().isEmpty())
        clock.elapsed += 10_000
        val expired = j.expireDeadlines()
        assertEquals(1, expired.size)
        assertEquals(UncertainReason.NO_RESULT_BEFORE_DEADLINE, expired[0].uncertain)
    }

    @Test fun lateTrustworthyEvidenceMovesUnknownButNothingElseDoes() {
        val j = journal()
        j.begin(key(), "fp"); j.markSubmitting(key(), 10_000); j.transition(key(), OperationState.SUBMITTED)
        clock.elapsed += 10_000
        j.expireDeadlines()
        assertEquals(OperationState.SENT_REPORTED, j.transition(key(), OperationState.SENT_REPORTED)!!.state)
    }

    @Test fun pruneDropsOnlyOldSettledEntries() {
        val j = journal(JournalPolicy(retentionMillis = 1_000, maxEntries = 100))
        j.begin(key("old"), "fp"); j.refuse(key("old"), Refusal.INVALID_ARGUMENT)
        j.begin(key("waiting"), "fp"); j.markSubmitting(key("waiting"), 999_999); j.transition(key("waiting"), OperationState.SUBMITTED)
        clock.advance(2_000)
        j.begin(key("new"), "fp"); j.refuse(key("new"), Refusal.INVALID_ARGUMENT)
        assertEquals(1, j.prune())
        assertNull(j.get(key("old")))
        assertTrue("an unsettled entry is never dropped", j.get(key("waiting")) != null)
        assertTrue(j.get(key("new")) != null)
    }

    @Test fun pruneBoundsTheNumberOfSettledEntries() {
        val j = journal(JournalPolicy(maxEntries = 3))
        for (i in 1..5) { j.begin(key("r$i"), "fp"); j.refuse(key("r$i"), Refusal.INVALID_ARGUMENT); clock.advance(1) }
        j.prune()
        assertEquals(listOf("r3", "r4", "r5"), j.all().map { it.key.operationId })
    }

    @Test fun requestCodesSurviveARestart() {
        val j = journal()
        val a = j.allocateRequestCode()
        val b = journal().allocateRequestCode()
        assertNotEquals(a, b)
    }

    @Test fun aFailedWriteMakesTheJournalUnavailable() {
        val j = journal()
        store.failSaves = true
        try {
            j.begin(key(), "fp")
            fail("expected JournalWriteException")
        } catch (e: JournalWriteException) {
            assertTrue(j.unavailable)
        }
    }

    @Test fun anUnreadableJournalIsUnavailableAndNotOverwritten() {
        store.text = "garbage\n"
        val j = journal()
        assertTrue(j.unavailable)
        try { j.begin(key(), "fp"); fail() } catch (_: JournalWriteException) {}
        assertEquals("garbage\n", store.text)
    }

    @Test fun codecRoundTripsAndEscapesPeerControlledFields() {
        val e = JournalEntry(
            key = OperationKey("peer\twith%odd\nchars", OperationKind.CALL_DTMF, "-"),
            fingerprint = "ab", state = OperationState.FAILED, createdWallMillis = 1, updatedWallMillis = 2, bootId = null,
            deadlineElapsedMillis = 3, refusal = Refusal.SIM_REQUIRED, uncertain = UncertainReason.REBOOTED_BEFORE_RESULT,
            failure = com.example.simcompanion.gateway.telephony.common.Failure(FailurePhase.SEND, null), requestCode = 9,
            callId = "c-1", payload = "S1;2;SENT;0:,1:5;5;;",
        )
        val s = JournalSnapshot(42, listOf(e))
        val text = JournalCodec.encode(s)
        assertEquals(2, text.trim().lines().size)
        assertEquals(s, JournalCodec.decode(text))
    }

    @Test fun fileStoreReplacesAtomicallyAndReadsBack() {
        val dir = Files.createTempDirectory("tj1").toFile()
        val f = File(dir, "sub/journal.tj1")
        val fs = FileJournalStore(f)
        assertEquals(JournalSnapshot(1, emptyList()), fs.load())
        val j = OperationJournal(fs, clock, log)
        j.begin(key(), "fp")
        assertEquals(OperationState.ACCEPTED, OperationJournal(fs, clock, log).get(key())!!.state)
        assertFalse(File(f.parentFile, "journal.tj1.tmp").exists())
        dir.deleteRecursively()
    }

    @Test fun fingerprintsAreKeyedAndUnambiguous() {
        val a = IntentFingerprinter(Synthetic.KEY)
        val b = IntentFingerprinter(ByteArray(32) { 1 })
        assertEquals(a.of("sms", Synthetic.NUMBER_A, "x"), a.of("sms", Synthetic.NUMBER_A, "x"))
        assertNotEquals(a.of("ab", "c"), a.of("a", "bc"))
        assertNotEquals(a.of("x", null), a.of("x", ""))
        assertNotEquals("another install's key gives another fingerprint", a.of("x"), b.of("x"))
        assertFalse("no content in the fingerprint", a.of(Synthetic.NUMBER_A).contains("10000000001"))
    }

    @Test fun fingerprintKeyFileIsCreatedOnceAndReused() {
        val dir = Files.createTempDirectory("fpk").toFile()
        val f = File(dir, "k")
        val one = IntentFingerprinter.fromFile(f).of("x")
        assertEquals(32, f.length())
        assertEquals(one, IntentFingerprinter.fromFile(f).of("x"))
        dir.deleteRecursively()
    }
}
