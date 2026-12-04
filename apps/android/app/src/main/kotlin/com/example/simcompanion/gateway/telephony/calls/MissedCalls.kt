// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/MissedCalls.kt
package com.example.simcompanion.gateway.telephony.calls

import java.util.concurrent.CopyOnWriteArrayList

/**
 * Missed calls. Telecom leaves the missed-call notification to the default phone app: it sends
 * `ACTION_SHOW_MISSED_CALLS_NOTIFICATION` with the count after every missed call, after reading the call log at boot,
 * and with 0 once they were seen. [plan] turns that into what to show; [MissedCallTracker] also counts the calls this
 * app saw end as missed, for the companion.
 */
object MissedCalls {
    /** TelecomManager's EXTRA_CALL_BACK_INTENT / EXTRA_CLEAR_MISSED_CALLS_INTENT (system API names, public values). */
    const val EXTRA_CALL_BACK = "android.telecom.extra.CALL_BACK_INTENT"
    const val EXTRA_CLEAR = "android.telecom.extra.CLEAR_MISSED_CALLS_INTENT"

    /** What to show for [count] missed calls; null takes the notification back. [number] only for exactly one call. */
    data class Plan(val count: Int, val number: String?, val callBack: Boolean)

    fun plan(count: Int, number: String?, hasCallBack: Boolean): Plan? {
        if (count <= 0) return null
        // A withheld or unknown number comes as empty or as a negative presentation code ("-1", "-2"): nothing to call.
        val n = number?.trim()?.takeIf { count == 1 && it.isNotEmpty() && !it.startsWith("-") }
        return Plan(count, n, hasCallBack && n != null)
    }
}

/** A missed call this app observed (an incoming call that ended as MISSED). */
data class MissedCall(val callId: String, val subscriptionId: Int?, val number: String?)

/**
 * Counts missed calls: Telecom's count (authoritative for the notification) and the ones observed here. Observers
 * get each observed missed call and each new Telecom count.
 */
class MissedCallTracker : CallObserver {
    interface Listener {
        fun onMissed(call: MissedCall) {}
        fun onTelecomCount(count: Int) {}
    }

    private val listeners = CopyOnWriteArrayList<Listener>()
    private val seen = LinkedHashSet<String>()

    @Volatile
    var telecomCount: Int = 0
        private set

    fun addListener(l: Listener) { listeners += l }

    override fun onCall(snapshot: CallSnapshot) {
        if (snapshot.direction != CallDirection.INCOMING || snapshot.endCause != EndCause.MISSED) return
        synchronized(seen) {
            if (!seen.add(snapshot.callId)) return
            while (seen.size > 64) seen.remove(seen.first())
        }
        val m = MissedCall(snapshot.callId, snapshot.subscriptionId, snapshot.number)
        listeners.forEach { it.onMissed(m) }
    }

    fun onTelecomCount(count: Int) {
        telecomCount = count.coerceAtLeast(0)
        listeners.forEach { it.onTelecomCount(telecomCount) }
    }
}
