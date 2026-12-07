package com.example.simcompanion.gateway.synthrun

import android.app.AlarmManager
import android.content.Context
import android.os.Looper
import android.os.SystemClock
import com.example.simcompanion.gateway.link.LinkSnapshot
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.SyntheticRunHost
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowAlarmManager
import org.robolectric.shadows.ShadowLog
import org.robolectric.shadows.ShadowSystemClock
import java.time.Duration

/**
 * A controller as the timed series sees it, for host tests: an authenticated READY LK1 session ([ready]), and a link
 * thread ([linkThread]) that takes each event and returns at once ([handOffAtOnce]) or when the test runs [handOffs].
 */
internal class FakeSeriesHost(
    var ready: Boolean = true,
    var linkThread: Boolean = true,
    var handOffAtOnce: Boolean = true,
) : SyntheticRunHost {
    val seqs = mutableListOf<Int>()
    val handOffs = ArrayDeque<() -> Unit>()

    override fun linkSnapshot(): LinkSnapshot = if (ready) {
        LinkSnapshot(LinkTestController.Phase.SUBSCRIBED, "READY", 1, LinkTestController.Auth.NOISE_PAIRED_KEYS, sessionRunning = true)
    } else {
        LinkSnapshot(LinkTestController.Phase.IDLE, null, 0, LinkTestController.Auth.NONE, sessionRunning = false)
    }

    override fun sendOneSyntheticEvent(seq: Int, done: () -> Unit): Boolean {
        if (!linkThread) return false
        seqs += seq
        if (handOffAtOnce) done() else handOffs.addLast(done)
        return true
    }
}

internal object SeriesTestSupport {
    fun alarms(context: Context): ShadowAlarmManager = shadowOf(context.getSystemService(AlarmManager::class.java))

    /**
     * The pending alarm goes off at its time: the clock moves there, the system delivers its broadcast to the manifest's
     * receiver, and the main looper runs what is due now (not the 5 s guard).
     */
    fun fireNext(context: Context): ShadowAlarmManager.ScheduledAlarm {
        val am = alarms(context)
        val alarm = am.peekNextScheduledAlarm() ?: error("no alarm pending")
        val wait = alarm.triggerAtMs - SystemClock.elapsedRealtime()
        if (wait > 0) ShadowSystemClock.advanceBy(Duration.ofMillis(wait))
        am.fireAlarm(alarm)
        shadowOf(Looper.getMainLooper()).idle()
        return alarm
    }

    /** Lets the 5 s guards that are due run. */
    fun passTheGuard() = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(6))

    /** SCLinkTest lines in Robolectric's log that start with [prefix]. */
    fun logged(prefix: String): List<String> =
        ShadowLog.getLogsForTag(LinkTestController.TAG).map { it.msg }.filter { it.startsWith(prefix) }

    /** Robolectric keeps static state between tests: no controller left from another test or process. */
    fun newProcess() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }
}
