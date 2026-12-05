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
import com.example.simcompanion.gateway.R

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
 */
class LinkTestService : Service() {
    companion object {
        private const val CHANNEL_ID = "link_test"
        private const val NOTIFICATION_ID = 1001
        private const val EXTRA_MODE = "mode"

        /** Call from the visible activity: Android refuses foreground-service starts from the background. */
        fun start(context: Context, mode: LinkTestController.Mode = LinkTestController.Mode.ECHO) {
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
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val controller = LinkTestController.get(this)
        try {
            startForeground(NOTIFICATION_ID, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } catch (e: SecurityException) {
            // A missing prerequisite permission for the connectedDevice type.
            controller.reportError("foreground service refused: ${e.javaClass.simpleName}")
            stopSelf()
            return START_NOT_STICKY
        }
        val mode = intent?.getStringExtra(EXTRA_MODE)
            ?.let { name -> LinkTestController.Mode.entries.firstOrNull { it.name == name } }
            ?: LinkTestController.Mode.ECHO
        // Nothing started (a session that could not authenticate, or the echo test on a paired gateway without the debug
        // opt-in; see LinkTestController.startRefusal): no foreground service, unless a later start request (a pairing
        // begun meanwhile) is already queued.
        if (!controller.start(mode)) stopSelf(startId)
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        LinkTestController.get(this).stop()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL_ID, getString(R.string.link_test_channel), NotificationManager.IMPORTANCE_LOW),
        )
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.stat_sys_data_bluetooth)
            .setContentTitle(getString(R.string.link_test_notification_title))
            .setContentText(getString(R.string.link_test_notification_text))
            .setContentIntent(open)
            .setOngoing(true)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .build()
    }
}
