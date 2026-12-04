package com.example.simcompanion.gateway.telephony.journal

import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyClock
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import java.io.File
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * The durable operation journal (spec §13): deduplication by operation id, persisted before every side effect,
 * honest unknown outcomes after a crash, a reboot or a missing result.
 *
 * Every write goes to the [JournalStore] before the method returns, so a caller that persisted SUBMITTING and then
 * crossed the side-effect boundary is covered by [recover] if the process dies there.
 */
class OperationJournal(
    private val store: JournalStore,
    private val clock: TelephonyClock,
    private val log: TelephonyLog,
    private val policy: JournalPolicy = JournalPolicy(),
) {
    private val entries = LinkedHashMap<OperationKey, JournalEntry>()
    private var nextRequestCode = 1

    /**
     * True when the journal could not be read or written: the executors then refuse every new sensitive command
     * (JOURNAL_UNAVAILABLE) instead of running without duplicate protection. An unreadable file is left as it is.
     */
    @Volatile
    var unavailable: Boolean = false
        private set

    init {
        try {
            val s = store.load()
            nextRequestCode = s.nextRequestCode.coerceAtLeast(1)
            for (e in s.entries) entries[e.key] = e
        } catch (e: Exception) {
            unavailable = true
            log.event(TelEvent.JOURNAL_STORE_ERROR, LogField.flag("load", true))
        }
    }

    sealed interface Begin {
        /** A new operation, now persisted as ACCEPTED. */
        data class New(val entry: JournalEntry) : Begin
        /** The same id with the same intent: return the existing state, execute nothing (spec §13). */
        data class Existing(val entry: JournalEntry) : Begin
        /** The same id with another intent: a protocol violation; nothing executed and the entry is unchanged. */
        data class Mismatch(val existing: JournalEntry) : Begin
    }

    @Synchronized
    fun begin(key: OperationKey, fingerprint: String): Begin {
        entries[key]?.let { return if (it.fingerprint == fingerprint) Begin.Existing(it) else Begin.Mismatch(it) }
        val now = clock.wallMillis()
        val e = JournalEntry(key, fingerprint, OperationState.ACCEPTED, now, now)
        entries[key] = e
        persist()
        return Begin.New(e)
    }

    /** Records a refusal for a new operation (validation failed): the same id retried returns the same refusal. */
    @Synchronized
    fun refuse(key: OperationKey, refusal: Refusal): JournalEntry? =
        transition(key, OperationState.REFUSED) { it.copy(refusal = refusal) }

    /**
     * Moves [key] to [next], applying [change]. Returns the new entry, or null when the entry is unknown or the move
     * is not allowed by the state machine (a late or duplicate callback): such a call changes nothing and is logged.
     */
    @Synchronized
    fun transition(key: OperationKey, next: OperationState, change: (JournalEntry) -> JournalEntry = { it }): JournalEntry? {
        val cur = entries[key] ?: return null.also { log.event(TelEvent.JOURNAL_IGNORED, LogField.enum("to", next)) }
        if (!cur.state.canMoveTo(next)) {
            log.event(TelEvent.JOURNAL_IGNORED, LogField.id("op", key.operationId), LogField.enum("from", cur.state),
                LogField.enum("to", next))
            return null
        }
        val updated = change(cur).copy(key = cur.key, fingerprint = cur.fingerprint, state = next,
            updatedWallMillis = clock.wallMillis())
        entries[key] = updated
        persist()
        return updated
    }

    /** Updates fields without a state change (progress of SMS segments while waiting). */
    @Synchronized
    fun update(key: OperationKey, change: (JournalEntry) -> JournalEntry): JournalEntry? {
        val cur = entries[key] ?: return null
        val updated = change(cur).copy(key = cur.key, fingerprint = cur.fingerprint, state = cur.state,
            updatedWallMillis = clock.wallMillis())
        entries[key] = updated
        persist()
        return updated
    }

    /** Persists SUBMITTING with a result deadline, immediately before the caller crosses the side-effect boundary. */
    @Synchronized
    fun markSubmitting(key: OperationKey, resultTimeoutMillis: Long?, change: (JournalEntry) -> JournalEntry = { it }) =
        transition(key, OperationState.SUBMITTING) {
            change(it).copy(
                bootId = clock.bootId(),
                deadlineElapsedMillis = resultTimeoutMillis?.let { t -> clock.elapsedMillis() + t },
            )
        }

    @Synchronized
    fun get(key: OperationKey): JournalEntry? = entries[key]

    @Synchronized
    fun byRequestCode(code: Int): JournalEntry? = entries.values.firstOrNull { it.requestCode == code }

    @Synchronized
    fun all(): List<JournalEntry> = entries.values.toList()

    /** A fresh PendingIntent request code, persisted so a restarted process never reuses one. */
    @Synchronized
    fun allocateRequestCode(): Int {
        val c = nextRequestCode
        nextRequestCode = if (c >= Int.MAX_VALUE - 1) 1 else c + 1
        persist()
        return c
    }

    /**
     * Run once when the process starts, before any command: what a previous process left unfinished.
     * - ACCEPTED: never submitted (SUBMITTING is persisted before submission) → FAILED, INTERRUPTED_BEFORE_SUBMIT.
     * - SUBMITTING: the process died at the boundary; the effect may have happened → OUTCOME_UNKNOWN.
     * - SUBMITTED from another boot: the platform's callbacks are gone → OUTCOME_UNKNOWN.
     * - SUBMITTED from this boot: callbacks can still arrive (they restart the process); the deadline stays.
     * Nothing is resubmitted (spec §13 "Do not automatically submit again").
     */
    @Synchronized
    fun recover(): List<JournalEntry> {
        val boot = clock.bootId()
        val changed = ArrayList<JournalEntry>()
        for (e in entries.values.toList()) {
            val next = when {
                e.state == OperationState.ACCEPTED -> e.copy(state = OperationState.FAILED,
                    failure = Failure(FailurePhase.INTERRUPTED_BEFORE_SUBMIT))
                e.state == OperationState.SUBMITTING -> e.copy(state = OperationState.OUTCOME_UNKNOWN,
                    uncertain = UncertainReason.INTERRUPTED_DURING_SUBMIT, deadlineElapsedMillis = null)
                e.state == OperationState.SUBMITTED && (boot == null || e.bootId != boot) -> e.copy(
                    state = OperationState.OUTCOME_UNKNOWN, uncertain = UncertainReason.REBOOTED_BEFORE_RESULT,
                    deadlineElapsedMillis = null)
                else -> null
            } ?: continue
            val u = next.copy(updatedWallMillis = clock.wallMillis())
            entries[e.key] = u
            changed += u
            log.event(TelEvent.JOURNAL_RECOVERED, LogField.id("op", e.key.operationId), LogField.enum("kind", e.key.kind),
                LogField.enum("from", e.state), LogField.enum("to", u.state))
        }
        if (changed.isNotEmpty()) persist()
        return changed
    }

    /** SUBMITTED entries past their monotonic deadline → OUTCOME_UNKNOWN. Returns them. */
    @Synchronized
    fun expireDeadlines(): List<JournalEntry> {
        val now = clock.elapsedMillis()
        val boot = clock.bootId()
        val out = ArrayList<JournalEntry>()
        for (e in entries.values.toList()) {
            val d = e.deadlineElapsedMillis ?: continue
            if (e.state != OperationState.SUBMITTED) continue
            if (boot != null && e.bootId == boot && now < d) continue
            val u = e.copy(state = OperationState.OUTCOME_UNKNOWN, uncertain = UncertainReason.NO_RESULT_BEFORE_DEADLINE,
                deadlineElapsedMillis = null, updatedWallMillis = clock.wallMillis())
            entries[e.key] = u
            out += u
            log.event(TelEvent.JOURNAL_EXPIRED, LogField.id("op", e.key.operationId), LogField.enum("kind", e.key.kind))
        }
        if (out.isNotEmpty()) persist()
        return out
    }

    /**
     * Drops settled entries older than the retention window, and the oldest settled ones beyond [JournalPolicy.maxEntries].
     * Unsettled entries are never dropped. Callers must refuse commands older than their retry horizon (shorter than
     * the retention), or a dropped id could be executed again.
     */
    @Synchronized
    fun prune(): Int {
        val cutoff = clock.wallMillis() - policy.retentionMillis
        val before = entries.size
        entries.values.filter { it.state.settled && it.updatedWallMillis < cutoff }.forEach { entries.remove(it.key) }
        if (entries.size > policy.maxEntries) {
            entries.values.filter { it.state.settled }.sortedBy { it.updatedWallMillis }
                .take(entries.size - policy.maxEntries).forEach { entries.remove(it.key) }
        }
        val removed = before - entries.size
        if (removed > 0) {
            persist()
            log.event(TelEvent.JOURNAL_PRUNED, LogField.num("count", removed.toLong()))
        }
        return removed
    }

    private fun persist() {
        if (unavailable) throw JournalWriteException(IllegalStateException("journal unavailable"))
        try {
            store.save(JournalSnapshot(nextRequestCode, entries.values.toList()))
        } catch (e: Exception) {
            log.event(TelEvent.JOURNAL_STORE_ERROR, LogField.flag("save", true))
            unavailable = true
            throw JournalWriteException(e)
        }
    }
}

class JournalWriteException(cause: Throwable) : RuntimeException("journal not writable", cause)

/**
 * HMAC-SHA256 of an operation's canonical intent (spec §13 "Same ID + same canonical intent"). The key is random,
 * per install, in the no-backup directory; the journal then compares intents without storing a number or text.
 * This is a standard MAC used as a keyed fingerprint, not a protocol or handshake.
 */
class IntentFingerprinter(private val key: ByteArray) {
    init {
        require(key.size >= 32) { "fingerprint key too short" }
    }

    /** [parts] are joined unambiguously (length-prefixed) so ("ab","c") and ("a","bc") differ. */
    fun of(vararg parts: String?): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        for (p in parts) {
            val b = (p ?: "\u0000null").toByteArray(Charsets.UTF_8)
            mac.update(byteArrayOf((b.size ushr 24).toByte(), (b.size ushr 16).toByte(), (b.size ushr 8).toByte(), b.size.toByte()))
            mac.update(b)
        }
        return mac.doFinal().joinToString("") { "%02x".format(it) }
    }

    companion object {
        /** Loads the key from [file], creating a random one on first use. */
        fun fromFile(file: File, random: SecureRandom = SecureRandom()): IntentFingerprinter {
            if (file.exists()) {
                val k = file.readBytes()
                if (k.size == 32) return IntentFingerprinter(k)
            }
            file.parentFile?.mkdirs()
            val k = ByteArray(32).also(random::nextBytes)
            file.writeBytes(k)
            return IntentFingerprinter(k)
        }
    }
}
