package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.crypto.Spake2
import com.example.simcompanion.selfadb.crypto.Spake2Role
import com.example.simcompanion.selfadb.pair.PairingSession
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Test
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * A pinned vector for the SPAKE2 port with fixed "random" bytes. Produced by this implementation on 2026-12-08 (the
 * same code the real platform-tools adb — BoringSSL SPAKE2, Alice — paired with in SelfAdbInteropTest) and reproduced
 * by an independent Python reference sharing no code with it (scripts/selfadb/spake2_reference.py --check: plain
 * integers, textbook edwards25519 formulas). Not an upstream BoringSSL vector (none is published for spake25519). It
 * pins the transcript order, names, cofactor clearing, the password-scalar hack and the masks between interop runs.
 */
class Spake2VectorTest {
    private class FixedRandom(seed: String) : SecureRandom() {
        private var block = MessageDigest.getInstance("SHA-512").digest(seed.toByteArray())
        override fun nextBytes(bytes: ByteArray) {
            var off = 0
            while (off < bytes.size) {
                val n = minOf(block.size, bytes.size - off)
                block.copyInto(bytes, off, 0, n)
                off += n
                block = MessageDigest.getInstance("SHA-512").digest(block)
            }
        }
    }

    @Test
    fun `fixed inputs give the pinned messages and key`() {
        val password = "482913".toByteArray() + ByteArray(64) { (0xa0 + it).toByte() }
        val alice = Spake2(Spake2Role.ALICE, PairingSession.CLIENT_NAME, PairingSession.SERVER_NAME, FixedRandom("alice"))
        val bob = Spake2(Spake2Role.BOB, PairingSession.SERVER_NAME, PairingSession.CLIENT_NAME, FixedRandom("bob"))
        val ma = alice.generateMessage(password)
        val mb = bob.generateMessage(password)
        val ka = alice.processMessage(mb)
        val kb = bob.processMessage(ma)
        assertEquals(ka.toHex(), kb.toHex())
        assertEquals(ALICE_MSG, ma.toHex())
        assertEquals(BOB_MSG, mb.toHex())
        assertEquals(KEY, ka.toHex())
    }

    private companion object {
        const val ALICE_MSG = "6f1581f6f0ba85e14700d602453888d81011692a0917324bbb1bb49955c2ecf9"
        const val BOB_MSG = "95c593875ce0105a6f7cbcabeed7ad267f1379181ff131446ccf53454d5e79c7"
        const val KEY =
            "676500dfe90a102d98d6c1b4b57fb30bf92615a2efa1eb810681421ff7c90f8439738f446bc534e6aaa80b1778434b37821c12767e5f6e6aa9a698138581c5fa"
    }
}
