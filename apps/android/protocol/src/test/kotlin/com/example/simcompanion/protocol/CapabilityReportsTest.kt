package com.example.simcompanion.protocol

import com.example.simcompanion.protocol.CapabilityReports.Entry
import com.example.simcompanion.protocol.v1.CapabilityId
import com.example.simcompanion.protocol.v1.CapabilityReport
import com.example.simcompanion.protocol.v1.CapabilityState
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.v1.capabilities
import com.example.simcompanion.protocol.v1.envelope
import com.google.protobuf.ByteString
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import kotlin.random.Random

class CapabilityReportsTest {
    private val sid = ByteArray(16) { (0x40 + it).toByte() }

    /** The reports as the gateway's Capabilities message, through the companion's EV1 receiver. */
    private fun verdict(reports: List<CapabilityReport>): EnvelopeVerdict =
        EnvelopeReceiver(PeerRole.PEER_ROLE_IOS_COMPANION, sid).accept(
            Channel.CHANNEL_CONTROL.number,
            envelope {
                protocolMajor = 1
                messageId = ByteString.copyFrom(ByteArray(16) { it.toByte() })
                sessionId = ByteString.copyFrom(sid)
                direction = Direction.DIRECTION_GATEWAY_TO_COMPANION
                channel = Channel.CHANNEL_CONTROL
                sequence = 2
                capabilities = capabilities { this.reports.addAll(reports) }
            }.toByteArray(),
        )

    @Test
    fun mapsIdsStatesAndKeys() {
        val r = CapabilityReports.build(
            listOf(
                Entry(1, "PREREQUISITES_PRESENT"),
                Entry(3, "UNAVAILABLE", listOf("feature_missing:telephony_messaging")),
                Entry(7, "NEEDS_ROLE", listOf("role_not_held:android.app.role.DIALER")),
            ),
        )
        assertEquals(
            listOf(CapabilityId.CAPABILITY_ID_LOCAL_TRANSPORT, CapabilityId.CAPABILITY_ID_SMS_RECEIVE, CapabilityId.CAPABILITY_ID_CALL_ANSWER),
            r.map { it.id },
        )
        assertEquals(
            listOf(CapabilityState.CAPABILITY_STATE_PREREQUISITES_PRESENT, CapabilityState.CAPABILITY_STATE_UNAVAILABLE, CapabilityState.CAPABILITY_STATE_NEEDS_ROLE),
            r.map { it.state },
        )
        assertEquals(listOf("feature_missing:telephony_messaging"), r[1].missingPrerequisitesList)
        assertTrue(verdict(r) is EnvelopeVerdict.Accepted)
        assertEquals(Entry(3, "UNAVAILABLE", listOf("feature_missing:telephony_messaging")), CapabilityReports.read(r[1]))
        assertEquals("3 reports, PREREQUISITES_PRESENT=1, UNAVAILABLE=1, NEEDS_ROLE=1", CapabilityReports.summary(r))
    }

    @Test
    fun everyWireIdAndStateNameRoundTrips() {
        val ids = CapabilityId.entries.filter { it != CapabilityId.CAPABILITY_ID_UNSPECIFIED && it != CapabilityId.UNRECOGNIZED }
        val states = CapabilityState.entries.filter { it != CapabilityState.CAPABILITY_STATE_UNSPECIFIED && it != CapabilityState.UNRECOGNIZED }
        val entries = ids.mapIndexed { i, id -> Entry(id.number, states[i % states.size].name.removePrefix("CAPABILITY_STATE_")) }
        val r = CapabilityReports.build(entries)
        assertEquals(entries, r.map(CapabilityReports::read))
        assertTrue(verdict(r) is EnvelopeVerdict.Accepted)
        assertEquals("SMS_RECEIVE", CapabilityReports.idName(3))
        assertEquals("id_99", CapabilityReports.idName(99))
    }

    @Test
    fun unknownStatesDuplicateAndUnknownIdsAreHandled() {
        val r = CapabilityReports.build(
            listOf(
                Entry(2, "NOT_APPLICABLE_ON_THIS_DEVICE"), // no wire value: the caller should leave it out
                Entry(2, "NOT_IMPLEMENTED"),               // repeated id
                Entry(0, "UNKNOWN"),                       // UNSPECIFIED
                Entry(999, "UNKNOWN"),                     // not in this schema
                Entry(5, "NOT_IMPLEMENTED"),
            ),
        )
        assertEquals(listOf(2, 5), r.map { it.idValue })
        assertEquals(CapabilityState.CAPABILITY_STATE_UNKNOWN, r[0].state)
        assertTrue(verdict(r) is EnvelopeVerdict.Accepted)
    }

    @Test
    fun keysOutsideTheLimitsAreDroppedAndSaySo() {
        val long = "k".repeat(ProtocolLimits.MAX_PREREQUISITE_KEY_CHARS + 1)
        val many = (1..12).map { "key_$it" }
        val r = CapabilityReports.build(
            listOf(
                Entry(1, "NEEDS_USER_ACTION", listOf("bluetooth_off", "bluetooth_off")),       // duplicate only: kept once
                Entry(2, "UNKNOWN", listOf("has space", long, "ok.key-1")),
                Entry(3, "UNKNOWN", many),
                Entry(4, "UNKNOWN", listOf("")),
            ),
        )
        assertEquals(listOf("bluetooth_off"), r[0].missingPrerequisitesList)
        assertEquals(listOf("ok.key-1", CapabilityReports.OMITTED_KEY), r[1].missingPrerequisitesList)
        assertEquals(many.take(7) + CapabilityReports.OMITTED_KEY, r[2].missingPrerequisitesList)
        assertEquals(listOf(CapabilityReports.OMITTED_KEY), r[3].missingPrerequisitesList)
        assertTrue(verdict(r) is EnvelopeVerdict.Accepted)
    }

    @Test
    fun randomEntriesAlwaysPassTheReceiver() {
        val rng = Random(0xCA9)
        val alphabet = "abcXYZ019_:.- /é\u0000"
        repeat(2_000) {
            val entries = List(rng.nextInt(90)) {
                Entry(
                    id = rng.nextInt(-2, 30),
                    state = listOf("UNKNOWN", "NEEDS_ROLE", "bogus", "", "PREREQUISITES_PRESENT").random(rng),
                    prerequisites = List(rng.nextInt(12)) { String(CharArray(rng.nextInt(0, 70)) { alphabet[rng.nextInt(alphabet.length)] }) },
                )
            }
            val r = CapabilityReports.build(entries)
            assertTrue(r.size <= ProtocolLimits.MAX_CAPABILITY_REPORTS)
            val v = verdict(r)
            assertTrue(v is EnvelopeVerdict.Accepted, "$v for $entries")
        }
    }
}
