package com.example.simcompanion.gateway.link

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The debug probe runs only with a launch extra it understands; anything else runs no probe. */
class L2capBulkProbePlanTest {
    @Test
    fun aFullSpecIsRead() {
        assertEquals(
            L2capBulkProbe.Plan(20, listOf(16, 1024, 65_000), stale = true, startDelayMs = 500),
            L2capBulkProbe.Plan.parse("count=20,sizes=16:1024:65000,stale=1,delay_ms=500"),
        )
        assertEquals(L2capBulkProbe.Plan(3, listOf(1024), stale = false), L2capBulkProbe.Plan.parse("count=3"))
    }

    @Test
    fun anythingElseRunsNoProbe() {
        for (bad in listOf(null, "", "count=0", "count=1001", "count=x", "count=2,sizes=11", "count=2,sizes=65001", "count=2,sizes=a:b", "sizes=100")) {
            assertNull(bad, L2capBulkProbe.Plan.parse(bad))
        }
    }
}
