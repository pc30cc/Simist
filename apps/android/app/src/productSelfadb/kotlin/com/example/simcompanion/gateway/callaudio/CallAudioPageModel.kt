package com.example.simcompanion.gateway.callaudio

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.example.simcompanion.callaudio.CallAudioRoute
import com.example.simcompanion.callaudio.CallAudioRuntime
import com.example.simcompanion.callaudio.PhoneSetup
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import com.example.simcompanion.selfadb.enable.EnableGuide
import com.example.simcompanion.selfadb.service.CallAudioState

/**
 * What the call-audio screens need from the route and the phone (WS-SELFADB S5-d), as one seam: [RouteModel] over the
 * process's [CallAudioRoute], a fake in the host tests. Every callback comes on the main thread.
 */
interface CallAudioPageModel {
    /** The route's state now. */
    val snapshot: CallAudioRuntime.Snapshot

    /** Runs the route while a screen shows it (refcounted with the link service's hold); close to release. */
    fun hold(): AutoCloseable

    /** Calls [listener] after every change of the route's state, until closed. */
    fun observe(listener: (CallAudioRuntime.Snapshot) -> Unit): AutoCloseable

    /** The two switches as Settings has them now, with the route's pairing state. */
    fun facts(): EnableGuide.SetupFacts

    /** Opens a Settings page (the user's own step; nothing is switched by the app). False if none opened. */
    fun open(target: EnableGuide.SettingsTarget): Boolean

    /**
     * As [open], beside this screen in split screen where the phone can (the pairing step: the code must stay on screen
     * while it is typed here; S7 F4). A phone that cannot opens the page full screen.
     */
    fun openBeside(target: EnableGuide.SettingsTarget): Boolean

    /** Pairs with this phone's own Wireless debugging using the six-digit [code]. */
    fun pair(code: String, done: (SelfAdbClient.PairResult) -> Unit)

    /**
     * Posts the notification whose reply box takes the code over Settings: the fallback when Settings covers this
     * screen (the page posts it then, not before; S7 F4).
     */
    fun showCodeNotification(): Boolean

    /** The permissions the pairing step asks for first ([CallAudioSetupPresenter.permissionsToAsk]); empty once granted. */
    fun missingPermissions(): List<String>

    fun setAutoReEnable(on: Boolean)

    /** Forgets this phone's pairing: call audio stops until set up again. */
    fun unpair()
}

/**
 * The real model: the process's route ([FlavorCallAudioPorts.route]) and the phone's Settings, callbacks on the main
 * thread. [context] is the screen's activity: [openBeside] opens Settings next to it.
 */
class RouteModel(private val context: Context) : CallAudioPageModel {
    private val app = context.applicationContext
    private val route: CallAudioRoute = FlavorCallAudioPorts.route(app)
    private val main = Handler(Looper.getMainLooper())

    override val snapshot: CallAudioRuntime.Snapshot get() = route.snapshot

    override fun hold(): AutoCloseable = route.acquire()

    override fun observe(listener: (CallAudioRuntime.Snapshot) -> Unit): AutoCloseable =
        route.observe { s -> main.post { listener(s) } }

    /**
     * Reads both switches (world-readable Settings values); the pairing comes from the route's own state, so the screen
     * never reads the sealed key on the main thread.
     */
    override fun facts(): EnableGuide.SetupFacts {
        val s = route.snapshot
        return EnableGuide.SetupFacts(
            developerOptions = PhoneSetup.flag(app.contentResolver, Settings.Global.DEVELOPMENT_SETTINGS_ENABLED),
            wirelessDebugging = PhoneSetup.flag(app.contentResolver, PhoneSetup.ADB_WIFI_ENABLED),
            paired = s.paired,
            pairingActive = s.state == CallAudioState.PAIRING,
        )
    }

    override fun open(target: EnableGuide.SettingsTarget): Boolean = PhoneSetup.open(app, target)

    override fun openBeside(target: EnableGuide.SettingsTarget): Boolean = PhoneSetup.open(context, target, beside = true)

    override fun pair(code: String, done: (SelfAdbClient.PairResult) -> Unit) =
        route.pair(code) { r -> main.post { done(r) } }

    override fun showCodeNotification(): Boolean {
        if (!NotificationManagerCompat.from(app).areNotificationsEnabled()) return false
        CallAudioPairingNotice.ask(app)
        return true
    }

    override fun missingPermissions(): List<String> =
        CallAudioSetupPresenter.permissionsToAsk(Build.VERSION.SDK_INT) {
            ContextCompat.checkSelfPermission(app, it) == PackageManager.PERMISSION_GRANTED
        }

    override fun setAutoReEnable(on: Boolean) = route.setAutoReEnable(on)

    override fun unpair() = route.unpair()
}
