package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.PeerRole
import com.google.protobuf.InvalidProtocolBufferException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import java.io.File
import kotlin.system.exitProcess

/**
 * Differential-test tool (test support; runs from the test classpath via :protocol:diffTool).
 * Protocol shared with the Swift and Python tools (packages/test-vectors/differential/README.md):
 *   encode <corpus.json> <out.json>
 *   decode <corpus.json> <out.json> <payloads.json>...
 */
object DiffTool {
    private val json = Json { prettyPrint = false }

    private fun read(path: String): JsonObject = Json.parseToJsonElement(File(path).readText()).jsonObject
    private fun write(path: String, value: JsonElement) = File(path).writeText(json.encodeToString(JsonElement.serializer(), value))
    private fun JsonObject.str(k: String) = this[k]!!.jsonPrimitive.content
    private fun ByteArray.hex() = joinToString("") { "%02x".format(it) }
    private fun hex(s: String) = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }

    private fun verdictJson(v: EnvelopeVerdict): JsonObject = when (v) {
        is EnvelopeVerdict.Accepted -> buildJsonObject {
            put("outcome", "ACCEPT")
            val body = WireSemantics.toSemantic(v.envelope)["body"]
            put("body", if (body is JsonObject) body["type"]!! else JsonNull)
        }
        is EnvelopeVerdict.RejectedFatal -> buildJsonObject {
            put("outcome", "REJECT_FATAL")
            put("reason", v.reason.name)
        }
        is EnvelopeVerdict.RejectedMessage -> buildJsonObject {
            put("outcome", "REJECT_MESSAGE")
            put("reason", v.reason.name)
            put("field", v.field)
        }
    }

    @JvmStatic
    fun main(args: Array<String>) {
        if (args.size < 3) {
            System.err.println("usage: encode|decode <corpus.json> <out.json> [payloads.json...]")
            exitProcess(2)
        }
        val messages = read(args[1])["messages"]!!.jsonArray.map { it.jsonObject }
        when (args[0]) {
            "encode" -> write(args[2], buildJsonObject {
                put("producer", "kotlin")
                put("payloads", buildJsonObject {
                    messages.forEach { m ->
                        val semantic = m["semantic"]
                        if (semantic is JsonObject) {   // undecodable fixtures have no semantic form
                            put(m.str("name"), WireSemantics.fromSemantic(semantic).toByteArray().hex())
                        }
                    }
                })
            })
            "decode" -> write(args[2], buildJsonObject {
                put("consumer", "kotlin")
                put("results", buildJsonObject {
                    args.drop(3).forEach { path ->
                        val file = read(path)
                        val payloads = file["payloads"]!!.jsonObject
                        put(file.str("producer"), buildJsonObject {
                            messages.forEach { m ->
                                val name = m.str("name")
                                val payload = payloads[name]?.jsonPrimitive?.content?.let(::hex) ?: return@forEach
                                val ctx = m["context"]!!.jsonObject
                                val semantic: JsonElement = try {
                                    WireSemantics.toSemantic(Envelope.parseFrom(payload))
                                } catch (_: InvalidProtocolBufferException) {
                                    JsonNull
                                }
                                val receiver = EnvelopeReceiver(
                                    localRole = PeerRole.valueOf("PEER_ROLE_" + ctx.str("local_role")),
                                    sessionId = hex(ctx.str("session_id_hex")),
                                    initialLastSequence = ctx.str("last_sequence").toULong(),
                                )
                                val verdict = receiver.accept(ctx["arrival_channel"]!!.jsonPrimitive.int, payload)
                                put(name, buildJsonObject {
                                    put("semantic", semantic)
                                    put("verdict", verdictJson(verdict))
                                })
                            }
                        })
                    }
                })
            })
            else -> {
                System.err.println("unknown command ${args[0]}")
                exitProcess(2)
            }
        }
    }
}
