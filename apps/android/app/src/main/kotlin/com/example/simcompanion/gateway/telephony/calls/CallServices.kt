// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt,
// android/app/src/main/java/app/twotell/telecom/Blocking.kt and android/app/src/main/java/app/twotell/telecom/MissedCalls.kt
package com.example.simcompanion.gateway.telephony.calls

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.telecom.Call
import android.telecom.CallScreeningService
import android.telecom.InCallService
import android.telecom.TelecomManager
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.telephonyGraph
import com.example.simcompanion.gateway.telephony.ui.InCallActivity

/**
 * The default phone app's in-call service: Telecom binds it for every carrier call while this app holds the dialer
 * role. It feeds the [CallRegistry] and shows the gateway's own call UI. It never answers, rejects or dials by itself,
 * except the last-line rejection of a blocked caller (screening normally stops those first).
 */
class GatewayInCallService : InCallService() {
    private val graph get() = applicationContext.telephonyGraph()
    private val wrappers = HashMap<Call, AndroidPlatformCall>()

    private val callback = object : Call.Callback() {
        override fun onStateChanged(call: Call, state: Int) = changed(call)
        override fun onDetailsChanged(call: Call, details: Call.Details) = changed(call)
    }

    override fun onCreate() {
        super.onCreate()
        graph.callRegistry.liveCalls = { calls.mapNotNull { synchronized(wrappers) { wrappers[it] } } }
    }

    override fun onDestroy() {
        graph.callRegistry.liveCalls = null
        graph.callRegistry.prune()
        super.onDestroy()
    }

    override fun onCallAdded(call: Call) {
        val g = graph
        val pc = AndroidPlatformCall(call, g.sims)
        if (pc.isOtherAppsSelfManaged(packageName)) return
        val incoming = call.details.callDirection == Call.Details.DIRECTION_INCOMING
        if (incoming && (call.details.state == Call.STATE_RINGING || call.details.state == Call.STATE_NEW) &&
            g.blockList.isBlocked(pc.number)) {
            g.log.event(TelEvent.CALL_BLOCKED_IN_SERVICE)
            call.reject(false, null)
            return
        }
        synchronized(wrappers) { wrappers[call] = pc }
        call.registerCallback(callback)
        val snap = g.callRegistry.onAdded(pc)
        refreshUi()
        // A call dialed on this phone (this app's dial pad, a tel: link) opens the call screen at once, as any phone app
        // does; not for the companion's dial or an MMI code (telephony shows the code's answer).
        if (snap.direction == CallDirection.OUTGOING && snap.originatingOperationId == null &&
            !DialPolicy.isMmi(snap.number.orEmpty())) openCallScreen()
    }

    override fun onCallRemoved(call: Call) {
        call.unregisterCallback(callback)
        val pc = synchronized(wrappers) { wrappers.remove(call) } ?: return
        graph.callRegistry.onRemoved(pc)
        refreshUi()
    }

    override fun onBringToForeground(showDialpad: Boolean) = openCallScreen()

    private fun changed(call: Call) {
        val pc = synchronized(wrappers) { wrappers[call] } ?: return // a late callback for a removed call
        graph.callRegistry.onChanged(pc)
        refreshUi()
    }

    private fun refreshUi() {
        graph.callNotifications.showCall(CallScreenRules.main(graph.callRegistry.list()))
    }

    private fun openCallScreen() {
        runCatching {
            startActivity(Intent(this, InCallActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }
}

/** The call notification's Reject and End buttons: local actions by the person holding the gateway phone. */
class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val callId = intent.getStringExtra(CallNotifications.EXTRA_CALL_ID) ?: return
        val cmd = when (intent.action) {
            CallNotifications.ACTION_REJECT -> CallCommand.Reject(callId)
            CallNotifications.ACTION_END -> CallCommand.End(callId)
            else -> return
        }
        context.applicationContext.telephonyGraph().callCommands.local(cmd)
    }
}

/**
 * Rejects calls from blocked numbers before they ring (Telecom binds the default phone app's screening service for
 * every incoming call). Numbers in Android's own block list are stopped earlier by the system; this also covers the
 * app's own list. Rejected calls still go to the call log.
 */
class GatewayCallScreeningService : CallScreeningService() {
    override fun onScreenCall(details: Call.Details) {
        val incoming = details.callDirection == Call.Details.DIRECTION_INCOMING
        val graph = applicationContext.telephonyGraph()
        val blocked = incoming && runCatching { graph.blockList.isBlocked(details.handle?.schemeSpecificPart) }.getOrDefault(false)
        val decision = ScreeningDecision.of(incoming, blocked)
        graph.log.event(TelEvent.CALL_SCREENED, LogField.flag("reject", decision.reject))
        respondToCall(details, CallResponse.Builder()
            .setDisallowCall(decision.reject).setRejectCall(decision.reject).setSkipNotification(decision.reject)
            .setSkipCallLog(false).build())
    }
}

/** Telecom's ACTION_SHOW_MISSED_CALLS_NOTIFICATION for the default phone app. */
class MissedCallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != TelecomManager.ACTION_SHOW_MISSED_CALLS_NOTIFICATION) return
        val count = intent.getIntExtra(TelecomManager.EXTRA_NOTIFICATION_COUNT, 0)
        val number = intent.getStringExtra(TelecomManager.EXTRA_NOTIFICATION_PHONE_NUMBER)
        val callBack = intent.getParcelableExtra(MissedCalls.EXTRA_CALL_BACK, PendingIntent::class.java)
        val clear = intent.getParcelableExtra(MissedCalls.EXTRA_CLEAR, PendingIntent::class.java)
        val plan = MissedCalls.plan(count, number, callBack != null)
        val g = context.applicationContext.telephonyGraph()
        g.log.event(TelEvent.MISSED_CALLS, LogField.num("count", count.toLong()))
        g.missedCalls.onTelecomCount(count)
        val pending = goAsync()
        // The caller's name from the contacts is a provider query: off the main thread.
        Thread {
            try {
                val name = plan?.number?.let { n -> runCatching { g.contacts.nameFor(n) }.getOrNull() }
                g.callNotifications.showMissed(plan, name, callBack, clear)
            } finally {
                pending.finish()
            }
        }.start()
    }
}
