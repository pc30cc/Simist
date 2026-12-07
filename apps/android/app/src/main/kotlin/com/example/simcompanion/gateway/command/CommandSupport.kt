package com.example.simcompanion.gateway.command

import com.example.simcompanion.gateway.telephony.common.KeyValueStore
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.journal.JournalPolicy
import java.security.MessageDigest

/**
 * Settings of the command router (WS-C). Values are PROPOSED until tuned with device data.
 *
 * Freshness (spec §13 "Timers", WS-T Q3): a command's age is judged on the session clock, never a wall clock. Both
 * sides start their session clock when the handshake ends (`LinkDriver.beginNegotiation`); the envelope carries the
 * sender's `sent_session_ms`. A command is fresh while `now <= sent + ttl + tolerance`, where `ttl` is the envelope's
 * `ttl_ms` clamped to [horizonMs] (0 = the horizon). A command stamped more than [toleranceMs] in the future is also
 * refused: the two clocks disagree, so its age cannot be judged.
 */
data class CommandPolicy(
    /** The command validity / retry horizon. Must stay far below the journal retention (spec §13). */
    val horizonMs: Long = 30_000,
    /** Allowed disagreement of the two session clocks (handshake end on each side, one radio round trip apart). */
    val toleranceMs: Long = 2_000,
    /** How long an operation's later updates are followed after its command. */
    val watchMs: Long = 30 * 60_000,
    /** Poll interval for journal changes that have no listener (call outcomes, deadlines). */
    val tickMs: Long = 1_000,
    /** Largest envelope the router builds for a page (the driver's own limit is 64 KiB and the peer's record limit). */
    val pageBudgetBytes: Int = 60_000,
    val journalRetentionMs: Long = JournalPolicy().retentionMillis,
) {
    init {
        require(horizonMs in 1 until journalRetentionMs) { "the command horizon must be shorter than the journal retention" }
        require(toleranceMs in 0 until horizonMs)
    }

    /** True when a command sent at [sentSessionMs] with [ttlMs] is still valid at [nowSessionMs]. */
    fun isFresh(sentSessionMs: Long, ttlMs: Long, nowSessionMs: Long): Boolean {
        if (sentSessionMs > nowSessionMs + toleranceMs) return false
        val ttl = if (ttlMs in 1..horizonMs) ttlMs else horizonMs
        return nowSessionMs <= sentSessionMs + ttl + toleranceMs
    }
}

/** Allowlisted router events (spec §23 "Logs"): only opaque ids, counts, flags and enum names, as `TelephonyLog`. */
enum class CommandEvent {
    SESSION_ACTIVE, SESSION_INACTIVE, AUTHORIZATION_PENDING, UNAUTHORIZED_BODY, COMMAND, CONFLICT, SEND_FAILED,
    SYNC, CURSOR_INVALID, EPOCH_NEW, EPOCH_REVOKED, EVENT, UPDATE, CALL, STATUS, MISSED, DATASET_CHANGED,
}

interface CommandLog {
    fun event(event: CommandEvent, vararg fields: LogField)
}

class AndroidCommandLog : CommandLog {
    override fun event(event: CommandEvent, vararg fields: LogField) {
        android.util.Log.i(TAG, event.name + fields.joinToString("") { " $it" })
    }

    companion object {
        const val TAG = "SC-CMD"
    }
}

internal fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

internal fun String.unhex(): ByteArray? {
    if (length % 2 != 0) return null
    return ByteArray(length / 2) { i -> substring(2 * i, 2 * i + 2).toIntOrNull(16)?.toByte() ?: return null }
}

internal fun sha256Hex(b: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(b).hex()

/** Whether the current session belongs to the stored pairing (the router never runs commands otherwise). */
sealed interface PairingAuthorization {
    /** An authenticated session of the stored, committed pairing; [peerKeyHash] identifies the pinned companion key. */
    data class Authorized(val peerKeyHash: String) : PairingAuthorization

    /** A pairing is being committed right now (key confirmed, PAIRED not yet published): ask again shortly. */
    data object Pending : PairingAuthorization

    /** No pairing (never paired, unpaired, revoked, repair required): no command runs. */
    data object None : PairingAuthorization
}

/**
 * Authorization epochs (spec §18 "Deletion versus duplicate prevention", WS-T Q4), decided conservatively:
 *
 * - The journal's peer identity is `e:<epoch id>`, a random 16-byte id, never the key itself.
 * - Every committed pairing starts a NEW epoch ([beginPairing]), also when the same iPhone pairs again: an operation
 *   id of an old pairing can never match, replay or run in a new one.
 * - Unpair [revoke]s the epoch at once (GatewayPairing FORGET_PEER, CommandHost.forgetPairing; PRIVACY_DATA_MAP RG3),
 *   and so does a gateway start without a paired companion (GatewayPairing), and the router when it finds no pairing
 *   ([PairingAuthorization.None]: a command, or any session change, the close after Unpair included); the next pairing
 *   then gets a new one in any case.
 * - A session whose pinned companion key differs from the epoch's key also gets a new epoch ([current]).
 * - Sim references, the event sequence and the contacts version are kept per epoch, so they are local to one pairing.
 *   [revoke] removes those of every epoch, and a new epoch removes those of every other epoch (also any left by a write
 *   that raced an Unpair, or by builds before this rule), so none outlives its pairing past the next Unpair or pairing.
 * Old epochs' journal entries are content-free and age out with the journal's retention.
 */
class AuthorizationEpochs(private val store: KeyValueStore, private val newId: () -> ByteArray, private val log: CommandLog) {
    private fun stored(): Pair<String, String>? = store.getStrings(KEY).singleOrNull()?.split(':', limit = 2)
        ?.takeIf { it.size == 2 && it[0].length == 32 }?.let { it[0] to it[1] }

    /** The stored epoch id; null before the first authorized session and after [revoke]. */
    @Synchronized
    fun id(): String? = stored()?.first

    /** The stored epoch when it belongs to the pairing with [peerKeyHash], else null (none, or another key's). */
    @Synchronized
    fun matching(peerKeyHash: String): String? = stored()?.takeIf { it.second == peerKeyHash }?.first

    /** The epoch for a session of the pairing with [peerKeyHash]; a new one when none matches. */
    @Synchronized
    fun current(peerKeyHash: String): String = matching(peerKeyHash) ?: mint(peerKeyHash)

    /** A pairing with [peerKeyHash] was just committed: always a new epoch. */
    @Synchronized
    fun beginPairing(peerKeyHash: String): String = mint(peerKeyHash)

    /** No pairing (Unpair, or none found): the epoch and its key's hash go, and every epoch's SIM refs and sequence. */
    @Synchronized
    fun revoke() {
        val had = store.getStrings(KEY).isNotEmpty()
        if (had) store.remove(KEY)
        val removed = forgetEpochData(keep = null)
        if (had || removed > 0) log.event(CommandEvent.EPOCH_REVOKED, LogField.num("removed", removed.toLong()))
    }

    private fun mint(peerKeyHash: String): String {
        val id = newId().hex()
        require(id.length == 32)
        store.putStrings(KEY, setOf("$id:$peerKeyHash"))
        val removed = forgetEpochData(keep = id)
        log.event(CommandEvent.EPOCH_NEW, LogField.id("epoch", id.take(8)), LogField.num("removed", removed.toLong()))
        return id
    }

    /** Removes the SIM references, event sequences and contacts versions of every epoch but [keep]; returns how many keys went. */
    private fun forgetEpochData(keep: String?): Int {
        val kept = keep?.let { setOf(SimRefs.keyFor(it), EventSequence.keyFor(it), EventSequence.contactsKeyFor(it)) } ?: emptySet()
        val doomed = (store.keys(SimRefs.KEY_PREFIX) + store.keys(EventSequence.KEY_PREFIX) +
            store.keys(EventSequence.CONTACTS_KEY_PREFIX)) - kept
        doomed.forEach(store::remove)
        return doomed.size
    }

    companion object {
        const val KEY = "cmd_epoch"

        /** The journal's peer identity for [epoch]. */
        fun peerId(epoch: String) = "e:$epoch"
    }
}

/**
 * Opaque SIM references (MESSAGES.md §3 "ref"): random bytes per subscription id and epoch, persisted so the companion's
 * choice of SIM stays valid across sessions of one pairing. Never a subscription id, ICCID, IMSI or number.
 */
class SimRefs(private val store: KeyValueStore, private val random: (Int) -> ByteArray) {
    private fun key(epoch: String) = keyFor(epoch)

    private fun table(epoch: String): Map<Int, String> = store.getStrings(key(epoch)).mapNotNull {
        val (s, r) = it.split(':', limit = 2).takeIf { p -> p.size == 2 } ?: return@mapNotNull null
        s.toIntOrNull()?.let { sub -> sub to r }
    }.toMap()

    @Synchronized
    fun refFor(epoch: String, subscriptionId: Int): ByteArray {
        val t = table(epoch)
        t[subscriptionId]?.unhex()?.let { return it }
        val r = random(REF_BYTES)
        store.putStrings(key(epoch), store.getStrings(key(epoch)) + "$subscriptionId:${r.hex()}")
        return r
    }

    /** The subscription id behind [ref], or null when this epoch never issued it. */
    @Synchronized
    fun subscriptionFor(epoch: String, ref: ByteArray): Int? {
        val h = ref.hex()
        return table(epoch).entries.firstOrNull { it.value == h }?.key
    }

    companion object {
        const val REF_BYTES = 12
        const val KEY_PREFIX = "cmd_simrefs_"
        fun keyFor(epoch: String) = KEY_PREFIX + epoch
    }
}

/**
 * Opaque call references: random bytes per gateway call id, in memory (a call does not outlive the process that
 * observed it). A reference is never reused for another call (MESSAGES.md §5.5). Bounded.
 */
class CallRefs(private val random: (Int) -> ByteArray, private val capacity: Int = 256) {
    private val byCall = LinkedHashMap<String, String>()

    @Synchronized
    fun refFor(callId: String): ByteArray {
        byCall[callId]?.let { return it.unhex()!! }
        val r = random(SimRefs.REF_BYTES)
        byCall[callId] = r.hex()
        while (byCall.size > capacity) byCall.remove(byCall.keys.first())
        return r
    }

    @Synchronized
    fun callFor(ref: ByteArray): String? {
        val h = ref.hex()
        return byCall.entries.firstOrNull { it.value == h }?.key
    }
}

/**
 * The per-epoch event sequence of `sms_event` and `dataset_changed` (MESSAGES.md §5.3), persisted; with it the address
 * book version the epoch last saw, which decides `dataset_changed(CONTACTS)` (a hash of raw contact row ids and versions:
 * no name, number or account).
 */
class EventSequence(private val store: KeyValueStore) {
    @Synchronized
    fun next(epoch: String): Long {
        val k = keyFor(epoch)
        val n = store.getLong(k, 0) + 1
        store.putLong(k, n)
        return n
    }

    /** The contacts version recorded for [epoch], or null before its first authorized session read one. */
    @Synchronized
    fun contactsVersion(epoch: String): String? = store.getStrings(contactsKeyFor(epoch)).singleOrNull()

    @Synchronized
    fun setContactsVersion(epoch: String, version: String) = store.putStrings(contactsKeyFor(epoch), setOf(version))

    companion object {
        const val KEY_PREFIX = "cmd_event_seq_"
        const val CONTACTS_KEY_PREFIX = "cmd_contacts_seen_"
        fun keyFor(epoch: String) = KEY_PREFIX + epoch
        fun contactsKeyFor(epoch: String) = CONTACTS_KEY_PREFIX + epoch
    }
}

/**
 * The sync cursor (MESSAGES.md §5.3: opaque, gateway-minted): `"SC"`, version 1, dataset, the first 4 bytes of the
 * epoch id, the last id delivered (8 bytes, big endian). A cursor of another epoch or dataset is invalid.
 */
object SyncCursor {
    private const val LEN = 16

    fun encode(dataset: Int, epoch: String, lastId: Long): ByteArray {
        val out = ByteArray(LEN)
        out[0] = 'S'.code.toByte(); out[1] = 'C'.code.toByte(); out[2] = 1; out[3] = dataset.toByte()
        epoch.unhex()!!.copyInto(out, 4, 0, 4)
        for (i in 0 until 8) out[8 + i] = (lastId ushr (56 - 8 * i)).toByte()
        return out
    }

    /** The last id, 0 for an empty cursor, or null when the cursor is not one of this epoch's for [dataset]. */
    fun decode(cursor: ByteArray, dataset: Int, epoch: String): Long? {
        if (cursor.isEmpty()) return 0
        if (cursor.size != LEN || cursor[0] != 'S'.code.toByte() || cursor[1] != 'C'.code.toByte() || cursor[2] != 1.toByte()) return null
        if (cursor[3] != dataset.toByte()) return null
        if (!cursor.copyOfRange(4, 8).contentEquals(epoch.unhex()!!.copyOfRange(0, 4))) return null
        var v = 0L
        for (i in 0 until 8) v = (v shl 8) or (cursor[8 + i].toLong() and 0xff)
        return v.takeIf { it >= 0 }
    }
}
