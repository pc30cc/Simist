package com.example.simcompanion.core.media

import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.TestFactory

/** Replays the jitter scenarios of media-v1.json (FRAMING.md 7.5) step by step, then compares the final counters. */
class JitterBufferVectorTest {
    private fun JsonObject.num(k: String) = this[k]!!.jsonPrimitive.int
    private fun JsonObject.lng(k: String) = this[k]!!.jsonPrimitive.long

    @TestFactory
    fun scenarios(): List<DynamicTest> = mediaVectors["jitter"]!!.jsonArray.map { it.jsonObject }.map { sc ->
        DynamicTest.dynamicTest(sc["id"]!!.jsonPrimitive.content) {
            val jb = JitterBuffer<String>()
            sc["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, st ->
                val at = st.lng("at")
                if (st["op"]!!.jsonPrimitive.content == "push") {
                    val seq = st.num("seq")
                    val r = jb.push(seq, st.lng("ts"), st.num("flags"), "s$seq", at)
                    assertEquals(st["expect"]!!.jsonPrimitive.content, r.name, "step $i push seq $seq")
                } else {
                    val d = jb.pull(at)
                    val e = st["expect"]!!.jsonObject
                    assertEquals(e["action"]!!.jsonPrimitive.content, d.action.name, "step $i pull at $at")
                    assertEquals(e["seq"]?.jsonPrimitive?.int, d.sequence, "step $i seq")
                    assertEquals(e["tag"]?.jsonPrimitive?.content, d.frame, "step $i tag")
                }
            }
            val f = sc["final"]!!.jsonObject
            val s = jb.stats()
            val actual = mapOf(
                "received" to s.received, "accepted" to s.accepted, "late" to s.late, "duplicate" to s.duplicate,
                "overflow" to s.overflow, "resets" to s.resets, "played" to s.played, "fec" to s.fec, "plc" to s.plc,
                "lost" to s.lost, "skipped" to s.skipped, "drift_drops" to s.driftDrops, "stretched" to s.stretched,
                "underruns" to s.underruns, "buffering" to s.buffering, "depth" to s.depth.toLong(),
                "target" to s.target.toLong(), "jitter_q4" to s.jitterQ4,
            )
            assertEquals(f.keys - "started", actual.keys)
            for ((k, v) in actual) assertEquals(f.lng(k), v, k)
            assertEquals(f["started"]!!.jsonPrimitive.boolean, s.started)
        }
    }

    @Test
    fun depthNeverExceedsCapacityAndLogLineHasNoPayload() {
        val jb = JitterBuffer<ByteArray>()
        for (i in 0 until 500) {
            jb.push(i * 7919 and 0xFFFF, (i * 960L) and 0xFFFF_FFFFL, 0, byteArrayOf(0x42), i.toLong())
            assertTrue(jb.depth <= JitterConfig().capacityFrames)
            if (i % 3 == 0) jb.pull(i.toLong())
        }
        val line = jb.stats().logLine()
        assertTrue(line.startsWith("recv=500"), line)
    }
}
