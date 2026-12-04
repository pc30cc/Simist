// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
package com.example.simcompanion.gateway.telephony.calls

/**
 * Calls and their opaque ids. Only [register] adds a call; looking an id up never does. (The original learned this on
 * a device: a state callback posted after `onCallRemoved` re-added the ended call under a new id, where it stayed
 * "going" for hours.)
 *
 * Unlike the original's `chooseCall`, there is no "the only call there is" fallback for an unknown id: a command names
 * a specific call, and a late command for an ended call must never touch a later one (spec §13 "Calls").
 */
class CallTable<C : Any>(private val newId: () -> String) {
    private val byId = LinkedHashMap<String, C>()
    private val ids = HashMap<C, String>()

    @Synchronized
    fun register(c: C): String = ids[c] ?: newId().also { ids[c] = it; byId[it] = c }

    @Synchronized
    fun idOf(c: C): String? = ids[c]

    @Synchronized
    operator fun get(id: String): C? = byId[id]

    @Synchronized
    fun values(): List<C> = byId.values.toList()

    @Synchronized
    fun remove(c: C): String? = ids.remove(c)?.also { byId.remove(it) }

    /** Removes every call Android no longer has ([live]) and returns them with their ids. */
    @Synchronized
    fun pruneTo(live: Collection<C>): List<Pair<C, String>> {
        val keep = live.toSet()
        return ids.entries.filter { it.key !in keep }.map { it.key to it.value }.onEach { remove(it.first) }
    }
}
