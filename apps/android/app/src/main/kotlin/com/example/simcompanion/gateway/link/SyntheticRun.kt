package com.example.simcompanion.gateway.link

import android.content.Intent

/**
 * The BAT-1 battery-run recorder as the link test controller sees it (docs/lab/BAT-1-design.md section 3.5). Debug
 * builds only: `SyntheticRunFactory` in `src/debug` makes one (the gateway's history of typed records, `:synthrun`, which
 * only debug variants have on their classpath); the one in `src/release` returns null, so a release build has neither
 * the history nor its launch extra. It observes: [onLogLine] gets each line `LinkTestController.log()` logs, after
 * `Log.i`; [onLaunch] gets each launch's intent once (MainActivity.applyLaunch): the debug extras for a new history and
 * the timed series (design section 3, owner decision D26: `sc_synthetic_series`, `sc_synthetic_series_stop`). It changes
 * no link timer, rule or key; the series only hands single events to a session that already runs
 * ([SyntheticRunHost.sendOneSyntheticEvent]).
 */
interface SyntheticRun {
    fun onLogLine(line: String)
    fun onLaunch(intent: Intent)
}

/** What the debug run may ask the controller: its link facts (a new history's `begin`, the series' `arm`), and one event. */
fun interface SyntheticRunHost {
    fun linkSnapshot(): LinkSnapshot

    /**
     * The timed series' event [seq] (BAT-1 design 3.3): posted to the link thread, where the running LK1 session sends
     * it as one event of `sc_synthetic_event` would be sent, or it is refused there (`SYNTH not sent seq=N: …`, never
     * sent again). [done] runs on the link thread once that returned. False when no link thread runs: nothing was
     * posted and [done] never runs. Never starts, stops or restarts the test. By default (a host without a link):
     * false, nothing sent.
     */
    fun sendOneSyntheticEvent(seq: Int, done: () -> Unit): Boolean = false
}

/** The controller's link facts at one moment: no identifier, no key. [sessionRunning]: an LK1 session (SESSION mode) runs. */
data class LinkSnapshot(
    val phase: LinkTestController.Phase,
    val linkState: String?,
    val readySessions: Int,
    val auth: LinkTestController.Auth,
    val sessionRunning: Boolean = false,
)
