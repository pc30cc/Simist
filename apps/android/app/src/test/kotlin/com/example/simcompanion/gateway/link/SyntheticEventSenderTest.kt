package com.example.simcompanion.gateway.link

import com.example.simcompanion.protocol.LinkDriver.Acknowledgement
import com.example.simcompanion.protocol.v1.Envelope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * ADR-0009 decision 8: debug-only synthetic events, one at a time, each sent with the acknowledging probe. The log says
 * "queued" when the link took the record and then what the probe found (device run 20261205-125741 B3/B4: "SYNTH sent"
 * was logged for an event that never left the gateway, and nothing showed a lost acknowledgement).
 */
class SyntheticEventSenderTest {
    private class Rig(debug: Boolean = true, var ready: Boolean = true, var accept: Boolean = true) {
        var now = 1_000L
        val timers = ArrayDeque<Pair<Long, () -> Unit>>()
        val sent = mutableListOf<Envelope>()
        val lines = mutableListOf<String>()
        /** The driver's outcome callbacks not yet told, oldest first. */
        val outcomes = ArrayDeque<(Acknowledgement) -> Unit>()
        /** Set: told at once, inside the send (the driver never does this; the B4 shape at its worst). */
        var duringSend: Acknowledgement? = null
        private var sessionMs = 500L
        val sender = SyntheticEventSender(
            debugBuild = debug,
            nowMs = { now },
            schedule = { d, t -> timers.addLast(d to t) },
            authenticatedReady = { ready },
            sendAcknowledged = { fill, onOutcome ->
                if (!accept) false else {
                    val b = Envelope.newBuilder().setSentSessionMs(sessionMs)
                    fill(b)
                    sent += b.build()
                    sessionMs += 2_000
                    val told = duringSend
                    if (told != null) onOutcome(told) else outcomes.addLast(onOutcome)
                    true
                }
            },
            log = { lines += it },
        )

        /** Tell every waiting outcome callback [outcome], oldest first. */
        fun answer(outcome: Acknowledgement) {
            while (outcomes.isNotEmpty()) outcomes.removeFirst()(outcome)
        }

        fun runTimers() {
            while (timers.isNotEmpty()) {
                val (d, t) = timers.removeFirst()
                now += d
                t()
            }
        }
    }

    @Test
    fun sendsTheSeriesOneAtATimeAndLogsEachSend() {
        val r = Rig()
        assertTrue(r.sender.start(3))
        assertEquals(1, r.sent.size) // the rest wait for the gap
        r.runTimers()
        assertEquals(listOf(1, 2, 3), r.sent.map { it.syntheticEvent.seq })
        assertEquals(listOf(500L, 2_500L, 4_500L), r.sent.map { it.syntheticEvent.sentSessionMs })
        assertEquals(
            listOf("SYNTH queued seq=1 t=1000 session_ms=500", "SYNTH queued seq=2 t=3000 session_ms=2500", "SYNTH queued seq=3 t=5000 session_ms=4500"),
            r.lines.filter { it.startsWith("SYNTH queued") },
        )
        assertTrue("nothing is acknowledged before the Pongs", r.lines.none { it.startsWith("SYNTH acked") })
        r.now += 120
        r.answer(Acknowledgement.ACKNOWLEDGED)
        assertEquals(
            listOf("SYNTH acked seq=1 after_ms=4120", "SYNTH acked seq=2 after_ms=2120", "SYNTH acked seq=3 after_ms=120"),
            r.lines.filter { it.startsWith("SYNTH acked") },
        )
        assertTrue(r.lines.none { it.startsWith("SYNTH sent") || it.startsWith("SYNTH not") })
    }

    @Test
    fun aMissedPongIsLoggedAsNotAcknowledged() {
        val r = Rig()
        assertTrue(r.sender.start(1))
        r.now += 10_000
        r.answer(Acknowledgement.NO_PONG)
        assertEquals(
            listOf("SYNTH queued seq=1 t=1000 session_ms=500", "SYNTH not acknowledged seq=1: no Pong within 10000 ms"),
            r.lines.filter { it.startsWith("SYNTH ") && !it.startsWith("SYNTH series") },
        )
    }

    @Test
    fun aSessionThatEndsDuringTheSendIsLoggedQueuedThenNotAcknowledged() {
        // Device run 20261205-125741 B4: the notification failed inside the send and the session ended before the send
        // returned; the gateway still logged "SYNTH sent". Even an outcome told inside the send is logged after "queued".
        val r = Rig()
        r.duringSend = Acknowledgement.SESSION_ENDED
        assertTrue(r.sender.start(1))
        assertEquals(
            listOf("SYNTH queued seq=1 t=1000 session_ms=500", "SYNTH not acknowledged seq=1: session ended before the Pong"),
            r.lines.filter { it.startsWith("SYNTH ") && !it.startsWith("SYNTH series") },
        )
        assertTrue(r.lines.none { it.startsWith("SYNTH acked") || it.startsWith("SYNTH sent") })
    }

    @Test
    fun aSessionLostAfterTheSendIsLoggedAsNotAcknowledged() {
        // Device run 20261205-125741 B3: the central disconnected 84 ms after the send; no line said the Pong never came.
        val r = Rig()
        assertTrue(r.sender.start(2))
        r.now += 84
        r.answer(Acknowledgement.SESSION_ENDED)
        r.ready = false
        r.runTimers()
        assertEquals(
            listOf(
                "SYNTH queued seq=1 t=1000 session_ms=500",
                "SYNTH not acknowledged seq=1: session ended before the Pong",
                "SYNTH stopped before seq=2: no authenticated READY session",
            ),
            r.lines.filter { it.startsWith("SYNTH ") && !it.startsWith("SYNTH series") },
        )
    }

    @Test
    fun aReleaseBuildRefuses() {
        val r = Rig(debug = false)
        assertFalse(r.sender.start(1))
        assertTrue(r.sent.isEmpty())
        assertEquals(listOf("SYNTH refused: release build"), r.lines)
    }

    @Test
    fun noAuthenticatedSessionRefuses() {
        val r = Rig(ready = false)
        assertFalse(r.sender.start(2))
        assertTrue(r.sent.isEmpty())
        assertEquals(listOf("SYNTH refused: no authenticated READY session"), r.lines)
    }

    @Test
    fun aCountOutsideTheBoundsRefuses() {
        val r = Rig()
        assertFalse(r.sender.start(0))
        assertFalse(r.sender.start(SyntheticEventSender.MAX_EVENTS + 1))
        assertTrue(r.sent.isEmpty())
    }

    @Test
    fun aSessionLostMidSeriesStopsIt() {
        val r = Rig()
        r.sender.start(3)
        r.ready = false
        r.runTimers()
        assertEquals(1, r.sent.size)
        assertTrue(r.lines.contains("SYNTH stopped before seq=2: no authenticated READY session"))
    }

    @Test
    fun aRefusedSendStopsTheSeries() {
        val r = Rig(accept = false)
        assertTrue(r.sender.start(2))
        r.runTimers()
        assertTrue(r.sent.isEmpty())
        assertEquals("SYNTH not sent seq=1: the link refused it", r.lines.last())
    }

    @Test
    fun aNewSeriesSupersedesTheRunningOne() {
        val r = Rig()
        r.sender.start(3)
        r.sender.start(1)
        r.runTimers()
        assertEquals(listOf(1, 1), r.sent.map { it.syntheticEvent.seq })
    }
}
