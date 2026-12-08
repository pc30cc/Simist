package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.crypto.Spake2
import com.example.simcompanion.selfadb.crypto.Spake2Exception
import com.example.simcompanion.selfadb.crypto.Spake2Role
import com.example.simcompanion.selfadb.pair.PairingSession
import net.i2p.crypto.eddsa.math.GroupElement
import net.i2p.crypto.eddsa.spec.EdDSANamedCurveTable
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Test
import java.math.BigInteger
import java.security.MessageDigest
import java.security.SecureRandom

class Spake2Test {
    private val alice = { Spake2(Spake2Role.ALICE, PairingSession.CLIENT_NAME, PairingSession.SERVER_NAME) }
    private val bob = { Spake2(Spake2Role.BOB, PairingSession.SERVER_NAME, PairingSession.CLIENT_NAME) }

    @Test
    fun `same password gives both sides the same 64-byte key`() {
        repeat(20) { i ->
            val pw = "123456".toByteArray() + ByteArray(64) { (it * 7 + i).toByte() }
            val a = alice(); val b = bob()
            val ma = a.generateMessage(pw); val mb = b.generateMessage(pw)
            assertEquals(32, ma.size); assertEquals(32, mb.size)
            val ka = a.processMessage(mb); val kb = b.processMessage(ma)
            assertEquals(64, ka.size)
            assertArrayEquals(ka, kb)
        }
    }

    @Test
    fun `different passwords give different keys`() {
        val a = alice(); val b = bob()
        val ma = a.generateMessage("123456".toByteArray())
        val mb = b.generateMessage("123457".toByteArray())
        assertFalse(a.processMessage(mb).contentEquals(b.processMessage(ma)))
    }

    @Test
    fun `swapped names or same role do not agree`() {
        val pw = "000000".toByteArray()
        val a1 = alice(); val a2 = alice()
        val m1 = a1.generateMessage(pw); val m2 = a2.generateMessage(pw)
        assertFalse(a1.processMessage(m2).contentEquals(a2.processMessage(m1)))
    }

    @Test
    fun `peer message of the wrong size or off the curve is rejected`() {
        val a = alice()
        a.generateMessage("1".toByteArray())
        assertThrows(Spake2Exception::class.java) { a.processMessage(ByteArray(31)) }
        // y = 2 is not the y-coordinate of any edwards25519 point (no square root for x^2).
        val notOnCurve = ByteArray(32).also { it[0] = 2 }
        assertThrows(Spake2Exception::class.java) { a.processMessage(notOnCurve) }
    }

    @Test
    fun `messages are fresh per run and the state machine is one-shot`() {
        val pw = "42".toByteArray()
        val a = alice()
        val m1 = a.generateMessage(pw)
        assertThrows(IllegalStateException::class.java) { a.generateMessage(pw) }
        assertFalse(m1.contentEquals(alice().generateMessage(pw)))
        a.processMessage(bob().generateMessage(pw))
        assertThrows(IllegalStateException::class.java) { a.processMessage(m1) }
        assertThrows(IllegalStateException::class.java) { bob().processMessage(m1) }
    }

    @Test
    fun `left shift by three multiplies a 256-bit little-endian number by eight`() {
        val rnd = SecureRandom()
        repeat(50) {
            val n = ByteArray(32).also { rnd.nextBytes(it); it[31] = (it[31].toInt() and 0x1f).toByte() }
            val expected = le(n).shiftLeft(3)
            val copy = n.copyOf()
            Spake2.leftShift3(copy)
            assertEquals(expected, le(copy))
        }
    }

    @Test
    fun `password scalar hack yields a multiple of eight congruent to the scalar mod l`() {
        val rnd = SecureRandom()
        repeat(200) {
            val w = ORDER.subtract(BigInteger.ONE).min(BigInteger(253, rnd))
            val bytes = toLe(w)
            Spake2.applyPasswordScalarHack(bytes)
            val wPrime = le(bytes)
            assertEquals(BigInteger.ZERO, wPrime.mod(BigInteger.valueOf(8)))
            assertEquals(w.mod(ORDER), wPrime.mod(ORDER))
            assert(wPrime < ORDER.multiply(BigInteger.valueOf(8)))
        }
    }

    @Test
    fun `scalar multiplication handles scalars at and above 2^255 exactly`() {
        // For the base point (order l), s·B must equal (s mod l)·B for every 256-bit s, including the top-bit path.
        val b = SPEC.b
        val rnd = SecureRandom()
        repeat(10) {
            val s = BigInteger.ONE.shiftLeft(255).add(BigInteger(200, rnd)) // top bit set
            val viaTopBit = Spake2.scalarMultiply(b, toLe(s)).toByteArray()
            val reduced = Spake2.scalarMultiply(b, toLe(s.mod(ORDER))).toByteArray()
            assertArrayEquals(reduced, viaTopBit)
        }
        // And for a point with a small-order component (M is not cleared of its cofactor): 8l·M = identity only after
        // the cofactor is cleared, so compare (s)·M with (s - 8l)·M + 8l·M computed two ways via additions.
        val m = GroupElement(SPEC.curve, Spake2.hex("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e"), true)
        val s = ORDER.multiply(BigInteger.valueOf(8)).subtract(BigInteger.ONE) // 8l - 1 > 2^255
        val direct = Spake2.scalarMultiply(m, toLe(s)).toByteArray()
        val half = s.shiftRight(1) // < 2^255
        val h = Spake2.scalarMultiply(m, toLe(half))
        val twice = h.add(h.toCached()).toP3()
        val viaHalves = if (s.testBit(0)) twice.add(m.toP3().toCached()).toP3() else twice
        assertArrayEquals(viaHalves.toByteArray(), direct)
    }

    @Test
    fun `M and N are the BoringSSL points hashed from their seeds`() {
        // genpoint(): v = sha256(seed); retry with v = sha256(v) until v decodes to a point; encoded point == v.
        fun genpoint(seed: String): ByteArray {
            var v = MessageDigest.getInstance("SHA-256").digest(seed.toByteArray())
            while (true) {
                try {
                    GroupElement(SPEC.curve, v)
                    return v
                } catch (e: IllegalArgumentException) {
                    v = MessageDigest.getInstance("SHA-256").digest(v)
                }
            }
        }
        assertEquals("10e3df0ae37d8e7a99b5fe74b44672103dbddcbd06af680d71329a11693bc778", genpoint("edwards25519 point generation seed (N)").toHex())
        assertEquals("5ada7e4bf6ddd9adb6626d32131c6b5c51a1e347a3478f53cfcf441b88eed12e", genpoint("edwards25519 point generation seed (M)").toHex())
    }

    private companion object {
        val SPEC = EdDSANamedCurveTable.getByName(EdDSANamedCurveTable.ED_25519)
        val ORDER: BigInteger = BigInteger.ONE.shiftLeft(252).add(BigInteger("27742317777372353535851937790883648493"))
        fun le(b: ByteArray) = BigInteger(1, b.reversedArray())
        fun toLe(v: BigInteger): ByteArray {
            val be = v.toByteArray()
            val out = ByteArray(32)
            for (i in be.indices) {
                val j = be.size - 1 - i
                if (i < 32) out[i] = be[j] else require(be[j] == 0.toByte())
            }
            return out
        }
    }
}
