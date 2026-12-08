package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.key.SelfSignedCertificate
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.math.BigInteger
import java.security.MessageDigest
import java.security.interfaces.RSAPublicKey
import java.time.Instant
import java.util.Base64

class AdbKeyTest {
    private val id = AdbIdentity.generate()
    private val pub = id.keyPair.public as RSAPublicKey

    @Test
    fun `adb public key struct has the AOSP layout and values`() {
        val enc = AdbPublicKey.encode(pub)
        assertEquals(524, enc.size)
        fun u32(off: Int) = BigInteger(1, enc.copyOfRange(off, off + 4).reversedArray())
        assertEquals(BigInteger.valueOf(64), u32(0))
        val two32 = BigInteger.ONE.shiftLeft(32)
        // n0inv * n ≡ -1 (mod 2^32)
        assertEquals(two32.subtract(BigInteger.ONE), u32(4).multiply(pub.modulus).mod(two32))
        assertEquals(pub.modulus, BigInteger(1, enc.copyOfRange(8, 264).reversedArray()))
        assertEquals(BigInteger.ONE.shiftLeft(4096).mod(pub.modulus), BigInteger(1, enc.copyOfRange(264, 520).reversedArray()))
        assertEquals(BigInteger.valueOf(65537), u32(520))
        assertEquals(pub, AdbPublicKey.decode(enc))
    }

    @Test
    fun `line is base64 struct, space, label and parses back`() {
        val line = AdbPublicKey.line(pub, "gateway@phone")
        assertTrue(line.endsWith(" gateway@phone"))
        assertEquals(524, Base64.getDecoder().decode(line.substringBefore(' ')).size)
        assertEquals(pub, AdbPublicKey.parseLine(line))
        assertThrows(IllegalArgumentException::class.java) { AdbPublicKey.line(pub, "a\nb") }
        val tampered = AdbPublicKey.encode(pub).also { it[5] = (it[5] + 1).toByte() } // n0inv
        assertThrows(IllegalArgumentException::class.java) { AdbPublicKey.decode(tampered) }
    }

    @Test
    fun `certificate matches the AOSP x509 generator fields and verifies with its own key`() {
        val now = Instant.parse("2026-12-08T10:00:00Z")
        val cert = SelfSignedCertificate.create(id.keyPair, now)
        assertEquals(3, cert.version)
        assertEquals(BigInteger.ONE, cert.serialNumber)
        assertEquals(cert.subjectX500Principal, cert.issuerX500Principal)
        assertEquals("CN=Adb, O=Android, C=US", cert.subjectX500Principal.name.split(",").joinToString(", ") { it.trim() })
        assertEquals(now.epochSecond, cert.notBefore.toInstant().epochSecond)
        assertEquals(now.plusSeconds(10L * 365 * 24 * 3600).epochSecond, cert.notAfter.toInstant().epochSecond)
        assertEquals(Int.MAX_VALUE, cert.basicConstraints) // CA:TRUE, no path length
        assertTrue(cert.criticalExtensionOIDs.containsAll(listOf("2.5.29.19", "2.5.29.15")))
        val ku = cert.keyUsage
        assertTrue(ku[0] && ku[5] && ku[6] && !ku[1] && !ku[2])
        assertEquals("SHA256withRSA", cert.sigAlgName)
        cert.verify(id.keyPair.public)
        assertEquals(pub, cert.publicKey)
        // subjectKeyIdentifier = SHA-1 of the subjectPublicKey BIT STRING contents (RFC 5280 method 1, OpenSSL "hash").
        val ski = cert.getExtensionValue("2.5.29.14") // OCTET STRING { OCTET STRING { 20 bytes } }
        val rsaPublicKeyDer = id.keyPair.public.encoded.let { it.copyOfRange(it.size - 270, it.size) }
        assertArrayEquals(MessageDigest.getInstance("SHA-1").digest(rsaPublicKeyDer), ski.copyOfRange(ski.size - 20, ski.size))
    }
}
