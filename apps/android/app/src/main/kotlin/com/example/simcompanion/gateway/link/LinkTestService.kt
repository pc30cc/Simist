package com.example.simcompanion.gateway.link

import android.app.ForegroundServiceStartNotAllowedException
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController.Auth
import com.example.simcompanion.gateway.link.LinkTestController.Mode
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch

/**
 * Keeps the development LT1 link test alive while the gateway app is not on screen.
 *
 * Without it the GATT server lives in an ordinary app process: once the user leaves the app,
 * Android caches and then freezes that process (cached apps freezer), and Bluetooth callbacks
 * wait in the binder queue until the app is opened again. On the gateway phone a disconnect was
 * delivered 70 s late and advertising stayed off meanwhile (TEST_RESULTS #68).
 *
 * Type `connectedDevice` (a link to a nearby device); its runtime prerequisite here is
 * BLUETOOTH_CONNECT. The ongoing notification keeps the running test visible: nothing runs
 * hidden. Declared only in the development flavor's manifest. START_NOT_STICKY: after the process
 * dies the test is not restarted silently; the user starts it again from the app.
 *
 * The notification says what runs (PRIVACY_DATA_MAP RG8) and follows it (a restart for a pairing changes it without a
 * new start request): the paired session as authenticated, debug fixture keys as a debug test, and only an
 * unauthenticated run (LT1 echo, the debug opt-in session) as not authenticated. It carries no content and no names.
 */
class LinkTestService : Service() {
    companion object {
        private const val CHANNEL_ID = "link_test"
        private const val NOTIFICATION_ID = 1001
        private const val EXTRA_MODE = "mode"

        /** Call from the visible activity: Android refuses foreground-service starts from the background. */
        fun start(context: Context, mode: Mode = Mode.ECHO) {
            val controller = LinkTestController.get(context)
            if (!controller.hasPermissions()) {
                controller.reportError("Bluetooth permissions not granted")
                return
            }
            try {
                context.startForegroundService(Intent(context, LinkTestService::class.java).putExtra(EXTRA_MODE, mode.name))
            } catch (e: ForegroundServiceStartNotAllowedException) {
                controller.reportError("foreground service start not allowed")
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, LinkTestService::class.java))
        }

        /** The notification's title for what runs (RG8). */
        @StringRes
        fun notificationTitle(mode: Mode, auth: Auth): Int =
            if (mode == Mode.SESSION && auth == Auth.NOISE_PAIRED_KEYS) R.string.link_notification_title_paired
            else R.string.link_test_notification_title

        /** The notification's text for what runs (RG8): never "not authenticated" for an authenticated session. */
        @StringRes
        fun notificationText(mode: Mode, auth: Auth): Int = when {
            mode == Mode.SESSION && auth == Auth.NOISE_PAIRED_KEYS -> R.string.link_notification_text_paired
            mode == Mode.SESSION && auth == Auth.NOISE_FIXTURE_KEYS -> R.string.link_notification_text_fixture
            else -> R.string.link_test_notification_text
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var watching: Job? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val controller = LinkTestController.get(this)
        val mode = intent?.getStringExtra(EXTRA_MODE)
            ?.let { name -> Mode.entries.firstOrNull { it.name == name } }
            ?: Mode.ECHO
        // What runs (a start request leaves a running test as it is), or what this start will run.
        val now = controller.state.value
        val (m, a) = if (controller.isRunning) now.mode to now.auth else mode to controller.authFor(mode)
        try {
            startForeground(NOTIFICATION_ID, notification(m, a), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: SecurityException) {
            // A missing prerequisite permission for the connectedDevice type.
            controller.reportError("foreground service refused: ${e.javaClass.simpleName}")
            stopSelf()
            return START_NOT_STICKY
        }
        // Nothing started (a session that could not authenticate, see LinkTestController.start): no foreground service,
        // unless a later start request (a pairing begun meanwhile) is already queued.
        if (!controller.start(mode)) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (watching == null) {
            // From the state now on: also corrects the text above if the start chose otherwise.
            watching = scope.launch {
                controller.state.map { it.mode to it.auth }.distinctUntilChanged().collect { (mo, au) -> show(mo, au) }
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        scope.cancel()
        LinkTestController.get(this).stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    /** Replaces the ongoing notification (same id) when what runs changes. */
    private fun show(mode: Mode, auth: Auth) {
        runCatching {
            getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification(mode, auth))
        }
    }

    private fun notification(mode: Mode, auth: Auth): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, getString(R.string.link_test_channel), NotificationManager.IMPORTANCE_LOW),
        )
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle(getString(notificationTitle(mode, auth)))
            .setContentText(getString(notificationText(mode, auth)))
            .setContentIntent(open)
            .setOngoing(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }
}
