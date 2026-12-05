package com.example.simcompanion.gateway.link

import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.SyntheticEvent

/**
 * Debug-only synthetic test events for the background / lock-screen device runs (ADR-0009 decision 8, MESSAGES.md
 * §10a). Triggered from adb (`--ei sc_synthetic_event N` on the running activity); refused in release builds and
 * without an authenticated READY session. Sends N `synthetic_event` records one at a time, [gapMs] apart, each with
 * `LinkDriver.sendAcknowledged` (the event, then a probe Ping whose Pong must come within `probe_reply_ms`), and logs
 * `SYNTH sent seq=… t=… session_ms=…` (t: the gateway's elapsedRealtime in ms). No user data; never an SMS or a call.
 *
 * Pure: time, scheduling and sending are injected (runs on the link Handler thread in the app).
 */
class SyntheticEventSender(
    private val debugBuild: Boolean,
    private val nowMs: () -> Long,
    private val schedule: (delayMs: Long, task: () -> Unit) -> Unit,
    /** True while the session is READY (or DEGRADED) and authenticated. */
    private val authenticatedReady: () -> Boolean,
    /** `LinkDriver.sendAcknowledged` on the CONTROL channel. */
    private val sendAcknowledged: ((Envelope.Builder) -> Unit) -> Boolean,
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

    private fun sendNext(series: Int, seq: Int, count: Int) {
        if (series != run) return
        if (!authenticatedReady()) {
            log("SYNTH stopped before seq=$seq: no authenticated READY session")
            return
        }
        var sessionMs = -1L
        val ok = sendAcknowledged { e ->
            sessionMs = e.sentSessionMs
            e.setSyntheticEvent(SyntheticEvent.newBuilder().setSeq(seq).setSentSessionMs(e.sentSessionMs))
        }
        if (!ok) {
            log("SYNTH not sent seq=$seq: the link refused it")
            return
        }
        log("SYNTH sent seq=$seq t=${nowMs()} session_ms=$sessionMs")
        if (seq < count) schedule(gapMs) { sendNext(series, seq + 1, count) }
    }
}
