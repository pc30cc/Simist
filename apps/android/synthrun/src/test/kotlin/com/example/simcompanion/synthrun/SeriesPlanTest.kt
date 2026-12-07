package com.example.simcompanion.synthrun

import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.io.TempDir
import java.io.File

/** The timed series' plan limits and its state file (BAT-1 design sections 3.2 and 3.3). */
class SeriesPlanTest {
    private fun ok(text: String?): SeriesPlan = (SeriesPlan.parse(text) as SeriesPlan.Parsed.Ok).plan
    private fun refused(text: String?): SeriesPlan.Invalid = (SeriesPlan.parse(text) as SeriesPlan.Parsed.Refused).why

    @Test
    fun theBat1PlanParses() {
        val p = ok(SeriesPlan.BAT1)
        assertEquals(900, p.settleS)
        assertEquals(listOf(60, 300, 900, 1800, 3600, 60, 300, 900, 3600, 7200), p.gapsS)
        assertEquals(11, p.count)
        // 11 events at +15, 16, 21, 36, 66, 126, 127, 132, 147, 207 and 327 min.
        assertEquals(327 * 60L, p.totalS)
        val d0 = ok(SeriesPlan.D0)
        assertEquals(4, d0.count)
        assertEquals(600L, d0.totalS)
    }

    @Test
    fun aGapBelowOneMinuteIsRefused() {
        assertEquals(SeriesPlan.Invalid.GAP_OUT_OF_RANGE, refused("settle=900;gaps=60,59"))
        assertEquals(SeriesPlan.Invalid.GAP_OUT_OF_RANGE, refused("settle=900;gaps=0"))
        assertEquals(listOf(60), ok("settle=900;gaps=60").gapsS)
    }

    @Test
    fun aGapAboveFourHoursIsRefused() {
        assertEquals(SeriesPlan.Invalid.GAP_OUT_OF_RANGE, refused("settle=900;gaps=14401"))
        assertEquals(listOf(14_400), ok("settle=900;gaps=14400").gapsS)
        assertEquals(SeriesPlan.Invalid.GAP_OUT_OF_RANGE, refused("settle=900;gaps=999999999999"))
    }

    @Test
    fun settleOutsideOneMinuteToOneHourIsRefused() {
        assertEquals(SeriesPlan.Invalid.SETTLE_OUT_OF_RANGE, refused("settle=59;gaps=60"))
        assertEquals(SeriesPlan.Invalid.SETTLE_OUT_OF_RANGE, refused("settle=3601;gaps=60"))
        assertEquals(60, ok("settle=60;gaps=60").settleS)
        assertEquals(3_600, ok("settle=3600").settleS)
    }

    @Test
    fun moreThan24EventsAreRefused() {
        val gaps23 = List(23) { 60 }.joinToString(",")
        assertEquals(24, ok("settle=60;gaps=$gaps23").count)
        assertEquals(SeriesPlan.Invalid.TOO_MANY_EVENTS, refused("settle=60;gaps=$gaps23,60"))
    }

    @Test
    fun aPlanLongerThanADayIsRefused() {
        // 3600 + 5 × 14 400 + 10 800 = 86 400: exactly one day is allowed, one second more is not.
        assertEquals(86_400L, ok("settle=3600;gaps=14400,14400,14400,14400,14400,10800").totalS)
        assertEquals(SeriesPlan.Invalid.TOO_LONG, refused("settle=3600;gaps=14400,14400,14400,14400,14400,10801"))
    }

    @Test
    fun oneEventNeedsNoGaps() {
        assertEquals(1, ok("settle=120").count)
        assertEquals(1, ok("settle=120;gaps=").count)
    }

    @Test
    fun unknownOrRepeatedKeysAndNonDigitsAreRefused() {
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused(null))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused(""))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused("settle"))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused("=900"))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused("settle=900=1"))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused("settle=900;"))
        assertEquals(SeriesPlan.Invalid.MALFORMED, refused("settle=900;gaps=" + "60,".repeat(80) + "60"))
        assertEquals(SeriesPlan.Invalid.UNKNOWN_KEY, refused("settle=900;every=60"))
        assertEquals(SeriesPlan.Invalid.UNKNOWN_KEY, refused("Settle=900"))
        assertEquals(SeriesPlan.Invalid.REPEATED_KEY, refused("settle=900;settle=60"))
        assertEquals(SeriesPlan.Invalid.REPEATED_KEY, refused("settle=900;gaps=60;gaps=60"))
        assertEquals(SeriesPlan.Invalid.NO_SETTLE, refused("gaps=60"))
        assertEquals(SeriesPlan.Invalid.NOT_DIGITS, refused("settle=+900"))
        assertEquals(SeriesPlan.Invalid.NOT_DIGITS, refused("settle=900;gaps=60,,60"))
        assertEquals(SeriesPlan.Invalid.NOT_DIGITS, refused("settle=900;gaps=60, 60"))
        assertEquals(SeriesPlan.Invalid.NOT_DIGITS, refused("settle=\uFF19\uFF10\uFF10"))
        assertEquals(SeriesPlan.Invalid.NOT_DIGITS, refused("settle=900 "))
    }

    @Test
    fun encodeThenParseIsTheSamePlan() {
        for (text in listOf(SeriesPlan.BAT1, SeriesPlan.D0, "settle=60", "settle=3600;gaps=14400,60")) {
            val p = ok(text)
            assertEquals(p, ok(p.encode()))
        }
        assertEquals(SeriesPlan.BAT1, ok(SeriesPlan.BAT1).encode())
    }

    @Test
    fun theStateFileKeepsNumbersAndThePlanOnly() {
        val st = SeriesState(
            id = 2, plan = ok(SeriesPlan.D0), next = 3, nextT = 813_300_000, active = true, armedT = 813_000_000,
            bootW = 1_795_733_460_088, lastT = 813_240_000,
        )
        assertEquals(
            """{"v":1,"id":2,"plan":"settle=120;gaps=60,120,300","next":3,"next_t":813300000,"active":true,""" +
                """"armed_t":813000000,"boot_w":1795733460088,"last_t":813240000}""" + "\n",
            st.encode(),
        )
        assertEquals(st, SeriesState.decode(st.encode()))
        // A cut-off, foreign or invalid file reads as no series.
        assertNull(SeriesState.decode(st.encode().dropLast(5)))
        assertNull(SeriesState.decode("{}"))
        assertNull(SeriesState.decode(st.encode().replace("settle=120", "settle=1")))
        assertNull(SeriesState.decode(st.encode().replace("\"v\":1", "\"v\":2")))
    }

    @Test
    fun theFileStoreReplacesTheStateWhole(@TempDir dir: File) {
        val store = FileSeriesStateStore(dir)
        assertNull(store.load())
        val st = SeriesState(2, ok(SeriesPlan.D0), 1, 120_000, true, 0, 1_795_733_460_088, 0)
        assertEquals(true, store.save(st))
        assertEquals(st, store.load())
        assertEquals(true, store.save(st.copy(active = false)))
        assertEquals(false, store.load()!!.active)
        assertEquals(listOf(FileSeriesStateStore.FILE), dir.list()!!.toList())
        store.file.writeText("{\"v\":1,\"id\":2,")
        assertNull(store.load(), "a cut-off file is no series")
    }
}
