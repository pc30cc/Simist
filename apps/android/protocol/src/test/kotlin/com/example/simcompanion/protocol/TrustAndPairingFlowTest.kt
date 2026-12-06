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

    @Test
    fun theStoredPrivateKeyIsReadPerUseAndOnlyForTheExpectedPublicKey() {
        // DECISIONS D19 item 4: the gateway keeps only public keys and reads the private key per handshake.
        val blob = MemoryBlob()
        val store = TrustStore(blob, FakeSealer(), TrustRecord.Role.GATEWAY)
        assertNull(store.localPrivateKey(pub), "nothing stored")
        store.save(TrustRecord(TrustRecord.Role.GATEWAY, priv, pub))
        val k = store.localPrivateKey(pub)!!
        assertArrayEquals(priv, k)
        k.fill(0)
        assertArrayEquals(priv, store.localPrivateKey(pub), "each call returns a new copy")
        assertNull(store.localPrivateKey(peer), "another public key: the record was replaced")
        blob.bytes = byteArrayOf(1, 2, 3)
        assertNull(store.localPrivateKey(pub), "unreadable: no key")
    }

    @Test
    fun aPeerIsStoredAndForgottenThroughTheStoreWithoutKeepingTheRecord() {
        val blob = MemoryBlob()
        val store = TrustStore(blob, FakeSealer(), TrustRecord.Role.GATEWAY)
        assertFalse(store.updatePeer(pub, peer), "nothing stored: nothing written")
        assertNull(blob.bytes)
        store.save(TrustRecord(TrustRecord.Role.GATEWAY, priv, pub))
        assertTrue(store.updatePeer(pub, peer))
        val paired = (store.load() as TrustStore.Loaded.Ok).record
        assertArrayEquals(peer, paired.peerPublic)
        assertArrayEquals(priv, paired.localPrivate, "the private key is kept")
        assertFalse(store.updatePeer(peer, null), "another public key: refused")
        assertArrayEquals(peer, (store.load() as TrustStore.Loaded.Ok).record.peerPublic)
        assertTrue(store.updatePeer(pub, null))
        assertNull((store.load() as TrustStore.Loaded.Ok).record.peerPublic)
    }

    // --- PairingFlow ---

    private fun PairingFlow.go(vararg events: PairingEvent) = events.map { on(it) }

    @Test
    fun keyConfirmationPairsAndPersistsWithoutAnyUserStep() {
        // ADR-0007 rev 2 (owner, 2026-12-04): no code comparison; key confirmation is the commit point.
        val f = PairingFlow()
        val (begin, confirmed) = f.go(PairingEvent.Begin, PairingEvent.KeyConfirmed)
        assertEquals(PairingFlow.Transition(PairingState.UNPAIRED, PairingState.PENDING_LOCAL_CONSENT, emptyList()), begin)
        assertEquals(
            PairingFlow.Transition(PairingState.PENDING_LOCAL_CONSENT, PairingState.PAIRED,
                listOf(PairingAction.ERASE_ATTEMPT, PairingAction.PERSIST_PEER)),
            confirmed,
        )
        assertEquals(PairingState.PAIRED, f.state)
    }

    @Test
    fun nothingIsPersistedBeforeKeyConfirmation() {
        for (e in listOf(PairingEvent.Cancel, PairingEvent.AttemptExpired)) {
            val f = PairingFlow()
            f.on(PairingEvent.Begin)
            assertTrue(PairingAction.PERSIST_PEER !in f.on(e)!!.actions, "$e")
            assertNull(f.on(PairingEvent.KeyConfirmed), "a key confirmation after $e pairs nothing")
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
        assertEquals(
            listOf(PairingAction.SEND_REVOKE, PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION),
            f.on(PairingEvent.Unpair)!!.actions,
        )
        assertEquals(PairingState.REVOKED, f.state)
        assertEquals(PairingState.PENDING_LOCAL_CONSENT, f.on(PairingEvent.Begin)!!.to)
    }

    // ADR-0007 decision 10 amendment (PROPOSED): Unpair while PAIRED tells the peer with an authenticated Revoke first.

    @Test
    fun pairedUnpairSendsRevokeFirst() {
        val f = PairingFlow(PairingState.PAIRED)
        assertEquals(
            PairingFlow.Transition(PairingState.PAIRED, PairingState.REVOKED,
                listOf(PairingAction.SEND_REVOKE, PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)),
            f.on(PairingEvent.Unpair),
        )
    }

    @Test
    fun repairRequiredUnpairSendsNoRevoke() {
        // The keys are lost: no session of this pairing can be authenticated, so there is nobody to tell.
        val f = PairingFlow(PairingState.REPAIR_REQUIRED)
        assertEquals(
            PairingFlow.Transition(PairingState.REPAIR_REQUIRED, PairingState.REVOKED,
                listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)),
            f.on(PairingEvent.Unpair),
        )
    }

    @Test
    fun peerRevokedFromPairedForgetsThePeerAndClosesTheSession() {
        val f = PairingFlow(PairingState.PAIRED)
        val t = f.on(PairingEvent.PeerRevoked)
        // The pin goes and the session closes; no Revoke back, and the stored record (this phone's own key) stays.
        assertEquals(
            PairingFlow.Transition(PairingState.PAIRED, PairingState.REVOKED,
                listOf(PairingAction.FORGET_PEER, PairingAction.CLOSE_SESSION)),
            t,
        )
        assertFalse(PairingAction.CLEAR_TRUST in t!!.actions)
        assertFalse(PairingAction.SEND_REVOKE in t.actions)
        // A new pairing needs a new QR, as after a local Unpair.
        assertEquals(PairingState.PENDING_LOCAL_CONSENT, f.on(PairingEvent.Begin)!!.to)
    }

    @Test
    fun peerRevokedIsRefusedOutsidePaired() {
        for (s in PairingState.entries.filter { it != PairingState.PAIRED }) {
            val f = PairingFlow(s)
            assertNull(f.on(PairingEvent.PeerRevoked), "$s")
            assertEquals(s, f.state, "$s")
        }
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
            PairingState.UNPAIRED to listOf(PairingEvent.KeyConfirmed, PairingEvent.Unpair, PairingEvent.Cancel,
                PairingEvent.AttemptExpired, PairingEvent.PeerRevoked),
            PairingState.PENDING_LOCAL_CONSENT to listOf(PairingEvent.Begin, PairingEvent.Unpair, PairingEvent.TrustUnreadable,
                PairingEvent.PeerRevoked),
            PairingState.PAIRED to listOf(PairingEvent.Begin, PairingEvent.KeyConfirmed, PairingEvent.Cancel,
                PairingEvent.AttemptExpired),
            PairingState.EXPIRED_PAIRING_ATTEMPT to listOf(PairingEvent.KeyConfirmed, PairingEvent.Unpair, PairingEvent.Cancel,
                PairingEvent.AttemptExpired, PairingEvent.TrustUnreadable, PairingEvent.PeerRevoked),
            PairingState.REPAIR_REQUIRED to listOf(PairingEvent.KeyConfirmed, PairingEvent.Cancel, PairingEvent.AttemptExpired,
                PairingEvent.TrustUnreadable, PairingEvent.PeerRevoked),
            PairingState.REVOKED to listOf(PairingEvent.KeyConfirmed, PairingEvent.Unpair, PairingEvent.TrustUnreadable,
                PairingEvent.PeerRevoked, PairingEvent.Cancel, PairingEvent.AttemptExpired),
        )
        for ((s, events) in refused) for (e in events) {
            val f = PairingFlow(s)
            assertNull(f.on(e), "$s + $e")
            assertEquals(s, f.state, "$s + $e")
        }
        // Totality: every (state, event) pair is either refused above or a transition.
        val all = listOf(PairingEvent.Begin, PairingEvent.AttemptExpired, PairingEvent.Cancel, PairingEvent.KeyConfirmed,
            PairingEvent.Unpair, PairingEvent.TrustUnreadable, PairingEvent.PeerRevoked)
        for (s in PairingState.entries) for (e in all) {
            if (e in refused.getValue(s)) continue
            assertTrue(PairingFlow(s).on(e) != null, "$s + $e is neither refused nor a transition")
        }
    }

    @Test
    fun everyStateIsReachable() {
        val seen = mutableSetOf(PairingState.UNPAIRED)
        val f = PairingFlow()
        for (e in listOf(PairingEvent.Begin, PairingEvent.AttemptExpired, PairingEvent.Begin, PairingEvent.KeyConfirmed,
            PairingEvent.TrustUnreadable, PairingEvent.Unpair)) {
            seen += f.on(e)!!.to
        }
        assertTrue(seen.containsAll(PairingState.entries), "$seen")
    }
}
