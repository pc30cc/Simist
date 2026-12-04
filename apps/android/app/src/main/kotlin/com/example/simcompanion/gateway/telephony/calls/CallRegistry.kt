// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
package com.example.simcompanion.gateway.telephony.calls

import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import java.util.concurrent.CopyOnWriteArrayList

/**
 * One carrier call as the telephony layer sees it: the values it reads and the actions it can ask for. The in-call
 * service wraps `android.telecom.Call` in [AndroidPlatformCall]; tests use a fake. Equality must be the identity of
 * the underlying platform call.
 */
interface PlatformCall {
    val platformState: Int
    val platformDirection: Int
    /** The number Telecom shows for the call, null when withheld. */
    val number: String?
    val subscriptionId: Int?
    val canHold: Boolean
    /** Telecom's connect time (wall clock), 0 before the call connects. */
    val connectTimeMillis: Long
    val disconnectCode: Int?
    val disconnectTone: Int?
    /** The operation id this app put into the outgoing call's extras when it placed the call, if Telecom kept it. */
    val operationIdExtra: String?

    fun answer()
    fun reject()
    fun disconnect()
    fun hold()
    fun unhold()
    fun playDtmf(digit: Char)
    fun stopDtmf()
}

/**
 * The gateway's call records: opaque ids, revisions and observers. Not a singleton (the original's `object
 * CallRegistry`): the composition root owns one, and the in-call service feeds it.
 *
 * Kept from the original: only [onAdded] registers a call; a callback for a removed call is ignored; [prune] ends
 * calls Android no longer lists, so a missed removal never leaves a call "going" for hours.
 */
class CallRegistry(newId: () -> String, private val log: TelephonyLog, private val endedMemory: Int = 64) {
    private val table = CallTable<PlatformCall>(newId)
    private val latest = HashMap<String, CallSnapshot>()
    private val endedCalls = LinkedHashMap<String, CallSnapshot>()
    private val origins = HashMap<String, String>()
    private val observers = CopyOnWriteArrayList<CallObserver>()

    /** The in-call service's current call list, or null when no in-call service is bound (Telecom has no calls for us). */
    @Volatile
    var liveCalls: (() -> List<PlatformCall>)? = null

    /** Whether an in-call service is bound: without it no call action can be executed. */
    val serviceBound: Boolean get() = liveCalls != null

    fun addObserver(o: CallObserver) { observers += o }
    fun removeObserver(o: CallObserver) { observers -= o }

    // Observers are called after the lock is released: an observer (the command executor) holds its own lock while
    // it calls into the registry, so calling observers under this lock could deadlock across threads.
    private val lock = Any()

    fun onAdded(c: PlatformCall): CallSnapshot {
        val snap = synchronized(lock) {
            val id = table.register(c)
            c.operationIdExtra?.let { origins.putIfAbsent(id, it) }
            log.event(TelEvent.CALL_ADDED, LogField.id("call", id), LogField.num("state", c.platformState.toLong()))
            publish(id, c, removed = false)?.also { pending(it) } ?: (latest[id] ?: endedCalls[id])!!
        }
        flush()
        return snap
    }

    /** A state or details change. Null (and nothing published) for a call this registry does not track. */
    fun onChanged(c: PlatformCall): CallSnapshot? = notifying {
        val id = table.idOf(c) ?: return@notifying null
        publish(id, c, removed = false)
    }

    fun onRemoved(c: PlatformCall): CallSnapshot? = notifying {
        val id = table.remove(c) ?: return@notifying null
        log.event(TelEvent.CALL_REMOVED, LogField.id("call", id))
        publish(id, c, removed = true)
    }

    /** Ends every tracked call Android no longer has (the in-call service's list is the truth). */
    fun prune(): List<CallSnapshot> {
        val out = synchronized(lock) { pruneLocked() }
        out.forEach(::pending)
        flush()
        return out
    }

    private fun pruneLocked(): List<CallSnapshot> {
        val source = liveCalls
        val live = if (source == null) emptyList() else runCatching { source() }.getOrNull() ?: return emptyList()
        return table.pruneTo(live).mapNotNull { (c, id) ->
            log.event(TelEvent.CALL_PRUNED, LogField.id("call", id))
            publish(id, c, removed = true)
        }
    }

    /** Records which CALL_PLACE operation produced [callId] (when Telecom dropped the extra) and republishes. */
    fun attachOrigin(callId: String, operationId: String): CallSnapshot? = notifying {
        if (origins.putIfAbsent(callId, operationId) != null) return@notifying null
        val c = table[callId] ?: return@notifying null
        publish(callId, c, removed = false)
    }

    fun call(callId: String): PlatformCall? = synchronized(lock) { table[callId] }

    fun snapshot(callId: String): CallSnapshot? = synchronized(lock) { latest[callId] ?: endedCalls[callId] }

    fun isEnded(callId: String): Boolean = synchronized(lock) { callId in endedCalls }

    /** Live calls, after a prune. */
    fun list(): List<CallSnapshot> {
        prune()
        return synchronized(lock) { table.values().mapNotNull { c -> table.idOf(c)?.let { latest[it] } } }
    }

    private val outbox = ThreadLocal.withInitial { ArrayList<CallSnapshot>() }

    private fun pending(s: CallSnapshot) { outbox.get() += s }

    private fun flush() {
        val box = outbox.get()
        if (box.isEmpty()) return
        val out = box.toList()
        box.clear()
        for (s in out) observers.forEach { it.onCall(s) }
    }

    private inline fun notifying(block: () -> CallSnapshot?): CallSnapshot? {
        val snap = synchronized(lock) { block() }
        snap?.let(::pending)
        flush()
        return snap
    }

    private fun publish(id: String, c: PlatformCall, removed: Boolean): CallSnapshot? {
        val prev = latest[id] ?: endedCalls[id]
        var state = CallStates.of(c.platformState, c.disconnectCode)
        if (removed && !state.ended) state = CallState.ENDED
        val built = CallSnapshot(
            callId = id,
            revision = 0,
            direction = CallStates.direction(c.platformDirection),
            state = state,
            subscriptionId = c.subscriptionId,
            number = c.number?.takeIf { it.isNotBlank() },
            supportedActions = CallStates.actions(state, c.canHold),
            connectedAtWallMillis = c.connectTimeMillis.takeIf { it > 0 },
            endCause = if (state.ended) CallStates.endCause(c.disconnectCode) else null,
            endTone = if (state.ended) c.disconnectTone?.let(CallTone::of) else null,
            originatingOperationId = origins[id],
        )
        if (prev != null && prev.copy(revision = 0) == built) {
            if (removed) moveToEnded(id, prev)
            return null
        }
        val snap = built.copy(revision = (prev?.revision ?: 0) + 1)
        if (removed || state.ended) moveToEnded(id, snap) else latest[id] = snap
        if (!removed && prev != null) log.event(TelEvent.CALL_CHANGED, LogField.id("call", id), LogField.enum("state", state))
        return snap
    }

    private fun moveToEnded(id: String, snap: CallSnapshot) {
        latest.remove(id)
        endedCalls[id] = snap
        while (endedCalls.size > endedMemory) origins.remove(endedCalls.keys.first().also { endedCalls.remove(it) })
    }
}
