package com.example.simcompanion.gateway.synthrun

import android.content.Context
import com.example.simcompanion.gateway.link.SyntheticRun
import com.example.simcompanion.gateway.link.SyntheticRunHost

/**
 * Release builds: no BAT-1 history (docs/lab/BAT-1-design.md 3.5). The debug factory (src/debug) is the only one that
 * makes a [SyntheticRun]; a release build has neither `:synthrun`, the history file nor its launch extra.
 */
object SyntheticRunFactory {
    @Suppress("UNUSED_PARAMETER")
    fun create(context: Context, host: SyntheticRunHost): SyntheticRun? = null
}
