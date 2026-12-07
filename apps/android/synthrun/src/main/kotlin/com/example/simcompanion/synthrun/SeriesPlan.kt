package com.example.simcompanion.synthrun

/**
 * The plan of the BAT-1 timed series (docs/lab/BAT-1-design.md section 3.2; owner decision D26), given once from adb as
 * `--es sc_synthetic_series "settle=<s>;gaps=<s>,<s>,…"`: event 1 fires [settleS] seconds after the arm, event k+1
 * [gapsS]`[k-1]` seconds after event k's actual fire. Bounds: settle 60–3600 s, each gap 60–14 400 s, 1–24 events, at
 * most 86 400 s in all. Digits only, no unknown or repeated key; `gaps=` may be empty or absent (one event). Anything else
 * is refused with an [Invalid] word, never repaired. Pure: no clock, no I/O.
 */
data class SeriesPlan(val settleS: Int, val gapsS: List<Int>) {
    /** Events in the plan: the first after the settle, one more after each gap. */
    val count: Int get() = 1 + gapsS.size

    /** Seconds from the arm to the last event if every alarm fired on time. */
    val totalS: Long get() = settleS.toLong() + gapsS.sumOf { it.toLong() }

    /** The plan's text as the arm extra takes it (parse(encode()) gives this plan). */
    fun encode(): String = "settle=$settleS;gaps=${gapsS.joinToString(",")}"

    /** Why a plan text was refused: the word in `SYNTH series refused: plan invalid (<word>)`. */
    enum class Invalid(val word: String) {
        MALFORMED("malformed"),
        UNKNOWN_KEY("unknown_key"),
        REPEATED_KEY("repeated_key"),
        NOT_DIGITS("not_digits"),
        NO_SETTLE("no_settle"),
        SETTLE_OUT_OF_RANGE("settle_out_of_range"),
        GAP_OUT_OF_RANGE("gap_out_of_range"),
        TOO_MANY_EVENTS("too_many_events"),
        TOO_LONG("too_long"),
    }

    sealed interface Parsed {
        data class Ok(val plan: SeriesPlan) : Parsed
        data class Refused(val why: Invalid) : Parsed
    }

    companion object {
        const val SETTLE_MIN_S = 60
        const val SETTLE_MAX_S = 3_600
        const val GAP_MIN_S = 60
        const val GAP_MAX_S = 14_400
        const val MAX_EVENTS = 24
        const val MAX_TOTAL_S = 86_400L
        private const val MAX_TEXT = 256
        private const val MAX_DIGITS = 9

        /** BAT-1's plan (design 3.2): 11 events at +15, 16, 21, 36, 66, 126, 127, 132, 147, 207 and 327 min. */
        const val BAT1 = "settle=900;gaps=60,300,900,1800,3600,60,300,900,3600,7200"

        /** The USB dry run D0's plan (design 8 B). */
        const val D0 = "settle=120;gaps=60,120,300"

        private val DIGITS = Regex("^[0-9]+$")

        fun parse(text: String?): Parsed {
            if (text.isNullOrEmpty() || text.length > MAX_TEXT) return Parsed.Refused(Invalid.MALFORMED)
            var settle: String? = null
            var gaps: String? = null
            for (part in text.split(';')) {
                val eq = part.indexOf('=')
                if (eq <= 0 || part.indexOf('=', eq + 1) >= 0) return Parsed.Refused(Invalid.MALFORMED)
                val value = part.substring(eq + 1)
                when (part.substring(0, eq)) {
                    "settle" -> if (settle != null) return Parsed.Refused(Invalid.REPEATED_KEY) else settle = value
                    "gaps" -> if (gaps != null) return Parsed.Refused(Invalid.REPEATED_KEY) else gaps = value
                    else -> return Parsed.Refused(Invalid.UNKNOWN_KEY)
                }
            }
            val s = settle ?: return Parsed.Refused(Invalid.NO_SETTLE)
            if (!DIGITS.matches(s)) return Parsed.Refused(Invalid.NOT_DIGITS)
            val g = if (gaps.isNullOrEmpty()) emptyList() else gaps!!.split(',')
            if (g.any { !DIGITS.matches(it) }) return Parsed.Refused(Invalid.NOT_DIGITS)
            if (1 + g.size > MAX_EVENTS) return Parsed.Refused(Invalid.TOO_MANY_EVENTS)
            val settleS = seconds(s, SETTLE_MIN_S, SETTLE_MAX_S) ?: return Parsed.Refused(Invalid.SETTLE_OUT_OF_RANGE)
            val gapsS = g.map { seconds(it, GAP_MIN_S, GAP_MAX_S) ?: return Parsed.Refused(Invalid.GAP_OUT_OF_RANGE) }
            val plan = SeriesPlan(settleS, gapsS)
            if (plan.totalS > MAX_TOTAL_S) return Parsed.Refused(Invalid.TOO_LONG)
            return Parsed.Ok(plan)
        }

        /** The seconds in [digits] when within [min]..[max], else null (also for a number too long to be one). */
        private fun seconds(digits: String, min: Int, max: Int): Int? {
            if (digits.length > MAX_DIGITS) return null
            val v = digits.toLong()
            return if (v in min..max) v.toInt() else null
        }
    }
}
