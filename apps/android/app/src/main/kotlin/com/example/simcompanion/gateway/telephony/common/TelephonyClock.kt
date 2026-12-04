package com.example.simcompanion.gateway.telephony.common

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings

/**
 * Time sources for the telephony layer, injected so tests drive them (spec §13 "Timers": deadlines use monotonic
 * time; wall time is only for records and retention).
 */
interface TelephonyClock {
    /** Wall-clock time: record timestamps and journal retention only, never a deadline. */
    fun wallMillis(): Long

    /** Monotonic time since boot (`SystemClock.elapsedRealtime`): every local deadline. */
    fun elapsedMillis(): Long

    /**
     * Which boot [elapsedMillis] belongs to; an elapsed time from another boot means nothing. Null when the platform
     * does not say: callers then treat every stored elapsed time as from another boot (the conservative choice).
     */
    fun bootId(): Long?
}

/** The phone's clocks. `Settings.Global.BOOT_COUNT` identifies the boot. */
class AndroidTelephonyClock(private val context: Context) : TelephonyClock {
    override fun wallMillis(): Long = System.currentTimeMillis()

    override fun elapsedMillis(): Long = SystemClock.elapsedRealtime()

    override fun bootId(): Long? =
        Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1).takeIf { it >= 0 }?.toLong()
}

/** A scheduled task that can be cancelled. */
fun interface Cancellable {
    fun cancel()
}

/** Runs delayed work; injected so tests advance time by hand instead of sleeping. */
interface TelephonyScheduler {
    fun schedule(delayMillis: Long, task: () -> Unit): Cancellable
}

/** Delayed work on a looper (the main one for Telecom objects, which are not thread-safe). */
class HandlerScheduler(looper: Looper = Looper.getMainLooper()) : TelephonyScheduler {
    private val handler = Handler(looper)

    override fun schedule(delayMillis: Long, task: () -> Unit): Cancellable {
        val r = Runnable { task() }
        handler.postDelayed(r, delayMillis)
        return Cancellable { handler.removeCallbacks(r) }
    }
}
