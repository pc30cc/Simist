package com.example.simcompanion.gateway.synthrun

import android.app.ActivityManager
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Debug
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.link.SyntheticRun
import com.example.simcompanion.gateway.link.SyntheticRunHost
import com.example.simcompanion.synthrun.AlarmPort
import com.example.simcompanion.synthrun.FileHistoryStore
import com.example.simcompanion.synthrun.FileSeriesStateStore
import com.example.simcompanion.synthrun.GatewayRunRecorder
import com.example.simcompanion.synthrun.HistoryStore
import com.example.simcompanion.synthrun.LinkFacts
import com.example.simcompanion.synthrun.Plug
import com.example.simcompanion.synthrun.PowerEvent
import com.example.simcompanion.synthrun.PowerFacts
import com.example.simcompanion.synthrun.PowerPort
import com.example.simcompanion.synthrun.RunClock
import com.example.simcompanion.synthrun.RunHistory
import com.example.simcompanion.synthrun.SendPort
import com.example.simcompanion.synthrun.SeriesStateStore
import com.example.simcompanion.synthrun.SyntheticSeries
import com.example.simcompanion.synthrun.Timer
import com.example.simcompanion.synthrun.Wake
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
 * The timed series (design section 3, owner decision D26; [SyntheticSeries], `:synthrun`):
 * - `--es sc_synthetic_series "settle=<s>;gaps=<s>,…"` arms it (once per launch; refused and recorded without an
 *   authenticated READY LK1 session or while exact alarms are not allowed), `--ez sc_synthetic_series_stop true` ends it.
 *   Its state is `noBackupFilesDir/sc-synth-series-v1.json` (numbers and the plan text only).
 * - Each planned event has one exact allow-while-idle alarm ([AndroidAlarmPort], [SeriesAlarmReceiver]; the debug
 *   manifest alone has `SCHEDULE_EXACT_ALARM`); [onAlarm] hands the event to the running session through the controller
 *   ([SyntheticRunHost.sendOneSyntheticEvent]) and keeps the alarm's wake only until that returned.
 * - While a series is active, screen, plug, Doze and battery-saver changes are recorded (`power{ev}`) by a receiver
 *   registered on the application context ([PowerObservers]; not exported).
 * - Its own lines (`SYNTH series …`, and `SYNTH not sent seq=N: no LK1 session running` when the alarm finds no link
 *   thread) are logged with `Log.i`, past the controller's `log()`: they are never tapped; the series writes its records.
 * - The first record of a process checks once whether the gateway restarted under an active series (a reboot clears
 *   every alarm): one read of the small state file, on the thread of that record.
 *
 * It starts or stops no session and changes no link timer, rule or key; between events it sends nothing and holds no
 * wake. It is not a keepalive.
 */
class DebugSyntheticRun internal constructor(
    context: Context,
    private val host: SyntheticRunHost,
    store: HistoryStore? = null,
    seriesStates: SeriesStateStore? = null,
    alarms: AlarmPort? = null,
    background: ((Runnable) -> Unit)?,
) : SyntheticRun {
    constructor(context: Context, host: SyntheticRunHost) : this(context, host, null, null, null, null)

    private val app: Context = context.applicationContext ?: context

    internal val store: HistoryStore = store ?: FileHistoryStore { app.noBackupFilesDir }
    internal val history = RunHistory(this.store, AndroidRunClock)

    private val recorder = GatewayRunRecorder(
        history = history,
        power = AndroidPowerPort(app),
        background = background ?: newBackground(),
        versionCode = BuildConfig.VERSION_CODE.toLong(),
        clock = AndroidRunClock,
        linkFacts = { linkFacts() },
        log = { Log.i(LinkTestController.TAG, it) },
    )

    private val main = Handler(Looper.getMainLooper())

    /** The series' system observers (`power{ev}`); registered only while a series is active. */
    internal val power = PowerObservers(app) { onPower(it) }

    internal val seriesStates: SeriesStateStore = seriesStates ?: FileSeriesStateStore { app.noBackupFilesDir }

    internal val series = SyntheticSeries(
        recorder = recorder,
        alarms = alarms ?: AndroidAlarmPort(app),
        send = SendPort { seq, done -> host.sendOneSyntheticEvent(seq, done) },
        states = this.seriesStates,
        link = { linkFacts() },
        clock = AndroidRunClock,
        guard = Timer { delayMs, task -> main.postDelayed(task, delayMs) },
        debugBuild = BuildConfig.DEBUG,
        observers = { on -> if (on) power.register() else power.unregister() },
        log = { Log.i(LinkTestController.TAG, it) },
    )

    private fun linkFacts(): LinkFacts =
        host.linkSnapshot().let { LinkFacts(it.phase.name, it.linkState, it.readySessions, it.auth.name, it.sessionRunning) }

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
        try {
            if (intent.getBooleanExtra(EXTRA_SERIES_STOP, false)) series.stop()
            // A value that is not a string reads as null: refused as an invalid plan.
            if (intent.hasExtra(EXTRA_SERIES)) series.arm(intent.getStringExtra(EXTRA_SERIES))
        } catch (e: RuntimeException) {
            // Never into MainActivity.applyLaunch.
            Log.w(LinkTestController.TAG, "SYNTH series: the launch extra failed (${e.javaClass.simpleName})")
        }
    }

    /**
     * The series' alarm (SeriesAlarmReceiver, main thread): event [index] of series [series]. [wake] (the broadcast's
     * `goAsync()`) is released once by the series, also when a step throws; nothing is thrown into the receiver.
     */
    fun onAlarm(series: Int, index: Int, wake: Wake) {
        try {
            this.series.onAlarm(series, index, wake)
        } catch (e: RuntimeException) {
            Log.w(LinkTestController.TAG, "SYNTH series: an alarm step failed (${e.javaClass.simpleName})")
        }
    }

    private fun onPower(ev: PowerEvent) {
        try {
            series.onPower(ev)
        } catch (e: RuntimeException) {
            Log.w(LinkTestController.TAG, "SYNTH series: a power record was not written (${e.javaClass.simpleName})")
        }
    }

    companion object {
        /** `--ez sc_synthetic_history_new true`: start a new history file (debug builds only; once per launch). */
        const val EXTRA_HISTORY_NEW = "sc_synthetic_history_new"

        /** `--es sc_synthetic_series "settle=900;gaps=60,…"`: arm the timed series (debug builds only; once per launch). */
        const val EXTRA_SERIES = "sc_synthetic_series"

        /** `--ez sc_synthetic_series_stop true`: end the active series and cancel its alarm (once per launch). */
        const val EXTRA_SERIES_STOP = "sc_synthetic_series_stop"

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

/**
 * The system changes the series records while it is active (`power{ev}`): screen on/off, plug in/out, deep and light
 * Doze, battery saver. One receiver on the application context, registered at the arm (and again when an alarm starts a
 * new process) and unregistered at the series' end; `RECEIVER_NOT_EXPORTED`: no other app can send to it.
 */
internal class PowerObservers(private val context: Context, private val onEvent: (PowerEvent) -> Unit) {
    private var registered = false

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val pm = context.getSystemService(PowerManager::class.java)
            val ev = when (intent.action) {
                Intent.ACTION_SCREEN_ON -> PowerEvent.SCREEN_ON
                Intent.ACTION_SCREEN_OFF -> PowerEvent.SCREEN_OFF
                Intent.ACTION_POWER_CONNECTED -> PowerEvent.PLUG_ON
                Intent.ACTION_POWER_DISCONNECTED -> PowerEvent.PLUG_OFF
                PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED ->
                    if (pm?.isDeviceIdleMode == true) PowerEvent.DEEP_ON else PowerEvent.DEEP_OFF
                PowerManager.ACTION_DEVICE_LIGHT_IDLE_MODE_CHANGED ->
                    if (pm?.isDeviceLightIdleMode == true) PowerEvent.LIGHT_ON else PowerEvent.LIGHT_OFF
                PowerManager.ACTION_POWER_SAVE_MODE_CHANGED ->
                    if (pm?.isPowerSaveMode == true) PowerEvent.SAVER_ON else PowerEvent.SAVER_OFF
                else -> null
            }
            if (ev != null) onEvent(ev)
        }
    }

    @get:Synchronized
    val isRegistered: Boolean get() = registered

    @Synchronized
    fun register() {
        if (registered) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
            addAction(PowerManager.ACTION_DEVICE_IDLE_MODE_CHANGED)
            addAction(PowerManager.ACTION_DEVICE_LIGHT_IDLE_MODE_CHANGED)
            addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
        }
        context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        registered = true
    }

    @Synchronized
    fun unregister() {
        if (!registered) return
        registered = false
        context.unregisterReceiver(receiver)
    }
}
