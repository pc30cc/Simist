package com.example.simcompanion.gateway.synthrun

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.synthrun.AlarmPort
import com.example.simcompanion.synthrun.Wake

/**
 * Debug builds only (src/debug and its manifest; owner decision D26): the BAT-1 timed series' alarm, one exact
 * allow-while-idle `ELAPSED_REALTIME_WAKEUP` alarm per planned event (docs/lab/BAT-1-design.md 3.1). Not exported, so
 * only the app's own `PendingIntent` (immutable, one fixed request code) reaches it.
 *
 * The broadcast's own wake is kept with `goAsync()` until the event was handed to the link (the series releases it
 * after `sendOne` returned on the link thread, or by its 5 s guard); it never waits for the probe's Pong. It never
 * starts, stops or restarts the LK1 session or its service: with no session running the event is recorded as refused.
 * An alarm that started this process finds its series in the state file ([DebugSyntheticRun.onAlarm]).
 */
class SeriesAlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val series = intent.getIntExtra(EXTRA_SERIES, -1)
        val index = intent.getIntExtra(EXTRA_INDEX, -1)
        // Null when onReceive is called directly (host tests); finish() may be called from any thread, once.
        val pending: PendingResult? = goAsync()
        val wake = Wake { pending?.finish() }
        val run = LinkTestController.get(context).syntheticRun as? DebugSyntheticRun
        if (run == null) {
            Log.w(LinkTestController.TAG, "SYNTH series alarm ignored: no debug run")
            wake.release()
            return
        }
        run.onAlarm(series, index, wake)
    }

    companion object {
        /** The alarm's own action; the receiver ignores any other intent. */
        const val ACTION = "com.example.simcompanion.gateway.synthrun.SERIES_ALARM"
        const val EXTRA_SERIES = "series"
        const val EXTRA_INDEX = "index"

        /** One fixed request code: a new alarm replaces the pending one, so at most one is ever pending. */
        const val REQUEST_CODE = 0x5EA1

        private fun intent(context: Context): Intent = Intent(context, SeriesAlarmReceiver::class.java).setAction(ACTION)

        /** The alarm's PendingIntent for event [index] of series [series]: immutable, the one request code. */
        fun pendingIntent(context: Context, series: Int, index: Int): PendingIntent = PendingIntent.getBroadcast(
            context, REQUEST_CODE, intent(context).putExtra(EXTRA_SERIES, series).putExtra(EXTRA_INDEX, index),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

        /** The pending alarm's PendingIntent, or null when none exists. */
        fun existing(context: Context): PendingIntent? = PendingIntent.getBroadcast(
            context, REQUEST_CODE, intent(context), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE,
        )
    }
}

/**
 * The series' [AlarmPort] on `AlarmManager`: `setExactAndAllowWhileIdle(ELAPSED_REALTIME_WAKEUP, …)` only, and only while
 * `canScheduleExactAlarms()` (the debug manifest's `SCHEDULE_EXACT_ALARM`, "Alarms & reminders"). There is no inexact
 * path: the series refuses to arm, or ends, instead.
 */
internal class AndroidAlarmPort(private val context: Context) : AlarmPort {
    private val alarms: AlarmManager? get() = context.getSystemService(AlarmManager::class.java)

    override fun exactAllowed(): Boolean = alarms?.canScheduleExactAlarms() ?: false

    override fun set(atElapsedMs: Long, series: Int, index: Int) {
        val am = alarms ?: throw SecurityException("no AlarmManager")
        val pi = SeriesAlarmReceiver.pendingIntent(context, series, index)
        am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, atElapsedMs, pi)
    }

    override fun cancel() {
        val pi = SeriesAlarmReceiver.existing(context) ?: return
        alarms?.cancel(pi)
        pi.cancel()
    }
}
