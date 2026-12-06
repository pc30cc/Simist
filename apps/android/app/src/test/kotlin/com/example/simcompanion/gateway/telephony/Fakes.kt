package com.example.simcompanion.gateway.telephony

import com.example.simcompanion.gateway.telephony.calls.PlatformCall
import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.Cancellable
import com.example.simcompanion.gateway.telephony.common.KeyValueStore
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyClock
import com.example.simcompanion.gateway.telephony.common.TelephonyLog
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.common.TelephonyScheduler
import com.example.simcompanion.gateway.telephony.device.SimDirectory
import com.example.simcompanion.gateway.telephony.journal.IntentFingerprinter
import com.example.simcompanion.gateway.telephony.journal.JournalCodec
import com.example.simcompanion.gateway.telephony.journal.JournalSnapshot
import com.example.simcompanion.gateway.telephony.journal.JournalStore

/**
 * Synthetic test data only: the numbers are in the fictional +1 000 000 000x range used by the original's tests, the
 * message texts are made up. Nothing here is a real number, message, contact or key.
 */
object Synthetic {
    const val NUMBER_A = "+10000000001"
    const val NUMBER_B = "+10000000002"
    const val BODY = "synthetic test message"
    /** A long Persian text (multipart) with mixed-direction digits. */
    val PERSIAN_LONG = "پیام آزمایشی شماره ۱۲۳ ".repeat(12)
    val KEY = ByteArray(32) { it.toByte() }
    const val PEER = "peer-test-1"
    const val SUB_A = 11
    const val SUB_B = 12
}

class FakeClock(var wall: Long = 1_000_000L, var elapsed: Long = 50_000L, var boot: Long? = 7L) : TelephonyClock {
    override fun wallMillis() = wall
    override fun elapsedMillis() = elapsed
    override fun bootId() = boot
    fun advance(ms: Long) { wall += ms; elapsed += ms }
}

/** Runs scheduled tasks only when the test advances time. */
class ManualScheduler(private val clock: FakeClock) : TelephonyScheduler {
    private data class Task(val at: Long, val run: () -> Unit, var cancelled: Boolean = false)
    private val tasks = ArrayList<Task>()

    override fun schedule(delayMillis: Long, task: () -> Unit): Cancellable {
        val t = Task(clock.elapsed + delayMillis, task)
        tasks += t
        return Cancellable { t.cancelled = true }
    }

    fun advance(ms: Long) {
        clock.advance(ms)
        while (true) {
            val due = tasks.filter { !it.cancelled && it.at <= clock.elapsed }.minByOrNull { it.at } ?: break
            tasks.remove(due)
            due.run()
        }
    }

    val pending: Int get() = tasks.count { !it.cancelled }
}

/** Keeps the journal as the encoded TJ1 text, so every test also round-trips the file format. */
class MemoryJournalStore : JournalStore {
    var text: String? = null
    var saves = 0
    var failSaves = false

    override fun load(): JournalSnapshot = text?.let(JournalCodec::decode) ?: JournalSnapshot(1, emptyList())
    override fun save(snapshot: JournalSnapshot) {
        if (failSaves) throw java.io.IOException("disk full (test)")
        text = JournalCodec.encode(snapshot)
        saves++
    }
}

class RecordingLog : TelephonyLog {
    val lines = ArrayList<String>()
    override fun event(event: TelEvent, vararg fields: LogField) {
        lines += event.name + " " + fields.joinToString(" ")
    }
    val all: String get() = lines.joinToString("\n")
}

class FakeAccess(
    val roles: MutableSet<TelephonyRole> = mutableSetOf(TelephonyRole.DIALER),
    val permissions: MutableSet<TelephonyPermission> = TelephonyPermission.entries.toMutableSet(),
) : AccessStatus {
    override fun holds(role: TelephonyRole) = role in roles
    override fun granted(permission: TelephonyPermission) = permission in permissions
}

class FakeSims(
    var active: List<Int> = listOf(Synthetic.SUB_A),
    var voice: Int? = Synthetic.SUB_A,
    var sms: Int? = Synthetic.SUB_A,
) : SimDirectory {
    override fun activeSubscriptionIds() = active
    override fun defaultVoiceSubscriptionId() = voice
    override fun defaultSmsSubscriptionId() = sms
}

class MemoryKeyValueStore : KeyValueStore {
    val longs = HashMap<String, Long>()
    val strings = HashMap<String, Set<String>>()
    override fun getLong(key: String, default: Long) = longs[key] ?: default
    override fun putLong(key: String, value: Long) { longs[key] = value }
    override fun getStrings(key: String) = strings[key] ?: emptySet()
    override fun putStrings(key: String, value: Set<String>) { strings[key] = value }
    override fun keys(prefix: String) = (longs.keys + strings.keys).filterTo(HashSet()) { it.startsWith(prefix) }
    override fun remove(key: String) { longs.remove(key); strings.remove(key) }
}

fun fingerprinter() = IntentFingerprinter(Synthetic.KEY)

/** A Telecom call under the test's control. Identity equality, as the real wrapper. */
class FakeCall(
    var state: Int,
    var direction: Int,
    override var number: String? = Synthetic.NUMBER_A,
    override var subscriptionId: Int? = Synthetic.SUB_A,
    override var canHold: Boolean = true,
    override var operationIdExtra: String? = null,
) : PlatformCall {
    val actions = ArrayList<String>()
    var throwOnAction: RuntimeException? = null
    override val platformState get() = state
    override val platformDirection get() = direction
    override var connectTimeMillis: Long = 0
    override var disconnectCode: Int? = null
    override var disconnectTone: Int? = null

    private fun act(a: String) { throwOnAction?.let { throw it }; actions += a }
    override fun answer() = act("answer")
    override fun reject() = act("reject")
    override fun disconnect() = act("disconnect")
    override fun hold() = act("hold")
    override fun unhold() = act("unhold")
    override fun playDtmf(digit: Char) = act("dtmf-start")
    override fun stopDtmf() = act("dtmf-stop")
}
