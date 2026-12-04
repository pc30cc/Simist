package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.assertThrows

/** TrustRecord / TrustStore (PAIRING.md section 8) and PairingFlow (ADR-0007 decision 8). Keys are synthetic. */
class TrustAndPairingFlowTest {
    private fun key(seed: Int) = ByteArray(32) { (seed + it).toByte() }

    private val priv = key(1)
    private val pub = key(40)
    private val peer = key(90)

    // --- TrustRecord ---

    @Test
    fun aRecordRoundTripsWithAndWithoutAPeer() {
        for (p in listOf(null, peer)) {
            val r = TrustRecord(TrustRecord.Role.GATEWAY, priv, pub, p)
            val bytes = r.encode()
            assertEquals(if (p == null) 67 else 99, bytes.size)
            assertEquals(listOf(1, 1, if (p == null) 0 else 1), bytes.take(3).map { it.toInt() })
            val back = TrustRecord.decode(bytes)!!
            assertEquals(TrustRecord.Role.GATEWAY, back.role)
            assertArrayEquals(priv, back.localPrivate)
            assertArrayEquals(pub, back.localPublic)
            if (p == null) assertNull(back.peerPublic) else assertArrayEquals(p, back.peerPublic)
        }
    }

    @Test
    fun decodingIsFailClosed() {
        val good = TrustRecord(TrustRecord.Role.COMPANION, priv, pub, peer).encode()
        val bad = listOf(
            ByteArray(0),
            good.copyOf(2),
            good.copyOf(98),
            good.copyOf(100),
            good.copyOf().also { it[0] = 2 }, // version
            good.copyOf().also { it[0] = 0 },
            good.copyOf().also { it[1] = 0 }, // role
            good.copyOf().also { it[1] = 3 },
            good.copyOf().also { it[2] = 0 }, // says no peer, has 99 bytes
            good.copyOf().also { it[2] = 3 }, // reserved flag bit
            good.copyOf().also { it[2] = 0x81.toByte() },
            good.copyOf().also { it.fill(0, 3, 35) }, // zero private key
            good.copyOf().also { it.fill(0, 35, 67) }, // zero public key
            good.copyOf().also { it.fill(0, 67, 99) }, // zero peer key
            good.copyOf(67).also { it[2] = 1 }, // says peer, has none
            // An unpinned record whose only fault is a reserved flag bit: refused on the flags, not on the length.
            good.copyOf(67).also { it[2] = 2 },
            good.copyOf(67).also { it[2] = 0x80.toByte() },
        )
        for ((i, b) in bad.withIndex()) assertNull(TrustRecord.decode(b), "case $i")
    }

    @Test
    fun aRecordRefusesBadKeysAndHidesThemInToString() {
        assertThrows<IllegalArgumentException> { TrustRecord(TrustRecord.Role.GATEWAY, ByteArray(31), pub) }
        assertThrows<IllegalArgumentException> { TrustRecord(TrustRecord.Role.GATEWAY, ByteArray(32), pub) }
        assertThrows<IllegalArgumentException> { TrustRecord(TrustRecord.Role.GATEWAY, priv, pub, ByteArray(32)) }
        val r = TrustRecord(TrustRecord.Role.GATEWAY, priv, pub, peer)
        assertEquals("TrustRecord(role=GATEWAY, peer=true)", r.toString())
        r.localPrivate.fill(0) // a copy
        assertArrayEquals(priv, r.localPrivate)
        r.erase()
        assertArrayEquals(ByteArray(32), r.localPrivate)
    }

    @Test
    fun withPeerSetsOrClearsThePin() {
        val r = TrustRecord(TrustRecord.Role.COMPANION, priv, pub)
        assertArrayEquals(peer, r.withPeer(peer).peerPublic)
        assertNull(r.withPeer(peer).withPeer(null).peerPublic)
    }

    // --- TrustStore ---

    /** XOR "sealing" with a tag byte: a stand-in for AES-GCM that is enough to test the store's logic. */
    private class FakeSealer(var k: Int = 0x5a) : RecordSealer {
        override fun seal(plaintext: ByteArray) = byteArrayOf(k.toByte()) + plaintext.map { (it.toInt() xor k).toByte() }
        override fun open(sealed: ByteArray) =
            if (sealed.isEmpty() || sealed[0] != k.toByte()) null else sealed.drop(1).map { (it.toInt() xor k).toByte() }.toByteArray()
    }

    private class MemoryBlob : BlobStore {
        var bytes: ByteArray? = null
        override fun read() = bytes?.copyOf()
        override fun write(bytes: ByteArray) { this.bytes = bytes.copyOf() }
        override fun delete() { bytes = null }
    }

    @Test
    fun aStoreSavesLoadsAndClears() {
        val blob = MemoryBlob()
        val store = TrustStore(blob, FakeSealer(), TrustRecord.Role.GATEWAY)
        assertEquals(TrustStore.Loaded.Absent, store.load())
        store.save(TrustRecord(TrustRecord.Role.GATEWAY, priv, pub, peer))
        assertFalse(blob.bytes!!.toList().windowed(32).any { it == priv.toList() }, "the private key is not stored in clear")
        val loaded = store.load() as TrustStore.Loaded.Ok
        assertArrayEquals(peer, loaded.record.peerPublic)
        store.clear()
        assertEquals(TrustStore.Loaded.Absent, store.load())
    }

    @Test
    fun aStoredRecordThatDoesNotOpenOrDecodeIsUnreadableNotAbsent() {
        val blob = MemoryBlob()
        val sealer = FakeSealer()
        val store = TrustStore(blob, sealer, TrustRecord.Role.GATEWAY)
        store.save(TrustRecord(TrustRecord.Role.GATEWAY, priv, pub))
        sealer.k = 0x33 // the wrapping key was lost (e.g. the Keystore key was deleted)
        assertEquals(TrustStore.Loaded.Unreadable("stored trust does not open"), store.load())
        sealer.k = 0x5a
        blob.bytes = sealer.seal(byteArrayOf(9, 9, 9))
        assertEquals(TrustStore.Loaded.Unreadable("stored trust does not decode"), store.load())
        TrustStore(blob, sealer, TrustRecord.Role.COMPANION).save(TrustRecord(TrustRecord.Role.COMPANION, priv, pub))
        assertEquals(TrustStore.Loaded.Unreadable("stored trust is for the other role"), store.load())
        assertThrows<IllegalArgumentException> { store.save(TrustRecord(TrustRecord.Role.COMPANION, priv, pub)) }
    }

    // --- PairingFlow ---

    private fun PairingFlow.go(vararg events: PairingEvent) = events.map { on(it) }

    @Test
    fun theHappyPathPersistsOnlyWhenTheUserConfirms() {
        val f = PairingFlow()
        val (begin, confirmed, user) = f.go(PairingEvent.Begin, PairingEvent.KeyConfirmed("004217"), PairingEvent.UserConfirmed)
        assertEquals(PairingFlow.Transition(PairingState.UNPAIRED, PairingState.PENDING_LOCAL_CONSENT, emptyList()), begin)
        assertEquals(PairingState.VERIFYING_PEER, confirmed!!.to)
        assertEquals(emptyList<PairingAction>(), confirmed.actions)
        assertEquals(listOf(PairingAction.PERSIST_PEER), user!!.actions)
        assertEquals(PairingState.PAIRED, f.state)
        assertNull(f.code)
    }

    @Test
    fun theCodeIsShownOnlyWhileVerifying() {
        val f = PairingFlow()
        f.go(PairingEvent.Begin, PairingEvent.KeyConfirmed("000001"))
        assertEquals("000001", f.code)
        f.on(PairingEvent.UserRejected)
        assertNull(f.code)
    }

    @Test
    fun rejectingCancellingOrTimingOutTheCodeForgetsThePeerAndClosesTheSession() {
        for ((e, to) in listOf(
            PairingEvent.UserRejected to PairingState.UNPAIRED,
            PairingEvent.Cancel to PairingState.UNPAIRED,
            PairingEvent.AttemptExpired to PairingState.EXPIRED_PAIRING_ATTEMPT,
        )) {
            val f = PairingFlow()
            f.go(PairingEvent.Begin, PairingEvent.KeyConfirmed("123456"))
            val t = f.on(e)!!
            assertEquals(to, t.to, "$e")
            assertEquals(listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION), t.actions, "$e")
        }
    }

    @Test
    fun anAttemptThatEndsBeforeKeyConfirmationErasesItsPsk() {
        for ((e, to) in listOf(PairingEvent.Cancel to PairingState.UNPAIRED, PairingEvent.AttemptExpired to PairingState.EXPIRED_PAIRING_ATTEMPT)) {
            val f = PairingFlow()
            f.on(PairingEvent.Begin)
            assertEquals(PairingFlow.Transition(PairingState.PENDING_LOCAL_CONSENT, to, listOf(PairingAction.ERASE_ATTEMPT)), f.on(e))
        }
    }

    @Test
    fun aPairedPhoneMustUnpairBeforePairingAgain() {
        val f = PairingFlow(PairingState.PAIRED)
        assertNull(f.on(PairingEvent.Begin))
        assertEquals(PairingState.PAIRED, f.state)
        assertEquals(listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION), f.on(PairingEvent.Unpair)!!.actions)
        assertEquals(PairingState.REVOKED, f.state)
        assertEquals(PairingState.PENDING_LOCAL_CONSENT, f.on(PairingEvent.Begin)!!.to)
    }

    @Test
    fun lostKeysRequireARepairThatStartsFromAClearedStore() {
        val f = PairingFlow(PairingState.PAIRED)
        assertEquals(listOf(PairingAction.CLEAR_TRUST), f.on(PairingEvent.TrustUnreadable)!!.actions)
        assertEquals(PairingState.REPAIR_REQUIRED, f.state)
        assertEquals(PairingState.PENDING_LOCAL_CONSENT, f.on(PairingEvent.Begin)!!.to)
    }

    @Test
    fun eventsThatDoNotApplyChangeNothing() {
        val refused = mapOf(
            PairingState.UNPAIRED to listOf(PairingEvent.KeyConfirmed("123456"), PairingEvent.UserConfirmed, PairingEvent.UserRejected,
                PairingEvent.Unpair, PairingEvent.Cancel, PairingEvent.AttemptExpired),
            PairingState.PENDING_LOCAL_CONSENT to listOf(PairingEvent.Begin, PairingEvent.UserConfirmed, PairingEvent.UserRejected,
                PairingEvent.Unpair, PairingEvent.TrustUnreadable, PairingEvent.KeyConfirmed("12345"), PairingEvent.KeyConfirmed("1234567"),
                PairingEvent.KeyConfirmed("12a456")),
            PairingState.VERIFYING_PEER to listOf(PairingEvent.Begin, PairingEvent.KeyConfirmed("123456"), PairingEvent.TrustUnreadable),
            PairingState.PAIRED to listOf(PairingEvent.Begin, PairingEvent.KeyConfirmed("123456"), PairingEvent.UserConfirmed,
                PairingEvent.Cancel, PairingEvent.AttemptExpired),
            PairingState.REVOKED to listOf(PairingEvent.Unpair, PairingEvent.UserConfirmed, PairingEvent.TrustUnreadable),
        )
        for ((s, events) in refused) for (e in events) {
            // VERIFYING_PEER is reached through its events, so that it holds a code.
            val f = if (s != PairingState.VERIFYING_PEER) PairingFlow(s)
            else PairingFlow().also { it.go(PairingEvent.Begin, PairingEvent.KeyConfirmed("123456")) }
            val before = f.state to f.code
            assertNull(f.on(e), "$s + $e")
            assertEquals(before, f.state to f.code, "$s + $e")
        }
    }

    @Test
    fun everyStateIsReachable() {
        val seen = mutableSetOf(PairingState.UNPAIRED)
        val f = PairingFlow()
        for (e in listOf(PairingEvent.Begin, PairingEvent.AttemptExpired, PairingEvent.Begin, PairingEvent.KeyConfirmed("999999"),
            PairingEvent.UserConfirmed, PairingEvent.TrustUnreadable, PairingEvent.Unpair)) {
            seen += f.on(e)!!.to
        }
        assertTrue(seen.containsAll(PairingState.entries), "$seen")
    }
}
