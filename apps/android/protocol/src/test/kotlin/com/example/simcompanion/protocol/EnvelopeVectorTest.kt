package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.PeerRole
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.DynamicTest
import org.junit.jupiter.api.TestFactory
import java.io.File

/** Runs every case of packages/test-vectors/envelope/envelope-v1.json (Python reference, EV1). */
class EnvelopeVectorTest {
    private val root = Json.parseToJsonElement(
        File(System.getProperty("simcompanion.vectorsRoot"), "envelope/envelope-v1.json").readText(),
    ).jsonObject

    private fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content

    @TestFactory
    fun vectors(): List<DynamicTest> {
        val cases = root["cases"]!!.jsonArray.map { it.jsonObject }
        assertTrue(cases.size >= 100, "expected the full vector set")
        return cases.map { c -> DynamicTest.dynamicTest(c.str("name")) { run(c) } }
    }

    private fun run(c: JsonObject) {
        val receiver = EnvelopeReceiver(
            localRole = PeerRole.valueOf("PEER_ROLE_" + c.str("local_role")),
            sessionId = hex(c.str("session_id_hex")),
            initialLastSequence = c.str("initial_last_sequence").toULong(),
        )
        c["steps"]!!.jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
            val payload = hex(step.str("payload_hex"))
            val expect = step["expect"]!!.jsonObject
            val verdict = receiver.accept(step["arrival_channel"]!!.jsonPrimitive.int, payload)
            val where = "${c.str("name")} step $i"
            when (expect.str("outcome")) {
                "ACCEPT" -> {
                    val accepted = verdict as? EnvelopeVerdict.Accepted ?: error("$where: expected ACCEPT, got $verdict")
                    assertEquals(expect.str("body").replace("_", ""), accepted.envelope.bodyCase.name.lowercase().replace("_", ""), where)
                    if (expect["canonical"]!!.jsonPrimitive.boolean) {
                        assertArrayEquals(payload, accepted.envelope.toByteArray(), "$where: canonical re-serialization")
                    }
                }
                "REJECT_FATAL" -> {
                    assertEquals(EnvelopeVerdict.RejectedFatal(EnvelopeRejection.valueOf(expect.str("reason"))), verdict, where)
                    assertEquals(EnvelopeReceiver.State.FAILED, receiver.state, where)
                }
                "REJECT_MESSAGE" -> {
                    val r = verdict as? EnvelopeVerdict.RejectedMessage ?: error("$where: expected REJECT_MESSAGE, got $verdict")
                    assertEquals(expect.str("reason"), r.reason.name, where)
                    assertEquals(expect.str("field"), r.field, where)
                    assertEquals(EnvelopeReceiver.State.OPEN, receiver.state, where)
                }
                else -> error("unknown outcome")
            }
        }
    }
}
