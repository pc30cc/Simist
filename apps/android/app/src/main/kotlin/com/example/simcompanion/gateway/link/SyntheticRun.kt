package com.example.simcompanion.gateway.link

import android.content.Intent

/**
 * The BAT-1 battery-run recorder as the link test controller sees it (docs/lab/BAT-1-design.md section 3.5). Debug
 * builds only: `SyntheticRunFactory` in `src/debug` makes one (the gateway's history of typed records, `:synthrun`, which
 * only debug variants have on their classpath); the one in `src/release` returns null, so a release build has neither
 * the history nor its launch extra. It observes: [onLogLine] gets each line `LinkTestController.log()` logs, after
 * `Log.i`; [onLaunch] gets each launch's intent once (MainActivity.applyLaunch). It changes no link timer, rule or key.
 * The timed series of the design (section 3) is not part of it: it waits for the owner's answer to Q1.
 */
interface SyntheticRun {
    fun onLogLine(line: String)
    fun onLaunch(intent: Intent)
}

/** What the debug run may ask the controller: its link facts, for the `begin` record of a new history. */
fun interface SyntheticRunHost {
    fun linkSnapshot(): LinkSnapshot
}

/** The controller's link facts at one moment: no identifier, no key. */
data class LinkSnapshot(
    val phase: LinkTestController.Phase,
    val linkState: String?,
    val readySessions: Int,
    val auth: LinkTestController.Auth,
)
