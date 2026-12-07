package com.example.simcompanion.gateway.synthrun

import android.app.ActivityManager
import android.app.usage.UsageStatsManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Debug
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.SyntheticRun
import com.example.simcompanion.gateway.link.SyntheticRunHost
import com.example.simcompanion.synthrun.FileHistoryStore
import com.example.simcompanion.synthrun.GatewayRunRecorder
import com.example.simcompanion.synthrun.HistoryStore
import com.example.simcompanion.synthrun.LinkFacts
import com.example.simcompanion.synthrun.Plug
import com.example.simcompanion.synthrun.PowerFacts
import com.example.simcompanion.synthrun.PowerPort
import com.example.simcompanion.synthrun.RunClock
import com.example.simcompanion.synthrun.RunHistory
import java.util.concurrent.Executors

/**
 * Debug builds only (src/debug, both flavors): the gateway's BAT-1 history (docs/lab/BAT-1-design.md 4.2) in
 * `noBackupFilesDir/sc-synth-history-v1.jsonl` (credential-encrypted storage, never backed up; one previous generation,
 * `sc-synth-history-v1.prev.jsonl`). Read back over USB after a run with `adb exec-out run-as … cat` (the debuggable
 * build; scripts/mac/lk1-battery-readback.sh).
 *
 * - Each line the controller logs goes through the whitelist ([GatewayRunRecorder], `:synthrun`); a kept line is one
 *   typed record, written on the logging thread (one write, no fsync, no binder call). Nothing else is stored.
 * - After each synthetic event's `send` record, the power and debugger facts (`pw`: Doze, screen, saver, plug type,
 *   charging, battery %, standby bucket, optimisation exemption, background restriction, `Debug.isDebuggerConnected()`)
 *   are read on this run's own thread, never the link thread.
 * - `am start --activity-single-top -n …/…MainActivity --ez sc_synthetic_history_new true` starts a new history (once
 *   per launch, MainActivity.applyLaunch), logged as `SYNTH history new prev=N` (not a record).
 * - Neither entry point ever throws into its caller (the controller's `log()`, MainActivity's launch): a failure is
 *   logged as one typed line with the exception's class name only (the record, or the new history's `begin`, is lost)
 *   and the history goes on.
 *
 * It sends nothing, starts or stops no session and changes no link timer, rule or key. The timed series (alarms,
 * `SCHEDULE_EXACT_ALARM`, `SeriesAlarmReceiver`, the arm extra) is not here: it waits for the owner's answer to Q1.
 */
class DebugSyntheticRun internal constructor(
    context: Context,
    private val host: SyntheticRunHost,
    store: HistoryStore? = null,
    background: ((Runnable) -> Unit)?,
) : SyntheticRun {
    constructor(context: Context, host: SyntheticRunHost) : this(context, host, null, null)

    private val app: Context = context.applicationContext ?: context

    internal val store: HistoryStore = store ?: FileHistoryStore { app.noBackupFilesDir }
    internal val history = RunHistory(this.store, AndroidRunClock)

    private val recorder = GatewayRunRecorder(
        history = history,
        power = AndroidPowerPort(app),
        background = background ?: newBackground(),
        versionCode = BuildConfig.VERSION_CODE.toLong(),
        clock = AndroidRunClock,
        linkFacts = { host.linkSnapshot().let { LinkFacts(it.phase.name, it.linkState, it.readySessions, it.auth.name) } },
        log = { Log.i(LinkTestController.TAG, it) },
    )

    override fun onLogLine(line: String) {
        try {
            recorder.onLogLine(line)
        } catch (e: RuntimeException) {
            // A debug history never breaks the link: the record is lost, the line was logged.
            Log.w(LinkTestController.TAG, "SYNTH history: a record was not written (${e.javaClass.simpleName})")
        }
    }

    override fun onLaunch(intent: Intent) {
        try {
            if (intent.getBooleanExtra(EXTRA_HISTORY_NEW, false)) recorder.newHistory()
        } catch (e: RuntimeException) {
            // Never into MainActivity.applyLaunch: no `begin` record (and no new file if the rotation threw).
            Log.w(LinkTestController.TAG, "SYNTH history: no new history (${e.javaClass.simpleName})")
        }
    }

    companion object {
        /** `--ez sc_synthetic_history_new true`: start a new history file (debug builds only; once per launch). */
        const val EXTRA_HISTORY_NEW = "sc_synthetic_history_new"

        private fun newBackground(): (Runnable) -> Unit {
            val executor = Executors.newSingleThreadExecutor { r -> Thread(r, "sc-synth-history").apply { isDaemon = true } }
            return { executor.execute(it) }
        }
    }
}

/** `t` elapsedRealtime (counts deep sleep), `up` uptimeMillis (does not), `w` wall (BAT-1 design 4.1, 6.1). */
internal object AndroidRunClock : RunClock {
    override fun elapsedMs(): Long = SystemClock.elapsedRealtime()
    override fun uptimeMs(): Long = SystemClock.uptimeMillis()
    override fun wallMs(): Long = System.currentTimeMillis()
}

/** The `pw` facts from the platform; read off the link thread (binder calls). Unknown values read as -1 or `other`. */
internal class AndroidPowerPort(private val context: Context) : PowerPort {
    override fun facts(): PowerFacts {
        val pm = context.getSystemService(PowerManager::class.java)
        val am = context.getSystemService(ActivityManager::class.java)
        val usage = context.getSystemService(UsageStatsManager::class.java)
        // The sticky battery broadcast: no receiver is registered (null), only its last value is read.
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED), Context.RECEIVER_NOT_EXPORTED)
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val status = battery?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val plugged = battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1) ?: -1
        return PowerFacts(
            deep = pm?.isDeviceIdleMode ?: false,
            light = pm?.isDeviceLightIdleMode ?: false,
            screen = pm?.isInteractive ?: false,
            saver = pm?.isPowerSaveMode ?: false,
            plug = if (plugged < 0) Plug.OTHER else Plug.ofPlugged(plugged),
            charging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL,
            pct = if (level >= 0 && scale > 0) level * 100 / scale else -1,
            bucket = usage?.appStandbyBucket ?: -1,
            optExempt = pm?.isIgnoringBatteryOptimizations(context.packageName) ?: false,
            bgRestricted = am?.isBackgroundRestricted ?: false,
            dbg = Debug.isDebuggerConnected(),
        )
    }
}
