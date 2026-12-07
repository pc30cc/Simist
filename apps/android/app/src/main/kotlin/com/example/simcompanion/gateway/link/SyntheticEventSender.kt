package com.example.simcompanion.gateway.link

import com.example.simcompanion.protocol.LinkDriver
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.SyntheticEvent

/**
 * Debug-only synthetic test events for the background / lock-screen device runs (ADR-0009 decision 8, MESSAGES.md
 * §10a). Triggered from adb (`--ei sc_synthetic_event N` on the running activity); refused in release builds and
 * without an authenticated READY session. Sends N `synthetic_event` records one at a time, [gapMs] apart, each with
 * `LinkDriver.sendAcknowledged` (the event, then a probe Ping whose Pong must come within `probe_reply_ms`), and logs
 * `SYNTH queued seq=… t=… session_ms=…` (t: the gateway's elapsedRealtime in ms) once the link took the record, then
 * its outcome: `SYNTH acked seq=… after_ms=…` when the probe's Pong came, `SYNTH not acknowledged seq=…: no Pong by the
 * probe deadline (after_ms=…)` or `SYNTH not acknowledged seq=…: session ended before the Pong`. after_ms is the time
 * since this event was queued. The driver expires every waiting probe when the oldest one's deadline passes, so in a
 * series a later event's missed Pong is reported after less than `probe_reply_ms` (seq=2 and 3 of a 2 s series after
 * 8 s and 6 s), which the first form of this line ("no Pong within 10000 ms") misstated. A Pong shows only that
 * the iPhone's link received the record, not that its app showed anything. "Queued" was "sent" before device run
 * 20261205-125741: in B4 that line followed a failed notification for an event that never left the phone, and in B3
 * nothing showed that a sent event's acknowledgement never came. No user data; never an SMS or a call.
 *
 * [sendOne] sends one event of the BAT-1 timed series (its alarm, owner decision D26) with the series' seq (1000·id + k):
 * the same checks, record, probe and lines as one event of [start], refused as `SYNTH not sent seq=N: release build` or
 * `…: no authenticated READY session` (never sent again), and it never touches an adb series (nothing superseded,
 * nothing chained or scheduled).
 *
 * Pure: time, scheduling and sending are injected (runs on the link Handler thread in the app).
 */
class SyntheticEventSender(
    private val debugBuild: Boolean,
    private val nowMs: () -> Long,
    private val schedule: (delayMs: Long, task: () -> Unit) -> Unit,
    /** True while the session is READY (or DEGRADED) and authenticated. */
    private val authenticatedReady: () -> Boolean,
    /** `LinkDriver.sendAcknowledged` on the CONTROL channel, with its outcome callback. */
    private val sendAcknowledged: ((Envelope.Builder) -> Unit, (LinkDriver.Acknowledgement) -> Unit) -> Boolean,
    private val log: (String) -> Unit,
    private val gapMs: Long = GAP_MS,
) {
    companion object {
        const val GAP_MS = 2_000L
        const val MAX_EVENTS = 100
    }

    private var run = 0

    /** Starts a new series of [count] events (an earlier series still running is superseded). False when refused. */
    fun start(count: Int): Boolean {
        if (!debugBuild) {
            log("SYNTH refused: release build")
            return false
        }
        if (count !in 1..MAX_EVENTS) {
            log("SYNTH refused: count $count outside 1..$MAX_EVENTS")
            return false
        }
        if (!authenticatedReady()) {
            log("SYNTH refused: no authenticated READY session")
            return false
        }
        val series = ++run
        log("SYNTH series of $count events, ${gapMs} ms apart")
        sendNext(series, 1, count)
        return true
    }

    /** One event of the timed series with its [seq]; false when refused (logged with its seq) or the link refused it. */
    fun sendOne(seq: Int): Boolean {
        if (!debugBuild) {
            log("SYNTH not sent seq=$seq: release build")
            return false
        }
        if (!authenticatedReady()) {
            log("SYNTH not sent seq=$seq: no authenticated READY session")
            return false
        }
        return sendEvent(seq)
    }

    private fun sendNext(series: Int, seq: Int, count: Int) {
        if (series != run) return
        if (!authenticatedReady()) {
            log("SYNTH stopped before seq=$seq: no authenticated READY session")
            return
        }
        if (sendEvent(seq) && seq < count) schedule(gapMs) { sendNext(series, seq + 1, count) }
    }

    /** Sends event [seq] and logs `SYNTH queued …` then its outcome, or `SYNTH not sent seq=…: the link refused it`. */
    private fun sendEvent(seq: Int): Boolean {
        var sessionMs = -1L
        // The outcome is logged after the "queued" line even if it were reported inside the send (the driver never does).
        var queuedAt: Long? = null
        var early: LinkDriver.Acknowledgement? = null
        val ok = sendAcknowledged({ e ->
            sessionMs = e.sentSessionMs
            e.setSyntheticEvent(SyntheticEvent.newBuilder().setSeq(seq).setSentSessionMs(e.sentSessionMs))
        }) { outcome ->
            val at = queuedAt
            if (at == null) early = outcome else logOutcome(seq, at, outcome)
        }
        if (!ok) {
            log("SYNTH not sent seq=$seq: the link refused it")
            return false
        }
        val at = nowMs()
        log("SYNTH queued seq=$seq t=$at session_ms=$sessionMs")
        queuedAt = at
        early?.let { logOutcome(seq, at, it) }
        return true
    }

    private fun logOutcome(seq: Int, queuedAt: Long, outcome: LinkDriver.Acknowledgement) = log(
        when (outcome) {
            LinkDriver.Acknowledgement.ACKNOWLEDGED -> "SYNTH acked seq=$seq after_ms=${nowMs() - queuedAt}"
            LinkDriver.Acknowledgement.NO_PONG -> "SYNTH not acknowledged seq=$seq: no Pong by the probe deadline (after_ms=${nowMs() - queuedAt})"
            LinkDriver.Acknowledgement.SESSION_ENDED -> "SYNTH not acknowledged seq=$seq: session ended before the Pong"
        },
    )
}
