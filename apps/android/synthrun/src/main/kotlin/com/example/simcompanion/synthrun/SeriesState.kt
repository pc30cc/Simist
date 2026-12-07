package com.example.simcompanion.synthrun

import java.io.File
import java.io.IOException

/**
 * The timed series' state (BAT-1 design section 3.3), kept in `noBackupFilesDir/sc-synth-series-v1.json` so that an alarm
 * which starts a new process finds its series: [id] (1…99, kept across arms), the [plan], the [next] event's index (1 =
 * the first) and its planned time [nextT] (elapsedRealtime), [active], and the clocks of the arm ([armedT], [bootW] =
 * wall − elapsedRealtime) and of the last arm or fire ([lastT]), from which the first record after a reboot sees that
 * the gateway restarted. Written at the arm, at each fire and at the end. Numbers and the plan text only.
 */
data class SeriesState(
    val id: Int,
    val plan: SeriesPlan,
    val next: Int,
    val nextT: Long,
    val active: Boolean,
    val armedT: Long,
    val bootW: Long,
    val lastT: Long,
) {
    /** One JSON object, keys in this fixed order. */
    fun encode(): String =
        "{\"v\":1,\"id\":$id,\"plan\":\"${plan.encode()}\",\"next\":$next,\"next_t\":$nextT,\"active\":$active," +
            "\"armed_t\":$armedT,\"boot_w\":$bootW,\"last_t\":$lastT}\n"

    companion object {
        private const val N = "(-?[0-9]{1,19})"
        private val FORM = Regex(
            "^\\{\"v\":1,\"id\":([0-9]{1,2}),\"plan\":\"([a-z0-9=;,]{1,256})\",\"next\":([0-9]{1,2}),\"next_t\":$N," +
                "\"active\":(true|false),\"armed_t\":$N,\"boot_w\":$N,\"last_t\":$N\\}\\n?$",
        )

        /** The state in [text], or null when it is not one (a cut-off or foreign file reads as no series). */
        fun decode(text: String): SeriesState? {
            val m = FORM.matchEntire(text) ?: return null
            val plan = (SeriesPlan.parse(m.groupValues[2]) as? SeriesPlan.Parsed.Ok)?.plan ?: return null
            return try {
                SeriesState(
                    id = m.groupValues[1].toInt(), plan = plan, next = m.groupValues[3].toInt(), nextT = m.groupValues[4].toLong(),
                    active = m.groupValues[5] == "true", armedT = m.groupValues[6].toLong(), bootW = m.groupValues[7].toLong(),
                    lastT = m.groupValues[8].toLong(),
                )
            } catch (e: NumberFormatException) {
                null
            }
        }
    }
}

/** Where the series' state is kept: the app's `noBackupFilesDir` ([FileSeriesStateStore]) or memory (tests). */
interface SeriesStateStore {
    /** The stored state, or null when there is none (or it cannot be read: no series is assumed). */
    fun load(): SeriesState?

    /** Replaces the stored state; false when it was not written. */
    fun save(state: SeriesState): Boolean
}

class MemorySeriesStateStore(var state: SeriesState? = null, var writable: Boolean = true) : SeriesStateStore {
    var saves = 0
        private set

    override fun load(): SeriesState? = state

    override fun save(state: SeriesState): Boolean {
        if (!writable) return false
        this.state = state
        saves++
        return true
    }
}

/**
 * The state file in [dir] (the app's `noBackupFilesDir`: credential-encrypted storage, never backed up), replaced
 * whole through a temporary file and a rename, so a reader never sees half a state.
 */
class FileSeriesStateStore(private val dir: () -> File) : SeriesStateStore {
    constructor(dir: File) : this({ dir })

    val file: File get() = File(dir(), FILE)

    override fun load(): SeriesState? = try {
        val f = file
        if (f.isFile) SeriesState.decode(f.readText(Charsets.UTF_8)) else null
    } catch (e: IOException) {
        null
    }

    override fun save(state: SeriesState): Boolean = try {
        val tmp = File(dir(), "$FILE.tmp")
        tmp.writeText(state.encode(), Charsets.UTF_8)
        tmp.renameTo(file)
    } catch (e: IOException) {
        false
    }

    companion object {
        const val FILE = "sc-synth-series-v1.json"
    }
}
