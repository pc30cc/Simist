package com.example.simcompanion.callaudio

import android.Manifest
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Handler
import android.os.HandlerThread
import android.provider.Settings
import androidx.core.content.edit
import com.example.simcompanion.protocol.BlobStore
import com.example.simcompanion.protocol.RecordSealer
import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.helper.HelperCallBridge
import com.example.simcompanion.selfadb.service.CallAudioCapability
import com.example.simcompanion.selfadb.service.CallAudioLifecycle
import com.example.simcompanion.selfadb.service.CallAudioState
import java.util.concurrent.Executors

/**
 * The call-audio route on the phone (WS-SELFADB S5-c): [CallAudioRuntime] fed by Android. It reads the facts the
 * lifecycle starts from, follows the Wireless debugging switch (a `Settings.Global` observer) and the phone's Wi-Fi (a
 * network callback that counts Wi-Fi without internet too, since Wireless debugging needs only the LAN), keeps the
 * user's "turn back on automatically" switch (on by default, owner decision 2026-12-08) and the capability outcome
 * across restarts, and tells a restart of the phone apart from a restart of the app.
 *
 * **After a restart.** The lifecycle may turn Wireless debugging back on only when the system turned it off; at a
 * start, "off" counts as the system's only if the phone restarted since the route last linked. That is read from
 * `Settings.Global.BOOT_COUNT` against the count kept when the route last reached ACTIVE (kept in this app's private
 * preferences, never logged). An unreadable count never counts as a restart.
 *
 * **Who holds it.** It runs while at least one holder has [acquire]d it (the gateway's link service, the setup
 * screen); the last release stops it and the helper session ends. Not direct-boot aware: it runs after the first unlock.
 */
class CallAudioRoute internal constructor(
    private val context: Context,
    val runtime: CallAudioRuntime,
    private val handler: Handler,
    private val prefs: SharedPreferences,
    private val isPaired: () -> Boolean,
) {
    private var holders = 0
    private var stopObserving: (() -> Unit)? = null

    val snapshot: CallAudioRuntime.Snapshot get() = runtime.snapshot

    fun observe(listener: (CallAudioRuntime.Snapshot) -> Unit): AutoCloseable = runtime.observe(listener)

    /** Starts the route for this holder; closing the handle releases it (idempotent). */
    @Synchronized
    fun acquire(): AutoCloseable {
        if (holders++ == 0) handler.post { begin() }
        var released = false
        return AutoCloseable {
            synchronized(this) {
                if (released) return@AutoCloseable
                released = true
                if (--holders == 0) handler.post { end() }
            }
        }
    }

    /** The user's switch: turn Wireless debugging back on after the system turned it off (restart, Wi-Fi loss). */
    fun setAutoReEnable(on: Boolean) {
        prefs.edit { putBoolean(KEY_AUTO, on) }
        runtime.setAutoReEnable(on)
    }

    val autoReEnable: Boolean get() = prefs.getBoolean(KEY_AUTO, true)

    fun pair(code: String, done: (SelfAdbClient.PairResult) -> Unit) = runtime.pair(code, done)

    fun unpair() = runtime.unpair()

    fun startCall(sink: HelperCallBridge.Sink): Boolean = runtime.startCall(sink)

    fun stopCall() = runtime.stopCall()

    /** The phone's switches as the setup guide reads them now (blocking: a file and a Keystore read). */
    fun setupFacts(pairingActive: Boolean): EnableGuide.SetupFacts =
        PhoneSetup.facts(context.contentResolver, isPaired(), pairingActive)

    // On the handler thread from here on.

    private fun begin() {
        if (stopObserving != null) return
        val resolver = context.contentResolver
        val bootCount = bootCount()
        runtime.start(
            CallAudioLifecycle.Event.Started(
                paired = isPaired(),
                debuggingOn = debuggingOn(),
                wifiConnected = wifiNow(),
                autoReEnable = autoReEnable,
                canWriteSecureSettings = holdsSecureSettings(context),
                afterBoot = bootCount >= 0 && prefs.getInt(KEY_LINKED_BOOT, -1) != bootCount,
            ),
            kept = when (prefs.getString(KEY_OUTCOME, null)) {
                OUTCOME_WORKING -> CallAudioCapability.Working
                OUTCOME_DOWNLINK_ONLY -> CallAudioCapability.DownlinkOnly
                else -> null
            },
        )
        // Registered after the start is queued, so every change they report reaches the running lifecycle; the resync
        // below covers a change between the read above and the registration (an unchanged value is ignored).
        val debugging = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) = runtime.onDebuggingChanged(debuggingOn())
        }
        resolver.registerContentObserver(Settings.Global.getUriFor(PhoneSetup.ADB_WIFI_ENABLED), false, debugging)
        // Called on [handler]; Android reports every Wi-Fi network already up right after the registration.
        val wifi = mutableSetOf<Network>()
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                wifi += network
                runtime.onWifiChanged(true)
            }

            override fun onLost(network: Network) {
                wifi -= network
                runtime.onWifiChanged(wifi.isNotEmpty())
            }
        }
        val request = NetworkRequest.Builder()
            .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
            .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            .build()
        val cm = context.getSystemService(ConnectivityManager::class.java)
        val networkWatched = cm != null && runCatching { cm.registerNetworkCallback(request, callback, handler) }.isSuccess
        val kept = runtime.observe { s -> keep(s, bootCount) }
        handler.post { runtime.onDebuggingChanged(debuggingOn()) }
        stopObserving = {
            resolver.unregisterContentObserver(debugging)
            if (networkWatched) runCatching { cm?.unregisterNetworkCallback(callback) }
            kept.close()
        }
    }

    private fun end() {
        stopObserving?.invoke()
        stopObserving = null
        runtime.shutdown()
    }

    private fun keep(s: CallAudioRuntime.Snapshot, bootCount: Int) {
        val linked = s.state == CallAudioState.ACTIVE && bootCount >= 0 && prefs.getInt(KEY_LINKED_BOOT, -1) != bootCount
        val outcome = when (s.confirmedOutcome) {
            CallAudioCapability.Working -> OUTCOME_WORKING
            CallAudioCapability.DownlinkOnly -> OUTCOME_DOWNLINK_ONLY
            else -> null
        }
        val outcomeChanged = outcome != prefs.getString(KEY_OUTCOME, null)
        if (!linked && !outcomeChanged) return
        prefs.edit {
            if (linked) putInt(KEY_LINKED_BOOT, bootCount)
            if (outcomeChanged) if (outcome == null) remove(KEY_OUTCOME) else putString(KEY_OUTCOME, outcome)
        }
    }

    private fun debuggingOn(): Boolean = PhoneSetup.flag(context.contentResolver, PhoneSetup.ADB_WIFI_ENABLED) == EnableGuide.Flag.ON

    private fun wifiNow(): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return false
        return runCatching { cm.getNetworkCapabilities(cm.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true }
            .getOrDefault(false)
    }

    private fun bootCount(): Int =
        runCatching { Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1) }.getOrDefault(-1)

    companion object {
        const val PREFS = "callaudio_route"
        internal const val KEY_AUTO = "auto_reenable"
        internal const val KEY_LINKED_BOOT = "linked_boot"
        internal const val KEY_OUTCOME = "confirmed_outcome"
        internal const val OUTCOME_WORKING = "working"
        internal const val OUTCOME_DOWNLINK_ONLY = "downlink_only"

        /** The adb identity's file in `noBackupFilesDir` (never in a backup: a restored key would not be paired). */
        const val IDENTITY_FILE = "callaudio-adb-identity.bin"

        fun holdsSecureSettings(context: Context): Boolean =
            context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS) == PackageManager.PERMISSION_GRANTED

        /**
         * Builds the route over the real adapters. [sealer] and [blobs] come from the app (its Keystore sealer under its
         * own alias, and a no-backup file named [IDENTITY_FILE]); [appLabel] names our key under "Paired devices".
         */
        fun create(context: Context, sealer: RecordSealer, blobs: BlobStore, appLabel: CharSequence?, log: (String) -> Unit = {}): CallAudioRoute {
            val app = context.applicationContext
            val store = AdbIdentityStore(blobs, sealer)
            val client = SelfAdbClient(store, NsdAdbServiceFinder(app), AndroidSelfAdbTransport(), SelfAdbClient.keyLabel(appLabel))
            val ops = AdbRouteOps(
                client = client,
                packageName = app.packageName,
                apkPath = app.applicationInfo.sourceDir,
                holdsSecureSettings = { holdsSecureSettings(app) },
                writeDebuggingOn = { Settings.Global.putInt(app.contentResolver, PhoneSetup.ADB_WIFI_ENABLED, 1) },
            )
            val thread = HandlerThread("callaudio-route").apply { start() }
            val handler = Handler(thread.looper)
            val worker = Executors.newCachedThreadPool { r -> Thread(r, "callaudio-io").apply { isDaemon = true } }
            val runtime = CallAudioRuntime(ops, HandlerLoop(handler), worker, log)
            return CallAudioRoute(app, runtime, handler, app.getSharedPreferences(PREFS, Context.MODE_PRIVATE)) { store.paired }
        }
    }
}

/** [CallAudioRuntime.Loop] on an Android [Handler]. */
class HandlerLoop(private val handler: Handler) : CallAudioRuntime.Loop {
    override fun post(task: () -> Unit) {
        handler.post(task)
    }

    override fun postDelayed(delayMillis: Long, task: () -> Unit) {
        handler.postDelayed(task, delayMillis)
    }
}
