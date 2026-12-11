package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.client.AdbConnectProof
import com.example.simcompanion.selfadb.tls.AdbTls
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class AdbIdentityStoreTest {
    private val blobs = MemoryBlobStore()
    private val sealer = XorSealer()
    private val store = AdbIdentityStore(blobs, sealer)

    @Test fun nothingStoredMeansNotPairedAndNoPin() {
        assertSame(AdbIdentityStore.Loaded.Absent, store.load())
        assertFalse(store.paired)
        assertNull(store.pairedIdentity())
        assertNull(store.loadConnectPin())
    }

    @Test fun aKeyForPairingIsStoredUnpairedAndReused() {
        val first = store.identityForPairing()
        assertFalse(store.paired)
        assertNull("an unpaired key is never used to connect", store.pairedIdentity())
        val again = store.identityForPairing()
        assertArrayEquals(first.keyPair.public.encoded, again.keyPair.public.encoded)
        assertEquals(2048, (first.keyPair.public as java.security.interfaces.RSAPublicKey).modulus.bitLength())
    }

    @Test fun markPairedMakesTheSameKeyTheConnectIdentity() {
        val id = store.identityForPairing()
        store.markPaired(id)
        assertTrue(store.paired)
        assertArrayEquals(id.keyPair.public.encoded, store.pairedIdentity()!!.keyPair.public.encoded)
        assertArrayEquals(id.keyPair.private.encoded, store.pairedIdentity()!!.keyPair.private.encoded)
    }

    @Test fun theRecordIsSealedNeverStoredInTheClear() {
        val id = store.identityForPairing()
        val raw = blobs.read()!!
        assertTrue("the sealer was used", sealer.sealed > 0)
        assertFalse(raw.containsSlice("SCAK".toByteArray()))
        assertFalse(raw.containsSlice(id.keyPair.private.encoded.copyOfRange(0, 32)))
    }

    @Test fun theConnectPinIsKeptOnlyForAPairedKeyAndClearedByAFreshPairing() {
        val id = store.identityForPairing()
        try {
            store.saveConnectPin(ByteArray(32) { 1 })
            fail("pinned before pairing")
        } catch (expected: IllegalStateException) {
        }
        store.markPaired(id)
        store.saveConnectPin(ByteArray(32) { 7 })
        assertArrayEquals(ByteArray(32) { 7 }, store.loadConnectPin())
        assertTrue("the pin does not unpair", store.paired)
        store.markPaired(id)
        assertNull("a pairing the user just did records the connect port afresh", store.loadConnectPin())
        store.saveConnectPin(ByteArray(32) { 9 })
        store.clearConnectPin()
        assertNull(store.loadConnectPin())
        assertTrue(store.paired)
    }

    @Test fun aPinIsAHash() {
        store.markPaired(store.identityForPairing())
        try {
            store.saveConnectPin(ByteArray(16))
            fail("a 16-byte pin was accepted")
        } catch (expected: IllegalArgumentException) {
        }
    }

    @Test fun aRecordThatDoesNotOpenIsUnreadableAndReplacedByTheNextPairing() {
        val old = store.identityForPairing()
        store.markPaired(old)
        sealer.broken = true
        assertTrue(store.load() is AdbIdentityStore.Loaded.Unreadable)
        assertFalse(store.paired)
        assertNull(store.pairedIdentity())
        assertNull(store.loadConnectPin())
        sealer.broken = false
        blobs.write(byteArrayOf(0x00, 0x01)) // altered bytes: the sealer refuses them
        assertTrue(store.load() is AdbIdentityStore.Loaded.Unreadable)
        val fresh = store.identityForPairing()
        assertFalse(fresh.keyPair.public.encoded.contentEquals(old.keyPair.public.encoded))
        assertFalse("a replaced record starts unpaired", store.paired)
    }

    @Test fun malformedRecordsAreUnreadable() {
        val good = run {
            store.markPaired(store.identityForPairing())
            store.saveConnectPin(ByteArray(32) { 3 })
            sealer.open(blobs.read()!!)!!
        }
        fun loadPlain(plain: ByteArray) = AdbIdentityStore(MemoryBlobStore(sealer.seal(plain)), sealer).load()
        assertTrue(loadPlain(good) is AdbIdentityStore.Loaded.Ok)
        val badMagic = good.copyOf().also { it[0] = 'X'.code.toByte() }
        val badVersion = good.copyOf().also { it[4] = 2 }
        val unknownFlag = good.copyOf().also { it[5] = 3 }
        val trailing = good + byteArrayOf(0)
        val shortPin = good.copyOf(good.size - 1)
        val zeroKey = good.copyOf().also { it[6] = 0; it[7] = 0 }
        for ((name, plain) in listOf("magic" to badMagic, "version" to badVersion, "flag" to unknownFlag, "trailing" to trailing,
            "pin" to shortPin, "key length" to zeroKey, "empty" to ByteArray(0))) {
            assertTrue(name, loadPlain(plain) is AdbIdentityStore.Loaded.Unreadable)
        }
    }

    @Test fun forgetDeletesKeyMarkAndPin() {
        store.markPaired(store.identityForPairing())
        store.saveConnectPin(ByteArray(32) { 5 })
        store.forget()
        assertSame(AdbIdentityStore.Loaded.Absent, store.load())
        assertNull(store.loadConnectPin())
        assertFalse(store.paired)
    }

    @Test fun markPairedRefusesAKeyThatIsNotTheStoredOne() {
        store.identityForPairing()
        val other = AdbIdentityStore(MemoryBlobStore(), XorSealer()).identityForPairing()
        try {
            store.markPaired(other)
            fail("a foreign key was marked paired")
        } catch (expected: IllegalStateException) {
        }
        assertFalse(store.paired)
    }

    @Test fun theStoreBacksTheAdbProofFirstUseThenPin() {
        val id = store.identityForPairing()
        store.markPaired(id)
        val proof = AdbConnectProof(store)
        assertSame(AdbTls.ServerTrust.Any, proof.trust())
        val adbd = AdbIdentityStore(MemoryBlobStore(), XorSealer()).identityForPairing().certificate
        assertEquals(AdbConnectProof.Outcome.RECORDED, proof.recordOrConfirm(adbd))
        val pinned = proof.trust()
        assertTrue(pinned is AdbTls.ServerTrust.Pinned)
        assertArrayEquals(AdbTls.spkiSha256(adbd), (pinned as AdbTls.ServerTrust.Pinned).spkiSha256)
        // A new store over the same file (the next app start) sees the same pin.
        assertNotNull(AdbIdentityStore(blobs, sealer).loadConnectPin())
        assertEquals(AdbConnectProof.Outcome.CONFIRMED, AdbConnectProof(AdbIdentityStore(blobs, sealer)).recordOrConfirm(adbd))
    }

    private fun ByteArray.containsSlice(needle: ByteArray): Boolean =
        (0..size - needle.size).any { i -> needle.indices.all { this[i + it] == needle[it] } }
}
