package com.example.simcompanion.synthrun

/**
 * The one alarm of the timed series: an exact allow-while-idle `ELAPSED_REALTIME_WAKEUP` alarm (the debug app:
 * `AlarmManager.setExactAndAllowWhileIdle` with one fixed request code, so a new one replaces the pending one). There
 * is no inexact form: while [exactAllowed] is false the series sets nothing.
 */
interface AlarmPort {
    /** `AlarmManager.canScheduleExactAlarms()`: false while "Alarms & reminders" is off for the app. */
    fun exactAllowed(): Boolean

    /** Sets the pending alarm (replacing any) for event [index] of series [series] at [atElapsedMs]. May throw SecurityException. */
    fun set(atElapsedMs: Long, series: Int, index: Int)

    /** Cancels the pending alarm, if any. */
    fun cancel()
}

/**
 * Hands one synthetic event to the link (the debug app: the controller posts `sendOne(seq)` to the link thread). [done]
 * runs once `sendOne` has returned there (also when it threw): the event and its probe were handed to the transport, or
 * the link refused it. False when this process has no link thread: nothing was posted and [done] never runs.
 */
fun interface SendPort {
    fun sendOne(seq: Int, done: () -> Unit): Boolean
}

/** The alarm broadcast's own wake (the receiver's `goAsync()`); [release] finishes it. */
fun interface Wake {
    fun release()
}

/** Runs [task] after [delayMs] on the series' thread (the main thread's Handler in the app): the wake's guard. */
fun interface Timer {
    fun after(delayMs: Long, task: () -> Unit)
}

/** The system state changes the series records while it is active (`power{ev}`, BAT-1 design 4.2). */
enum class PowerEvent(val word: String) {
    SCREEN_ON("screen_on"), SCREEN_OFF("screen_off"), PLUG_ON("plug_on"), PLUG_OFF("plug_off"), DEEP_ON("deep_on"),
    DEEP_OFF("deep_off"), LIGHT_ON("light_on"), LIGHT_OFF("light_off"), SAVER_ON("saver_on"), SAVER_OFF("saver_off"),
}

/**
 * The BAT-1 timed series (docs/lab/BAT-1-design.md sections 3.1-3.3, ADR-0009 decision 8a; owner decision D26), debug
 * builds only. Armed once from adb before the cables come out ([arm]); each planned event is fired by one exact
 * allow-while-idle alarm ([onAlarm]), which wakes the gateway's CPU for that event only, as an arriving SMS would.
 *
 * - **The wake** is the alarm broadcast's own ([Wake]). It is released once, after the event was handed to the link
 *   ([SendPort]'s done: `sendOne` returned on the link thread) and after this fire's own steps; never for the probe's
 *   Pong. A 5 s guard releases it if the hand-off never comes, and records `guard`.
 * - **The next alarm** is set at the fire, from the fire's actual time plus the gap, never from the hand-off or the
 *   outcome: every silence on the gateway's clock is at least its gap, and a lost Pong or a busy link never stalls the
 *   plan. Only one alarm is ever pending.
 * - **A refused event** (no link thread, no authenticated READY session) is recorded as refused, never sent again; the
 *   series goes on.
 * - **Never inexact:** the arm is refused while exact alarms are not allowed, and a series whose next alarm cannot be
 *   exact ends (`exact_not_allowed`).
 * - Between events it sends nothing, holds no wake and sets nothing but the one alarm. It never starts, stops or
 *   restarts a session, never advertises or connects, and changes no link timer or rule: [SendPort] only hands the
 *   event to a session that already runs. It is not a keepalive.
 *
 * Records (through [recorder], so `proc` comes first and a `send` with a seq gets its `pw`): `arm`, `fire`, `next`, `end`,
 * `stale`, `guard`, `power`, the refusal `send{res:"refused", why:"no_session"}` when no link thread runs, and
 * `proc{why:"alarm"}` when an alarm started the process. The event's `send` and `ack` come from the tapped `SYNTH …`
 * lines of the send. Its own lines go to [log] (the app: `Log.i` past the controller's `log()`, so they are never
 * tapped): `SYNTH series armed|refused|fire|next|end|alarm ignored|wake released|stop …`, and `SYNTH not sent seq=N: no
 * LK1 session running` for the refusal it records itself.
 *
 * Every step runs under [recorder]'s lock. Pure: clock, alarm, link, state file, guard timer and observers are ports.
 */
class SyntheticSeries(
    private val recorder: GatewayRunRecorder,
    private val alarms: AlarmPort,
    private val send: SendPort,
    private val states: SeriesStateStore,
    private val link: () -> LinkFacts,
    private val clock: RunClock,
    private val guard: Timer,
    /** `BuildConfig.DEBUG`: a release build arms nothing (it has no series at all; this is the second check). */
    private val debugBuild: Boolean,
    /** Registers (true) or unregisters (false) the system observers that feed [onPower]; the app's context receivers. */
    private val observers: (Boolean) -> Unit,
    private val log: (String) -> Unit,
) {
    private var bootChecked = false

    init {
        recorder.afterFirstProc = { checkRestart() }
    }

    /** Why an arm was refused: the log text and the `arm.refused` word. */
    enum class Refusal(val text: String, val word: String) {
        RELEASE("release build", "release_build"),
        PLAN("plan invalid", "plan_invalid"),
        NO_SESSION("no LK1 session running", "no_session"),
        NO_READY("no authenticated READY session", "no_ready_session"),
        NOT_EXACT("exact alarms not allowed", "exact_not_allowed"),
    }

    /**
     * `--es sc_synthetic_series "<plan>"` (once per launch). Refused, logged `SYNTH series refused: <why>` and recorded
     * as `arm{refused}` (nothing else changes) in a release build, for an invalid plan, without a running LK1 session,
     * without an authenticated READY session, or while exact alarms are not allowed. Otherwise: an active series ends
     * (`superseded`) and its alarm is cancelled, the history starts a new file (one previous kept), `proc` and `arm` are
     * written, the observers are registered, the state is saved and alarm 1 is set at arm + settle. True when armed.
     */
    fun arm(planText: String?): Boolean {
        synchronized(recorder) {
            checkRestart()
            val parsed = SeriesPlan.parse(planText)
            val facts = link()
            val exact = alarms.exactAllowed()
            val old = states.load()
            val id = 1 + ((old?.id ?: 0) % 99)
            val plan = when (parsed) {
                is SeriesPlan.Parsed.Ok -> parsed.plan
                is SeriesPlan.Parsed.Refused -> null
            }
            val refusal = when {
                !debugBuild -> Refusal.RELEASE
                plan == null -> Refusal.PLAN
                !facts.session -> Refusal.NO_SESSION
                !facts.authenticatedReady -> Refusal.NO_READY
                !exact -> Refusal.NOT_EXACT
                else -> null
            }
            if (refusal != null || plan == null) {
                val r = refusal ?: Refusal.PLAN
                val why = if (parsed is SeriesPlan.Parsed.Refused && r == Refusal.PLAN) "${r.text} (${parsed.why.word})" else r.text
                log("SYNTH series refused: $why")
                recorder.record(armRecord(id, plan, exact, r.word, facts))
                return false
            }
            if (old != null && old.active) {
                alarms.cancel()
                states.save(old.copy(active = false))
                end(old.id, "superseded", "superseded")
            }
            recorder.rotate()
            val t = clock.elapsedMs()
            val w = clock.wallMs()
            recorder.record(armRecord(id, plan, true, null, facts))
            observers(true)
            val first = t + plan.settleS * 1000L
            val state = SeriesState(id, plan, next = 1, nextT = first, active = true, armedT = t, bootW = w - t, lastT = t)
            states.save(state)
            if (!setAlarm(state, first, 1)) return false
            log("SYNTH series armed id=$id events=${plan.count} first_in_ms=${plan.settleS * 1000L} exact=yes")
            return true
        }
    }

    /** `--ez sc_synthetic_series_stop true` (once per launch): an active series ends (`stopped`) and its alarm is cancelled. */
    fun stop() {
        synchronized(recorder) {
            checkRestart()
            val st = states.load()
            if (st == null || !st.active) {
                log("SYNTH series stop: no series active")
                return
            }
            alarms.cancel()
            states.save(st.copy(active = false))
            end(st.id, "stopped", "stopped")
        }
    }

    /**
     * Event [index] of series [series], from its alarm (the receiver, main thread). [wake] is released once: after the
     * event was handed to the link and this fire's steps are done, or by the 5 s guard. An alarm that does not match the
     * active series' next event sends nothing (`stale`). A step that throws releases the wake before the exception goes on.
     */
    fun onAlarm(series: Int, index: Int, wake: Wake) {
        val hold = WakeHold(wake)
        try {
            synchronized(recorder) { fire(series, index, hold) }
        } catch (e: RuntimeException) {
            hold.release()
            throw e
        } finally {
            hold.endOfFire()
        }
    }

    private fun fire(series: Int, index: Int, hold: WakeHold) {
        checkRestart("alarm")
        // The active series' next event, or null: any other alarm is stale.
        val st = states.load()?.takeIf { it.active && it.id == series && it.next == index }
        if (st == null) {
            recorder.record(Rec("stale", "series" to series.toLong(), "index" to index.toLong()), "alarm")
            log("SYNTH series alarm ignored: not the current series")
            hold.release()
            return
        }
        val seq = SEQ_PER_SERIES * st.id + index
        val t = clock.elapsedMs()
        val late = t - st.nextT
        recorder.record(
            Rec("fire", "series" to st.id.toLong(), "seq" to seq.toLong(), "planned_t" to st.nextT, "late_ms" to late), "alarm",
        )
        log("SYNTH series fire id=${st.id} seq=$seq late_ms=$late")
        observers(true) // again in a process the alarm started (context receivers end with their process)
        guard.after(GUARD_MS) { onGuard(hold, seq) }
        val posted = handOff(seq, hold)
        if (!posted) refuseNoSession(seq, hold)
        // The next alarm now, from this fire's time: never from the hand-off or the outcome.
        scheduleNext(st, index, t)
    }

    /** Posts the send to the link thread; the wake is released once sendOne has returned there. */
    private fun handOff(seq: Int, hold: WakeHold): Boolean =
        try {
            send.sendOne(seq) { hold.release() }
        } catch (e: RuntimeException) {
            false
        }

    /** No link thread in this process: the event is refused and recorded, never sent later; the series goes on. */
    private fun refuseNoSession(seq: Int, hold: WakeHold) {
        log("SYNTH not sent seq=$seq: no LK1 session running")
        recorder.record(Rec("send", "seq" to seq.toLong(), "res" to "refused", "why" to "no_session"), "alarm")
        hold.release()
    }

    private fun scheduleNext(st: SeriesState, index: Int, t: Long) {
        if (index >= st.plan.count) {
            states.save(st.copy(next = index + 1, active = false, lastT = t))
            end(st.id, "done", "done")
            return
        }
        val gapMs = st.plan.gapsS[index - 1] * 1000L
        val at = t + gapMs
        val next = st.copy(next = index + 1, nextT = at, lastT = t)
        states.save(next)
        if (!setAlarm(next, at, index + 1)) return
        val seq = SEQ_PER_SERIES * st.id + index + 1
        recorder.record(Rec("next", "seq" to seq.toLong(), "in_ms" to gapMs))
        log("SYNTH series next id=${st.id} seq=$seq in_ms=$gapMs")
    }

    /** Sets the one exact alarm; never an inexact one: without exact alarms the series ends. False when it ended. */
    private fun setAlarm(state: SeriesState, at: Long, index: Int): Boolean {
        val set = alarms.exactAllowed() && try {
            alarms.set(at, state.id, index)
            true
        } catch (e: SecurityException) {
            false
        }
        if (set) return true
        states.save(state.copy(active = false))
        end(state.id, "exact_not_allowed", "exact alarms not allowed")
        return false
    }

    private fun onGuard(hold: WakeHold, seq: Int) {
        synchronized(recorder) {
            if (hold.released) return
            recorder.record(Rec("guard", "seq" to seq.toLong()))
            log("SYNTH series wake released by its 5 s guard")
            hold.release()
        }
    }

    /** A system state change while a series is active (the app's context-registered observers). */
    fun onPower(ev: PowerEvent) {
        synchronized(recorder) { recorder.record(Rec("power", "ev" to ev.word)) }
    }

    /**
     * Once per process, at its first record: an active series whose state shows an earlier boot (this process's
     * elapsedRealtime below the state's last one, or the boot's wall time off by more than 60 s) ends
     * (`gateway_restarted`): a reboot clears every alarm.
     */
    private fun checkRestart(procWhy: String = "first") {
        synchronized(recorder) {
            if (bootChecked) return
            bootChecked = true
            val st = states.load() ?: return
            if (!st.active) return
            val t = clock.elapsedMs()
            val bootW = clock.wallMs() - t
            if (t >= st.lastT && kotlin.math.abs(bootW - st.bootW) <= RESTART_WALL_MS) return
            states.save(st.copy(active = false))
            alarms.cancel()
            recorder.record(Rec("end", "series" to st.id.toLong(), "why" to "gateway_restarted"), procWhy)
            log("SYNTH series end id=${st.id}: gateway restarted")
            observers(false)
        }
    }

    private fun end(id: Int, why: String, text: String) {
        recorder.record(Rec("end", "series" to id.toLong(), "why" to why))
        log("SYNTH series end id=$id: $text")
        observers(false)
    }

    private fun armRecord(id: Int, plan: SeriesPlan?, exact: Boolean, refused: String?, f: LinkFacts) = Rec(
        "arm", "series" to id.toLong(), "settle_s" to (plan?.settleS ?: 0), "gaps_s" to (plan?.gapsS ?: emptyList<Int>()),
        "exact" to exact, "refused" to refused, "phase" to f.phase, "state" to (f.state ?: "none"), "ready_n" to f.readyN,
        "auth" to f.auth,
    )

    /**
     * The fire's wake, released at most once. A release asked for during the fire (an event refused at once, a link
     * thread that returned first) waits for the fire's end, so the next alarm is always set before the CPU may sleep.
     */
    private class WakeHold(private val wake: Wake) {
        private var inFire = true
        private var asked = false

        @Volatile
        var released = false
            private set

        @Synchronized
        fun release() {
            asked = true
            if (!inFire) finish()
        }

        @Synchronized
        fun endOfFire() {
            inFire = false
            if (asked) finish()
        }

        private fun finish() {
            if (released) return
            released = true
            wake.release()
        }
    }

    companion object {
        /** seq = 1000·id + k (MESSAGES.md 10a): series 2's third event is 2003; adb events stay 1…N. */
        const val SEQ_PER_SERIES = 1000
        const val GUARD_MS = 5_000L
        const val RESTART_WALL_MS = 60_000L
    }
}
