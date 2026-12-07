package com.example.simcompanion.gateway.synthrun

import android.content.Context
import com.example.simcompanion.gateway.link.SyntheticRun
import com.example.simcompanion.gateway.link.SyntheticRunHost

/** Debug builds (both flavors): the BAT-1 history ([DebugSyntheticRun]). The release factory returns null. */
object SyntheticRunFactory {
    fun create(context: Context, host: SyntheticRunHost): SyntheticRun = DebugSyntheticRun(context, host)
}
