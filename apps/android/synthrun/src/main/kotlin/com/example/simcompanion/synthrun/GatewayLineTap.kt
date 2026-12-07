package com.example.simcompanion.synthrun

import com.example.simcompanion.protocol.LinkPhase
import com.example.simcompanion.protocol.LinkState

/**
 * The gateway history's whitelist (docs/lab/BAT-1-design.md section 4.2): a line `LinkTestController.log()` logged
 * becomes a typed record when it matches one anchored row here, and is dropped otherwise. A record holds parsed numbers,
 * booleans and fixed words only; the rest of the line (reasons, BLE detail, error text) never enters it. Everything that
 * matches no row is dropped: the pairing confirmation code, CMD lines, envelope dumps, `error: …` text (except the
 * adapter's own), PONG lines, `LK1 HIST …` and the timed series' own `SYNTH series …` lines.
 *
 * The rows are pinned by the shared fixture `tests/fixtures/battery-history/lines.tsv` (side `gw`), which the iPhone's
 * tap (side `ios`, Swift) and the report's schema check read too. Pure: no clock, no I/O.
 */
object GatewayLineTap {
    /** The LinkState names (`:protocol`): the only state words a record may hold. */
    val STATES: List<String> = LinkState.entries.map { it.name }

    /** The link events, as the Kotlin driver prints them (`LinkEvent.toString()`); Swift prints them lowerCamel. */
    val EVENTS: List<String> = listOf(
        "StartDiscovery", "Stop", "Revoked", "PeerFound", "Connected", "Authenticated", "Negotiated", "QualityDropped",
        "QualityRecovered", "LinkLost", "ReconnectSucceeded", "ReconnectExhausted", "Timeout", "Failed",
    )
    val PHASES: List<String> = LinkPhase.entries.map { it.name }

    /** `SYNTH not sent seq=N: <why>` and `SYNTH refused: <why>`: the known reasons as words; anything else is `other`. */
    private val REASONS = mapOf(
        "release build" to "release_build",
        "no authenticated READY session" to "no_ready_session",
        "no LK1 session running" to "no_session",
        "the link refused it" to "link_refused",
    )

    private val S = STATES.joinToString("|")
    private const val N = "\\d{1,9}"
    private const val MS = "\\d{1,15}"

    private val QUEUED = Regex("^SYNTH queued seq=($N) t=($MS) session_ms=(-?$MS)$")
    private val ACKED = Regex("^SYNTH acked seq=($N) after_ms=($MS)$")
    private val NO_PONG = Regex("^SYNTH not acknowledged seq=($N): no Pong by the probe deadline \\(after_ms=($MS)\\)$")
    private val ENDED = Regex("^SYNTH not acknowledged seq=($N): session ended before the Pong$")
    private val NOT_SENT = Regex(
        "^SYNTH not sent seq=($N): (release build|no authenticated READY session|no LK1 session running|the link refused it)$",
    )
    private val ADB_SERIES = Regex("^SYNTH series of ($N) events, \\d{1,9} ms apart$")
    private val REFUSED = Regex("^SYNTH (?:refused|stopped before seq=($N)): (.*)$")
    private val COUNT_OUT_OF_RANGE = Regex("^count -?\\d{1,12} outside 1\\.\\.\\d{1,9}$")

    private val STATE = Regex("^LK1 state ($S)$")
    private val TRANSITION = Regex(
        "^LK1 ($S) -> ($S) on ([A-Za-z]{1,40})(?:\\((?:phase=([A-Z]{1,20})|SimCompanionProtocol\\.LinkPhase\\.([a-z]{1,20}))\\))?$",
    )
    private val READY = Regex("^LK1 READY v\\d{1,4}\\.\\d{1,4} send_limit=\\d{1,9} B (authenticated|UNAUTHENTICATED) session=($N)$")
    private val HANDSHAKE = Regex("^LK1 Noise (PAIRING|RECONNECT) (as|confirmed as) (initiator|responder)(?::.*)?$")
    private val HANDSHAKE_FAILED = Regex("^LK1 handshake failed: ")
    private val TIMER_LATE = Regex("^LK1 ($S|refresh) timer ran ($MS) ms late(?:: .*)?$")
    private val LIMIT_LATE = Regex("^LK1 (CONNECTING|AUTHENTICATING|NEGOTIATING) limit fired ($MS) ms late$")
    private val RECONNECT_LIMIT_LATE = Regex("^LK1 reconnect attempt ($N): (GATT setup limit|back-off timer) fired ($MS) ms late$")
    private val RECONNECT_TIMER_LATE = Regex("^LK1 reconnect attempt ($N): timer ran ($MS) ms late(?:: .*)?$")
    private val PROBE_LATE = Regex("^LK1 probe deadline ran ($MS) ms late(?:: .*)?$")
    private val QUALITY_DROPPED = Regex("^LK1 no Pong within \\d{1,9} ms: link quality dropped$")
    private const val QUALITY_RECOVERED = "LK1 record received: link quality recovered"
    private val IDLE_PAUSE = Regex("^LK1 waiting for a new connection in ($MS) ms \\(failure ($N) in a row\\)$")
    private val RECONNECT_ATTEMPT = Regex("^LK1 reconnect attempt ($N)/\\d{1,9} in ($MS) ms$")
    private val CENTRAL = Regex("^central (connected|disconnected)\\b")
    private val CCCD = Regex("^notifications (enabled|disabled)(?: \\(($MS) ms after the central connected\\))?$")
    private val ADAPTER_OFF = Regex("^adapter off: link lost, GATT server closed \\(central=(yes|no)\\)$")
    private val ADAPTER_FAILED = Regex("^(?:error: )?adapter on: GATT server not opened")

    /** The record for [line], or null when the whitelist drops it. */
    fun parse(line: String): Rec? = when {
        line.startsWith("SYNTH ") -> synth(line)
        line.startsWith("LK1 ") -> link(line)
        else -> controller(line)
    }

    private fun synth(line: String): Rec? {
        QUEUED.matchEntire(line)?.let { m ->
            return Rec("send", "seq" to m.long(1), "res" to "queued", "gw_t" to m.long(2), "session_ms" to m.long(3))
        }
        ACKED.matchEntire(line)?.let { m -> return Rec("ack", "seq" to m.long(1), "res" to "acked", "after_ms" to m.long(2)) }
        NO_PONG.matchEntire(line)?.let { m -> return Rec("ack", "seq" to m.long(1), "res" to "no_pong", "after_ms" to m.long(2)) }
        ENDED.matchEntire(line)?.let { m -> return Rec("ack", "seq" to m.long(1), "res" to "ended") }
        NOT_SENT.matchEntire(line)?.let { m ->
            return Rec("send", "seq" to m.long(1), "res" to "refused", "why" to REASONS.getValue(m.groupValues[2]))
        }
        ADB_SERIES.matchEntire(line)?.let { m -> return Rec("adb_series", "count" to m.long(1)) }
        REFUSED.matchEntire(line)?.let { m ->
            val text = m.groupValues[2]
            val why = REASONS[text] ?: if (COUNT_OUT_OF_RANGE.matches(text)) "count_out_of_range" else "other"
            val seq = m.groups[1]?.value?.toLong()
            return if (seq != null) Rec("send", "seq" to seq, "res" to "refused", "why" to why) else Rec("send", "res" to "refused", "why" to why)
        }
        return null
    }

    private fun link(line: String): Rec? {
        linkCommon(line)?.let { return it }
        READY.matchEntire(line)?.let { m -> return ready(m.groupValues[1], m.long(2)) }
        IDLE_PAUSE.matchEntire(line)?.let { m -> return linkRec("idle_pause", "ms" to m.long(1), "n" to m.long(2)) }
        if (line.startsWith("LK1 idle pause ended (")) return linkRec("idle_pause_end")
        return null
    }

    /**
     * The link rows both phones share (the iPhone's tap has the same rows, in Swift): state, transition, handshake, the
     * late-timer forms of main (`timer ran`) and of F12 (`limit fired`, `reconnect attempt n: … fired`), the probe's
     * lateness, link quality and the reconnect attempts.
     */
    fun linkCommon(line: String): Rec? {
        STATE.matchEntire(line)?.let { m -> return linkRec("state", "state" to m.groupValues[1]) }
        TRANSITION.matchEntire(line)?.let { m -> return transition(m) }
        HANDSHAKE.matchEntire(line)?.let { m ->
            return linkRec(
                "handshake", "mode" to m.groupValues[1], "role" to m.groupValues[3], "confirmed" to (m.groupValues[2] == "confirmed as"),
            )
        }
        if (HANDSHAKE_FAILED.containsMatchIn(line)) return linkRec("handshake_failed")
        TIMER_LATE.matchEntire(line)?.let { m -> return linkRec("timer_late", "what" to m.groupValues[1], "late_ms" to m.long(2)) }
        LIMIT_LATE.matchEntire(line)?.let { m -> return linkRec("limit_late", "what" to m.groupValues[1], "late_ms" to m.long(2)) }
        RECONNECT_LIMIT_LATE.matchEntire(line)?.let { m ->
            val what = if (m.groupValues[2] == "GATT setup limit") "gatt_setup" else "backoff"
            return linkRec("limit_late", "what" to what, "n" to m.long(1), "late_ms" to m.long(3))
        }
        RECONNECT_TIMER_LATE.matchEntire(line)?.let { m ->
            return linkRec("timer_late", "what" to "reconnect", "n" to m.long(1), "late_ms" to m.long(2))
        }
        PROBE_LATE.matchEntire(line)?.let { m -> return linkRec("probe_late", "late_ms" to m.long(1)) }
        if (QUALITY_DROPPED.matches(line)) return linkRec("quality_dropped")
        if (line == QUALITY_RECOVERED) return linkRec("quality_recovered")
        RECONNECT_ATTEMPT.matchEntire(line)?.let { m -> return linkRec("reconnect_attempt", "n" to m.long(1), "ms" to m.long(2)) }
        return null
    }

    private fun controller(line: String): Rec? {
        CENTRAL.find(line)?.let { m -> return linkRec(if (m.groupValues[1] == "connected") "central_on" else "central_off") }
        CCCD.matchEntire(line)?.let { m ->
            val ev = if (m.groupValues[1] == "enabled") "cccd_on" else "cccd_off"
            val after = m.groups[2]?.value?.toLong()
            return if (after != null) linkRec(ev, "after_ms" to after) else linkRec(ev)
        }
        if (line == "advertising service") return linkRec("adv_on")
        if (line.startsWith("advertising not started: ")) return linkRec("adv_failed")
        ADAPTER_OFF.matchEntire(line)?.let { m -> return linkRec("adapter_off", "central" to (m.groupValues[1] == "yes")) }
        if (line.startsWith("adapter on: GATT server opened again")) return linkRec("adapter_on")
        if (ADAPTER_FAILED.containsMatchIn(line)) return linkRec("adapter_failed")
        if (line.startsWith("start: GATT server, LK1 session")) return linkRec("session_start")
        if (line == "stopped") return linkRec("session_stop")
        if (line.startsWith("start: after boot skipped")) return linkRec("boot_skip")
        if (line.startsWith("start: after boot")) return linkRec("boot_start")
        return null
    }

    private fun ready(auth: String, n: Long): Rec =
        linkRec("ready", "auth" to if (auth == "authenticated") "authenticated" else "unauthenticated", "n" to n)

    private fun transition(m: MatchResult): Rec? {
        val raw = m.groupValues[3]
        val on = raw.replaceFirstChar { it.uppercaseChar() }
        if (on !in EVENTS) return null
        val phase = m.groups[4]?.value ?: m.groups[5]?.value?.uppercase()
        if ((on == "Failed") != (phase != null)) return null
        if (phase != null && phase !in PHASES) return null
        val base = listOf<Pair<String, Any?>>("ev" to "transition", "from" to m.groupValues[1], "to" to m.groupValues[2], "on" to on)
        return Rec("link", if (phase != null) base + ("phase" to phase) else base)
    }

    private fun linkRec(ev: String, vararg fields: Pair<String, Any?>): Rec = Rec("link", listOf<Pair<String, Any?>>("ev" to ev) + fields)

    private fun MatchResult.long(group: Int): Long = groupValues[group].toLong()
}
