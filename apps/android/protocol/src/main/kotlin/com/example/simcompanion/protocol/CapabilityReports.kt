package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.CapabilityId
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.CapabilityState

/**
 * Builds the reports a peer sends in `Capabilities` (NEGOTIATION.md step 4) and reads the ones it
 * receives, so that the message always passes the receiver's EV1 checks (ENVELOPE.md, capabilities
 * rows) whatever the local evaluator produced.
 *
 * A report states what this device's evaluator found (master spec §03): it never claims that a
 * feature works. PREREQUISITES_PRESENT means local checks passed, nothing more. States that have no
 * wire value (the platform's "not applicable on this device", which is the peer's job) are left
 * out by the caller.
 */
object CapabilityReports {
    /** One local assessment: wire id number, state name (`PREREQUISITES_PRESENT`, …), finding keys. */
    data class Entry(val id: Int, val state: String, val prerequisites: List<String> = emptyList())

    /** Replaces keys dropped for the EV1 limits; itself a valid key. */
    const val OMITTED_KEY = "more_prerequisites_omitted"

    private val KEY = Regex("[A-Za-z0-9_:.\\-]{1,${ProtocolLimits.MAX_PREREQUISITE_KEY_CHARS}}")

    /**
     * Valid reports for [entries], in order: unknown or repeated ids are skipped, an unknown state
     * name becomes UNKNOWN, invalid keys are dropped, and when keys had to be dropped the last
     * kept slot says so with [OMITTED_KEY]. At most [ProtocolLimits.MAX_CAPABILITY_REPORTS] reports.
     */
    fun build(entries: List<Entry>): List<CapabilityReport> {
        val seen = HashSet<Int>()
        val out = ArrayList<CapabilityReport>()
        for (e in entries) {
            if (out.size == ProtocolLimits.MAX_CAPABILITY_REPORTS) break
            val id = CapabilityId.forNumber(e.id) ?: continue
            if (id == CapabilityId.CAPABILITY_ID_UNSPECIFIED || !seen.add(e.id)) continue
            out += CapabilityReport.newBuilder()
                .setId(id)
                .setState(stateOf(e.state))
                .addAllMissingPrerequisites(keys(e.prerequisites))
                .build()
        }
        return out
    }

    /** A received report as an [Entry]; an id or state this build does not know reads as UNKNOWN. */
    fun read(report: CapabilityReport): Entry {
        val state = CapabilityState.forNumber(report.stateValue)
            ?.takeIf { it != CapabilityState.CAPABILITY_STATE_UNSPECIFIED && it != CapabilityState.UNRECOGNIZED }
            ?.name?.removePrefix("CAPABILITY_STATE_") ?: "UNKNOWN"
        return Entry(report.idValue, state, report.missingPrerequisitesList.toList())
    }

    /** The wire name without its prefix (`SMS_RECEIVE`), or `id_<n>` for an id this build does not know. */
    fun idName(id: Int): String =
        CapabilityId.forNumber(id)?.takeIf { it != CapabilityId.CAPABILITY_ID_UNSPECIFIED }
            ?.name?.removePrefix("CAPABILITY_ID_") ?: "id_$id"

    /** "n reports: STATE=k, …", states in first-seen order: a log line with no personal data. */
    fun summary(reports: List<CapabilityReport>): String {
        val counts = LinkedHashMap<String, Int>()
        reports.forEach { counts.merge(read(it).state, 1, Int::plus) }
        return "${reports.size} reports" + counts.entries.joinToString("") { (s, n) -> ", $s=$n" }
    }

    private fun stateOf(name: String): CapabilityState {
        val s = CapabilityState.entries.firstOrNull { it.name == "CAPABILITY_STATE_$name" }
        return if (s == null || s == CapabilityState.CAPABILITY_STATE_UNSPECIFIED || s == CapabilityState.UNRECOGNIZED) {
            CapabilityState.CAPABILITY_STATE_UNKNOWN
        } else {
            s
        }
    }

    private fun keys(raw: List<String>): List<String> {
        val distinct = raw.distinct()
        val valid = distinct.filter { KEY.matches(it) }
        val max = ProtocolLimits.MAX_CAPABILITY_PREREQUISITES
        return if (valid.size == distinct.size && valid.size <= max) valid
        else valid.take(max - 1) + OMITTED_KEY
    }
}
