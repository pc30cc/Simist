package com.example.simcompanion.protocol

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import java.io.File

/** Runs every case of packages/test-vectors/framing/link-framing-v1.json (Python reference). */
class LinkFramingVectorTest {
    private val root = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "framing/link-framing-v1.json").readText(),
    ).jsonObject

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    private fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

    @TestFactory
    fun vectors(): List<DynamicTest> {
        val cases = root["cases"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 30, "expected the full vector set")
        return cases.map { c -> DynamicTest.dynamicTest(c.str("id")) { run(c) } }
    }

    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content
    private fun JsonObject.num(k: String) = this[k]!!.jsonPrimitive.int

    private fun run(c: JsonObject) {
        when (c.str("type")) {
            "encode" -> {
                val channel = LinkFraming.Channel.fromWire(c.num("channel"))!!
                val units = LinkFraming.encode(channel, c.num("record_seq"), hex(c.str("record_hex")), c.num("max_unit_size"))
                val expected = c["units_hex"]!!.jsonArray.map { it.jsonPrimitive.content }
                assertEquals(expected, units.map { it.hex() })
            }
            "decode" -> {
                val lim = c["limits"]!!.jsonObject
                val r = LinkReassembler(
                    maxRecordBytes = lim.num("max_record_bytes"),
                    maxReassemblyBytes = lim.num("max_reassembly_bytes"),
                    maxConcurrentIncomplete = lim.num("max_concurrent_incomplete"),
                )
                val units = c["units_hex"]!!.jsonArray.map { hex(it.jsonPrimitive.content) }
                val expected = c["events"]!!.jsonArray.map { it.jsonObject }
                assertEquals(expected.size, units.size)
                units.zip(expected).forEachIndexed { i, (u, e) ->
                    val actual = r.accept(u)
                    val msg = "unit #$i"
                    when {
                        "record" in e -> {
                            val rec = e["record"]!!.jsonObject
                            assertTrue(actual is ReassemblyEvent.Record, "$msg: expected record, got $actual")
                            actual as ReassemblyEvent.Record
                            assertEquals(rec.num("channel"), actual.channel.wire, msg)
                            assertEquals(rec.num("record_seq"), actual.recordSeq, msg)
                            assertEquals(rec.str("hex"), actual.bytes.hex(), msg)
                        }
                        "pending" in e -> assertEquals(ReassemblyEvent.Pending, actual, msg)
                        "error" in e -> assertEquals(
                            ReassemblyEvent.Error(LinkFramingError.valueOf(e.str("error"))), actual, msg,
                        )
                        else -> error("unknown event $e")
                    }
                }
            }
            else -> error("unknown case type")
        }
    }
}
