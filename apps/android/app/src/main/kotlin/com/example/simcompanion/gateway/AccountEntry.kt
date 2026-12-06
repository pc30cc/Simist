package com.example.simcompanion.gateway

import android.content.Context
import android.content.Intent

/**
 * The way from the development screens to customer sign-in (ADR-0013, PROPOSED; D21). The account screens exist only
 * in development debug builds (src/developmentDebug); this file names their activity by class name and asks the package
 * manager whether this build has it, so main code has no compile-time link to the account client and no other build
 * shows the entry. The development screens stay the launch default: the entry only opens the activity when tapped.
 */
internal object AccountEntry {
    const val ACTIVITY = "com.example.simcompanion.gateway.account.AccountActivity"

    class Entry(val intent: Intent, val label: String)

    fun find(context: Context, debug: Boolean = BuildConfig.DEBUG): Entry? {
        if (!debug) return null
        val intent = Intent().setClassName(context.packageName, ACTIVITY)
        val pm = context.packageManager
        val info = pm.resolveActivity(intent, 0) ?: return null
        return Entry(intent, info.loadLabel(pm).toString())
    }
}
