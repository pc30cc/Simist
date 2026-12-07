package com.example.simcompanion.synthrun

/**
 * The gateway's link facts for a `begin` or `arm` record (the debug app maps the controller's snapshot to this; this
 * module has no app types). [phase]: the link test's phase word, [state]: a LinkState name or null without a session,
 * [readyN]: the per-process READY counter, [auth]: how the running test authenticates (a word), [session]: an LK1
 * session runs (the timed series' arm needs one).
 */
data class LinkFacts(val phase: String, val state: String?, val readyN: Int, val auth: String, val session: Boolean = false) {
    /** READY (or DEGRADED) in a session that authenticates: the only time the timed series arms (BAT-1 design 3.3). */
    val authenticatedReady: Boolean get() = session && auth != "NONE" && (state == "READY" || state == "DEGRADED")
}

/**
 * The gateway's debug history recorder (BAT-1 design section 4.2). It observes only:
 * - [onLogLine]: each line `LinkTestController.log()` logs; [GatewayLineTap] keeps the whitelisted ones as records, the
 *   rest is dropped. The first record of a process in a file is preceded by `proc{why:"first", vc, boot_w}`.
 * - after each tapped `send` with a seq (queued or refused), the power and debugger facts as `pw{seq, …}`, read on
 *   [background] (never on the calling thread, the link thread: those reads are binder calls) and appended there.
 * - [newHistory]: the debug launch extra `sc_synthetic_history_new` (DebugSyntheticRun.onLaunch): the file is rotated
 *   (one previous generation kept) and the new one starts with `begin{why:"adb", phase, state, ready_n, auth}`.
 *
 * - [record]: a record the timed series ([SyntheticSeries]) writes itself, with the same `proc` and `pw` rules; [rotate]:
 *   the series' arm starts a new file without a `begin`.
 *
 * It sends nothing, starts or stops nothing and changes no timer, rule or key: every record is written after the line was
 * logged, by the caller's thread (one write, no fsync). [log] logs this recorder's own lines (`SYNTH history new prev=N`,
 * `SYNTH history new failed (the file was not rotated)`) past the tap, so they never become records. The series locks
 * this object for each of its steps, so a step's records are never interleaved with another step's.
 */
class GatewayRunRecorder(
    private val history: RunHistory,
    private val power: PowerPort,
    private val background: (Runnable) -> Unit,
    private val versionCode: Long,
    private val clock: RunClock,
    private val linkFacts: () -> LinkFacts,
    private val log: (String) -> Unit,
) {
    private var procWritten = false
    private var processSeen = false

    /**
     * Runs once per process, right after its first `proc` record (the timed series' restart check, BAT-1 3.3: the first
     * record after a reboot ends a series that was active). Its own records go through [record].
     */
    @Volatile
    var afterFirstProc: (() -> Unit)? = null

    fun onLogLine(line: String) {
        val rec = GatewayLineTap.parse(line) ?: return
        record(rec)
    }

    /**
     * Appends [rec] after this process's `proc` record, whose `why` is [procWhy] when [rec] is the process's first record
     * in this file (`alarm` when the series' alarm started the process). A `send` with a seq gets its `pw`, read on
     * [background], as a tapped one does.
     */
    fun record(rec: Rec, procWhy: String = "first") {
        synchronized(this) {
            writeProcOnce(procWhy)
            history.append(rec)
        }
        val seq = rec.long("seq")
        if (rec.kind == "send" && seq != null) {
            background(Runnable {
                // A failed read leaves the event without its pw record (the report lists it); it never ends the thread.
                val facts = try { power.facts() } catch (e: RuntimeException) { null }
                if (facts != null) history.append(facts.record(seq))
            })
        }
    }

    /**
     * Starts a new history file; the previous file's record count, or null when the file could not be rotated: the
     * current file then goes on and gets no `begin` (logged `SYNTH history new failed (the file was not rotated)`).
     */
    fun newHistory(): Int? {
        val previous: Int?
        synchronized(this) {
            previous = history.rotate()
            if (previous != null) {
                procWritten = false
                val f = linkFacts()
                history.append(
                    Rec("begin", "why" to "adb", "phase" to f.phase, "state" to (f.state ?: "none"), "ready_n" to f.readyN, "auth" to f.auth),
                )
                writeProcOnce()
            }
        }
        log(if (previous != null) "SYNTH history new prev=$previous" else "SYNTH history new failed (the file was not rotated)")
        return previous
    }

    /**
     * The series' arm: a new file without a `begin` (its `proc` and `arm` records begin it); the previous file's record
     * count, or null when the file could not be rotated (the current file goes on). Logged as [newHistory] logs.
     */
    fun rotate(): Int? {
        val previous: Int?
        synchronized(this) {
            previous = history.rotate()
            if (previous != null) procWritten = false
        }
        log(if (previous != null) "SYNTH history new prev=$previous" else "SYNTH history new failed (the file was not rotated)")
        return previous
    }

    private fun writeProcOnce(why: String = "first") {
        if (procWritten) return
        procWritten = true
        history.append(Rec("proc", "why" to why, "vc" to versionCode, "boot_w" to clock.wallMs() - clock.elapsedMs()))
        if (!processSeen) {
            processSeen = true
            afterFirstProc?.invoke()
        }
    }
}
