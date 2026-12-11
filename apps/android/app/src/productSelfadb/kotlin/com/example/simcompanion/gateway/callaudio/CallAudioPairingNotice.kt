package com.example.simcompanion.gateway.callaudio

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.annotation.StringRes
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.RemoteInput
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The pairing code's notification (WS-SELFADB S5-d, the iTell way; CALL-AUDIO-2 §4 component 1): Android's "Pair device
 * with pairing code" screen shows the six digits only while it stays open, and leaving Settings closes it. So the code
 * is typed into this notification's reply box from the notification shade, over that screen, and
 * [CallAudioPairingReceiver] pairs with it. The notification says what happened (paired, or why not, with the reply box
 * again); it is gone once paired and opened, or swiped away. Nothing else is posted on this channel.
 */
object CallAudioPairingNotice {
    const val CHANNEL = "callaudio_pairing"
    const val KEY_CODE = "code"
    internal const val ID = 0x5CA0
    private const val ACTION_REPLY = "com.example.simcompanion.gateway.callaudio.PAIRING_CODE"

    /** Asks for the code (a fresh notification with the reply box). */
    fun ask(context: Context) = post(context, R.string.callaudio_notice_title, R.string.callaudio_notice_body, reply = true)

    /** While the code is checked: no reply box, so it is not sent twice. */
    fun working(context: Context) = post(context, R.string.callaudio_notice_title, R.string.callaudio_notice_working, reply = false)

    /** The answer: paired (open 2Tell to finish), or why not with the reply box again. */
    fun answer(context: Context, result: SelfAdbClient.PairResult) {
        val message = CallAudioSetupPresenter.pairMessage(result)
        if (message == null) {
            post(context, R.string.callaudio_notice_paired_title, R.string.callaudio_notice_paired_body, reply = false, done = true)
        } else {
            post(context, R.string.callaudio_notice_title, message, reply = true)
        }
    }

    fun cancel(context: Context) = NotificationManagerCompat.from(context).cancel(ID)

    private fun post(context: Context, @StringRes title: Int, @StringRes body: Int, reply: Boolean, done: Boolean = false) {
        val manager = NotificationManagerCompat.from(context)
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, context.getString(R.string.callaudio_notice_channel), NotificationManager.IMPORTANCE_HIGH)
                .apply { setShowBadge(false) },
        )
        val text = context.getString(body)
        val builder = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_sys_phone_call)
            .setContentTitle(context.getString(title))
            .setContentText(text)
            .setStyle(NotificationCompat.BigTextStyle().bigText(text))
            .setCategory(NotificationCompat.CATEGORY_STATUS)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setOnlyAlertOnce(true)
            .setAutoCancel(done)
            // The code is typed in public view of the shade, but never shown back: nothing secret is on it.
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { launch ->
            builder.setContentIntent(PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_IMMUTABLE))
        }
        if (reply) {
            val input = RemoteInput.Builder(KEY_CODE).setLabel(context.getString(R.string.callaudio_notice_reply_hint)).build()
            // Mutable so Android can add the typed text; explicit, so only this app's receiver gets it.
            val intent = Intent(ACTION_REPLY).setClass(context, CallAudioPairingReceiver::class.java)
            val pending = PendingIntent.getBroadcast(
                context, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            builder.addAction(
                NotificationCompat.Action.Builder(0, context.getString(R.string.callaudio_notice_reply), pending)
                    .addRemoteInput(input)
                    .setAllowGeneratedReplies(false)
                    .setShowsUserInterface(false)
                    .build(),
            )
        }
        try {
            manager.notify(ID, builder.build())
        } catch (e: SecurityException) {
            // The notification permission was withdrawn after the check above: the page's own code box remains.
        }
    }
}

/**
 * Takes the code typed into [CallAudioPairingNotice]'s reply box and pairs with it (not exported; only the
 * notification's explicit intent reaches it). Holds the route for the attempt (the process may have been started just
 * for this broadcast) and releases it after the answer; the setup page or the link service holds it again to connect.
 * A reply that is not six digits gets that answer at once, with nothing sent.
 */
class CallAudioPairingReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        val typed = RemoteInput.getResultsFromIntent(intent)?.getCharSequence(CallAudioPairingNotice.KEY_CODE)
        val code = CallAudioSetupPresenter.code(typed)
        if (code == null) {
            CallAudioPairingNotice.answer(app, SelfAdbClient.PairResult.BadCode)
            return
        }
        CallAudioPairingNotice.working(app)
        val pending = goAsync()
        val route = FlavorCallAudioPorts.route(app)
        val hold = route.acquire()
        val finished = AtomicBoolean(false)
        route.pair(code) { result ->
            if (finished.compareAndSet(false, true)) {
                CallAudioPairingNotice.answer(app, result)
                hold.close()
                pending.finish()
            }
        }
    }
}
