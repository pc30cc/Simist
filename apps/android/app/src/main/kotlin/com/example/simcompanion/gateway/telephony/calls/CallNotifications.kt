// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
// and android/app/src/main/java/app/twotell/telecom/MissedCalls.kt
package com.example.simcompanion.gateway.telephony.calls

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Person
import android.content.Context
import android.content.Intent
import android.net.Uri
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.ui.DialerActivity
import com.example.simcompanion.gateway.telephony.ui.InCallActivity

/**
 * The gateway's own call and missed-call notifications (development UI: plain, final UI is gated). A notification
 * that Android refuses never takes the app down (kept from the original, which lost its link that way).
 */
class CallNotifications(private val context: Context, private val log: TelephonyLog) {
    private val nm get() = context.getSystemService(NotificationManager::class.java)

    fun ensureChannels() {
        val m = nm ?: return
        m.createNotificationChannel(NotificationChannel(CH_CALLS, context.getString(R.string.telephony_channel_calls),
            NotificationManager.IMPORTANCE_HIGH))
        m.createNotificationChannel(NotificationChannel(CH_MISSED, context.getString(R.string.telephony_channel_missed),
            NotificationManager.IMPORTANCE_DEFAULT))
    }

    /** Shows the call [main] (the one [CallScreenRules.main] picks), or takes the notification back when null. */
    fun showCall(main: CallSnapshot?) {
        val m = nm ?: return
        if (main == null) { m.cancel(NOTIF_CALL); return }
        ensureChannels()
        val open = PendingIntent.getActivity(context, 1, Intent(context, InCallActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE)
        val ringing = main.state == CallState.RINGING_IN
        val who = main.number ?: context.getString(R.string.telephony_unknown_caller)
        val b = Notification.Builder(context, CH_CALLS)
            .setSmallIcon(android.R.drawable.sym_action_call)
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_CALL)
            .setOngoing(true)
        // A ringing call opens the in-call screen over the lock screen (USE_FULL_SCREEN_INTENT).
        if (ringing) b.setFullScreenIntent(open, true)
        val callStyle = CallNotice.usesCallStyle(fullScreen = ringing)
        try {
            if (callStyle) {
                val person = Person.Builder().setName(who).setImportant(true).build()
                b.setStyle(Notification.CallStyle.forIncomingCall(person, action(ACTION_REJECT, main.callId, 2),
                    answer(main.callId)))
            } else {
                b.setContentTitle(who).setContentText(context.getString(
                    if (ringing) R.string.telephony_call_incoming else R.string.telephony_call_ongoing))
                b.addAction(Notification.Action.Builder(null, context.getString(R.string.telephony_call_end),
                    action(ACTION_END, main.callId, 4)).build())
            }
            m.notify(NOTIF_CALL, b.build())
        } catch (e: RuntimeException) {
            log.event(TelEvent.CALL_CHANGED, LogField.id("call", main.callId), LogField.flag("notificationRefused", true))
        }
    }

    /** Missed calls: [plan] null takes the notification back. [name] is a contact name for one call, if known. */
    fun showMissed(plan: MissedCalls.Plan?, name: String?, callBack: PendingIntent?, clear: PendingIntent?) {
        val m = nm ?: return
        if (plan == null) { m.cancel(NOTIF_MISSED); return }
        ensureChannels()
        val open = PendingIntent.getActivity(context, NOTIF_MISSED, Intent(context, DialerActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP), PendingIntent.FLAG_IMMUTABLE)
        val title = if (plan.count == 1) context.getString(R.string.telephony_missed_one)
            else context.resources.getQuantityString(R.plurals.telephony_missed_many, plan.count, plan.count)
        val text = if (plan.count == 1) name ?: plan.number ?: context.getString(R.string.telephony_unknown_caller)
            else context.getString(R.string.telephony_missed_many_text)
        val b = Notification.Builder(context, CH_MISSED)
            .setSmallIcon(android.R.drawable.sym_call_missed)
            .setCategory(Notification.CATEGORY_MISSED_CALL)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(open)
            .setAutoCancel(true)
        clear?.let { b.setDeleteIntent(it) }
        // Telecom's own call-back intent dials at once; without one the dial pad opens with the number in it.
        if (plan.number != null) {
            val back = callBack.takeIf { plan.callBack } ?: PendingIntent.getActivity(context, NOTIF_MISSED + 1,
                Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", plan.number, null), context, DialerActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            b.addAction(Notification.Action.Builder(null, context.getString(R.string.telephony_missed_call_back), back).build())
        }
        runCatching { m.notify(NOTIF_MISSED, b.build()) }
            .onFailure { log.event(TelEvent.MISSED_CALLS, LogField.flag("notificationRefused", true)) }
    }

    /** Answer opens the in-call screen, which answers (an activity: notification trampolines are blocked on API 31+). */
    private fun answer(callId: String): PendingIntent = PendingIntent.getActivity(context, 3,
        Intent(context, InCallActivity::class.java).setAction(ACTION_ANSWER).putExtra(EXTRA_CALL_ID, callId)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun action(a: String, callId: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(context, code, Intent(context, CallActionReceiver::class.java)
            .setAction(a).putExtra(EXTRA_CALL_ID, callId), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    companion object {
        const val CH_CALLS = "telephony_calls"
        const val CH_MISSED = "telephony_missed"
        const val NOTIF_CALL = 0x7e1
        const val NOTIF_MISSED = 0x7e2
        const val ACTION_ANSWER = "com.example.simcompanion.gateway.telephony.ANSWER"
        const val ACTION_REJECT = "com.example.simcompanion.gateway.telephony.REJECT"
        const val ACTION_END = "com.example.simcompanion.gateway.telephony.END"
        const val EXTRA_CALL_ID = "call_id"
    }
}
