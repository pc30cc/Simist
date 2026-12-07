package com.example.simcompanion.synthrun

import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * One typed record of the gateway's debug history (docs/lab/BAT-1-design.md section 4.1): its kind and its fields in
 * their fixed order. A value is an Int, a Long, a Boolean, an enum word ([JsonLine.WORD]), a list of Ints or Longs, or
 * null. Never a log line, free text or an identifier: [JsonLine] refuses any other string.
 */
class Rec(val kind: String, val fields: List<Pair<String, Any?>>) {
    constructor(kind: String, vararg fields: Pair<String, Any?>) : this(kind, fields.toList())

    /** A numeric field, or null when it is absent. */
    fun long(key: String): Long? = (fields.firstOrNull { it.first == key }?.second as? Number)?.toLong()

    /** `{"k":KIND,<fields>}`: the form of the shared fixture's expected records (no "v", "i" or clocks). */
    fun json(): String = JsonLine.encode(listOf("k" to kind) + fields)

    override fun toString(): String = json()
}

/** A history record's JSON: one object, keys in the given order, typed values only. */
object JsonLine {
    /** An enum word: the only strings a record may hold (states, events, reasons as fixed words). */
    val WORD = Regex("^[A-Za-z0-9_.-]{1,40}$")
    private val KEY = Regex("^[a-z_]{1,16}$")

    fun encode(pairs: List<Pair<String, Any?>>): String {
        val b = StringBuilder(128).append('{')
        pairs.forEachIndexed { n, (k, v) ->
            require(KEY.matches(k)) { "not a record key" }
            if (n > 0) b.append(',')
            b.append('"').append(k).append("\":")
            value(b, v)
        }
        return b.append('}').toString()
    }

    private fun value(b: StringBuilder, v: Any?) {
        when (v) {
            null -> b.append("null")
            is Boolean -> b.append(if (v) "true" else "false")
            is Int, is Long -> b.append(v.toString())
            is String -> {
                // Never free text: a string outside the word form is refused, not escaped.
                require(WORD.matches(v)) { "not an enum word" }
                b.append('"').append(v).append('"')
            }
            is List<*> -> {
                b.append('[')
                v.forEachIndexed { n, x ->
                    require(x is Int || x is Long) { "lists hold numbers only" }
                    if (n > 0) b.append(',')
                    b.append(x.toString())
                }
                b.append(']')
            }
            else -> throw IllegalArgumentException("not a record value type")
        }
    }
}

/** The gateway's clocks for a record: `t` elapsedRealtime (counts deep sleep), `up` uptimeMillis (does not), `w` wall. */
interface RunClock {
    fun elapsedMs(): Long
    fun uptimeMs(): Long
    fun wallMs(): Long
}

/** What is in the current file when the history first uses it. */
data class Opened(val records: Int, val bytes: Long, val softCap: Boolean = false, val hardCap: Boolean = false)

/** Where the history's lines go: the app's `noBackupFilesDir` ([FileHistoryStore]) or memory (tests). */
interface HistoryStore {
    /** Opens the current file: its records, bytes and caps already written. Null when it cannot be read now. */
    fun open(): Opened?

    /** Appends one whole line (with its `\n`) in one write; false when it was not written. */
    fun append(line: ByteArray): Boolean

    /** Starts a new file; the current one becomes the previous generation (one kept). False when it failed. */
    fun rotate(): Boolean
}

/**
 * The caps of section 4.1: 20 000 records or 2 MiB per file. Link, power and app records ([Rec.kind] in [SOFT_KINDS])
 * stop at 18 000 records (or 90 % of the bytes) and write one `cap{level:"soft"}`; every other record goes on to the
 * hard cap, which writes the file's last record, `cap{level:"hard"}`. One record is at most [MAX_RECORD_BYTES].
 */
data class Caps(
    val softRecords: Int = 18_000,
    val hardRecords: Int = 20_000,
    val hardBytes: Long = 2L * 1024 * 1024,
) {
    val softBytes: Long get() = hardBytes / 10 * 9

    companion object {
        const val MAX_RECORD_BYTES = 400
        val SOFT_KINDS = setOf("link", "power", "app", "pd")
    }
}

/**
 * The gateway's debug history (BAT-1 design section 4.2): one JSON object per line, `{"v":1,"i":N,"k":KIND,"t":…,
 * "up":…,"w":…,<fields>}`. [append] takes the clocks when it is called, so a tapped line's record has the time it was
 * logged; each record is one write under this object's lock, never fsynced. `i` counts the file's records from 0 and goes
 * on from the file's count after a process restart. Debug builds only (the app takes this module only in debug).
 */
class RunHistory(
    private val store: HistoryStore,
    private val clock: RunClock,
    private val caps: Caps = Caps(),
) {
    private var opened = false
    private var records = 0
    private var bytes = 0L
    private var softCapped = false
    private var hardCapped = false
    private var failures = 0

    /** Records in the current file (0 before it was first opened). */
    @get:Synchronized
    val recordCount: Int get() = records

    /** Appends that were not written (store failures), since this object was made. */
    @get:Synchronized
    val writeFailures: Int get() = failures

    /** Appends [rec] with the clocks of now. False when it was not written (a cap, a failure, an unreadable file). */
    @Synchronized
    fun append(rec: Rec): Boolean {
        val t = clock.elapsedMs()
        val up = clock.uptimeMs()
        val w = clock.wallMs()
        if (!ensureOpen() || hardCapped) return false
        val line = encode(records, rec, t, up, w)
        if (records + 1 >= caps.hardRecords || bytes + line.size + Caps.MAX_RECORD_BYTES > caps.hardBytes) {
            hardCapped = true
            write(encode(records, Rec("cap", "level" to "hard"), t, up, w))
            return false
        }
        if (rec.kind in Caps.SOFT_KINDS && (records >= caps.softRecords || bytes + line.size > caps.softBytes)) {
            if (!softCapped) {
                softCapped = true
                write(encode(records, Rec("cap", "level" to "soft"), t, up, w))
            }
            return false
        }
        return write(line)
    }

    /**
     * Starts a new file, keeping the current one as the previous generation; the current file's record count, or null
     * when the store could not start a new file (counted as a write failure): the current file then stays, with its
     * count and caps, so its next record still gets the next index.
     */
    @Synchronized
    fun rotate(): Int? {
        ensureOpen()
        val previous = records
        if (!store.rotate()) {
            failures++
            return null // the current file goes on: no reset of its count, bytes or caps
        }
        opened = true
        records = 0
        bytes = 0
        softCapped = false
        hardCapped = false
        return previous
    }

    private fun ensureOpen(): Boolean {
        if (opened) return true
        val o = store.open() ?: return false
        opened = true
        records = o.records
        bytes = o.bytes
        softCapped = o.softCap
        hardCapped = o.hardCap
        return true
    }

    private fun write(line: ByteArray): Boolean {
        if (!store.append(line)) {
            failures++
            return false
        }
        records++
        bytes += line.size
        return true
    }

    private fun encode(i: Int, rec: Rec, t: Long, up: Long, w: Long): ByteArray {
        val head = listOf<Pair<String, Any?>>("v" to VERSION, "i" to i, "k" to rec.kind, "t" to t, "up" to up, "w" to w)
        val bytes = (JsonLine.encode(head + rec.fields) + "\n").toByteArray(Charsets.UTF_8)
        require(bytes.size <= Caps.MAX_RECORD_BYTES) { "record longer than ${Caps.MAX_RECORD_BYTES} B" }
        return bytes
    }

    companion object {
        const val VERSION = 1
    }
}

/** A history in memory (tests). [rotatable] false: a new file cannot be started (the current one stays). */
class MemoryHistoryStore(
    var readable: Boolean = true,
    var writable: Boolean = true,
    var rotatable: Boolean = true,
) : HistoryStore {
    val lines = mutableListOf<String>()
    val previous = mutableListOf<String>()

    override fun open(): Opened? = if (!readable) null else Opened(lines.size, lines.sumOf { it.toByteArray().size.toLong() })

    override fun append(line: ByteArray): Boolean {
        if (!writable) return false
        lines += String(line, Charsets.UTF_8)
        return true
    }

    override fun rotate(): Boolean {
        if (!rotatable) return false
        previous.clear()
        previous += lines
        lines.clear()
        return true
    }
}

/**
 * The history's file in [dir] (the app's `noBackupFilesDir`: credential-encrypted storage, never backed up), and one
 * previous generation next to it. Each line is appended with one write of a stream opened for it (no fsync). A file whose
 * last line was cut off (a power loss in the write) gets its `\n` first, so `i` stays the line number; the cut line
 * itself fails the report's schema check.
 */
class FileHistoryStore(private val dir: () -> File) : HistoryStore {
    constructor(dir: File) : this({ dir })

    val file: File get() = File(dir(), FILE)
    val previousFile: File get() = File(dir(), PREVIOUS_FILE)

    override fun open(): Opened? = try {
        val f = file
        if (!f.exists()) {
            Opened(0, 0)
        } else {
            var data = f.readBytes()
            if (data.isNotEmpty() && data.last() != '\n'.code.toByte()) {
                FileOutputStream(f, true).use { it.write('\n'.code) }
                data += '\n'.code.toByte()
            }
            val text = String(data, Charsets.UTF_8)
            val lines = text.split('\n').dropLast(1)
            Opened(
                records = lines.size,
                bytes = data.size.toLong(),
                softCap = lines.any { it.contains("\"k\":\"cap\"") && it.contains("\"level\":\"soft\"") },
                hardCap = lines.any { it.contains("\"k\":\"cap\"") && it.contains("\"level\":\"hard\"") },
            )
        }
    } catch (e: IOException) {
        null
    }

    override fun append(line: ByteArray): Boolean = try {
        FileOutputStream(file, true).use { it.write(line) }
        true
    } catch (e: IOException) {
        false
    }

    override fun rotate(): Boolean {
        val f = file
        if (!f.exists()) return true
        val p = previousFile
        if (p.exists() && !p.delete()) return false
        return f.renameTo(p)
    }

    companion object {
        const val FILE = "sc-synth-history-v1.jsonl"
        const val PREVIOUS_FILE = "sc-synth-history-v1.prev.jsonl"
    }
}
