package com.example.simcompanion.gateway.link

import com.example.simcompanion.protocol.v1.Envelope
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** ADR-0009 decision 8: debug-only synthetic events, one at a time, each sent with the acknowledging probe. */
class SyntheticEventSenderTest {
    private class Rig(debug: Boolean = true, var ready: Boolean = true, var accept: Boolean = true) {
        var now = 1_000L
        val timers = ArrayDeque<Pair<Long, () -> Unit>>()
        val sent = mutableListOf<Envelope>()
        val lines = mutableListOf<String>()
        private var sessionMs = 500L
        val sender = SyntheticEventSender(
            debugBuild = debug,
            nowMs = { now },
            schedule = { d, t -> timers.addLast(d to t) },
            authenticatedReady = { ready },
            sendAcknowledged = { fill ->
                if (!accept) false else {
                    val b = Envelope.newBuilder().setSentSessionMs(sessionMs)
                    fill(b)
                    sent += b.build()
                    sessionMs += 2_000
                    true
                }
            },
            log = { lines += it },
        )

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
            listOf("SYNTH sent seq=1 t=1000 session_ms=500", "SYNTH sent seq=2 t=3000 session_ms=2500", "SYNTH sent seq=3 t=5000 session_ms=4500"),
            r.lines.filter { it.startsWith("SYNTH sent") },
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
