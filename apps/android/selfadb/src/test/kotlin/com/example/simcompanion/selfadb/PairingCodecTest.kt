package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.crypto.HkdfSha256
import com.example.simcompanion.selfadb.pair.PairingCipher
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PairingPacket
import com.example.simcompanion.selfadb.pair.PairingQr
import com.example.simcompanion.selfadb.pair.PeerInfo
import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

class PairingCodecTest {
    @Test
    fun `HKDF-SHA256 matches RFC 5869 test cases 1 and 3`() {
        val ikm = ByteArray(22) { 0x0b }
        assertEquals(
            "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
            HkdfSha256.derive(ikm, hex("000102030405060708090a0b0c"), hex("f0f1f2f3f4f5f6f7f8f9"), 42).toHex(),
        )
        // Case 3: no salt, no info — the shape adb uses (salt absent).
        assertEquals(
            "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8",
            HkdfSha256.derive(ikm, null, ByteArray(0), 42).toHex(),
        )
    }

    @Test
    fun `cipher uses the adb key derivation and a little-endian counter nonce`() {
        val spakeKey = ByteArray(64) { it.toByte() }
        val sealed0 = PairingCipher(spakeKey).encrypt("hello".toByteArray())
        // Independent reconstruction with the platform AES-GCM: key = HKDF(spakeKey, -, info, 16), nonce 0.
        val key = SecretKeySpec(HkdfSha256.derive(spakeKey, null, "adb pairing_auth aes-128-gcm key".toByteArray(), 16), "AES")
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, ByteArray(12)))
        assertEquals("hello", String(c.doFinal(sealed0)))
        assertEquals("05000000000000000000000000".substring(0, 24), PairingCipher.nonce(5).toHex())
        assertEquals("0201000000000000" + "00000000", PairingCipher.nonce(0x0102).toHex())
    }

    @Test
    fun `counters advance per message and a wrong key fails as DECRYPT`() {
        val k = ByteArray(64) { 9 }
        val tx = PairingCipher(k); val rx = PairingCipher(k)
        val m0 = tx.encrypt(byteArrayOf(1)); val m1 = tx.encrypt(byteArrayOf(1))
        assertNotEquals(m0.toHex(), m1.toHex())
        assertArrayEquals(byteArrayOf(1), rx.decrypt(m0))
        assertArrayEquals(byteArrayOf(1), rx.decrypt(m1))
        val replayRx = PairingCipher(k)
        assertThrows(PairingException::class.java) { replayRx.decrypt(m1) } // m1 needs counter 1
        val e = assertThrows(PairingException::class.java) { PairingCipher(ByteArray(64) { 8 }).decrypt(m0) }
        assertEquals(PairingFailure.DECRYPT, e.failure)
    }

    @Test
    fun `packet header is version, type, big-endian length and enforces the windows`() {
        val p = PairingPacket.encode(PairingPacket.Type.PEER_INFO, ByteArray(0x0102))
        assertEquals("010100000102", p.copyOfRange(0, 6).toHex())
        val h = PairingPacket.decodeHeader(p.copyOfRange(0, 6))
        assertEquals(1, h.type); assertEquals(0x102, h.payloadLength)
        assertThrows(PairingException::class.java) { PairingPacket.decodeHeader(hex("020000000001")) } // version 2
        assertThrows(PairingException::class.java) { PairingPacket.decodeHeader(hex("010000000000")) } // empty
        assertThrows(PairingException::class.java) { PairingPacket.decodeHeader(hex("010000004001")) } // 16385
        assertEquals(16384, PairingPacket.decodeHeader(hex("010000004000")).payloadLength)
        assertThrows(IllegalArgumentException::class.java) { PairingPacket.encode(PairingPacket.Type.SPAKE2_MSG, ByteArray(0)) }
    }

    @Test
    fun `peer info is 8192 bytes, type first, NUL padded`() {
        val info = PeerInfo.rsaPublicKey("QUJD user@host")
        val enc = info.encode()
        assertEquals(8192, enc.size)
        assertEquals(0, enc[0].toInt())
        assertEquals("QUJD user@host", PeerInfo.decode(enc).text)
        assertTrue(enc.copyOfRange(1 + 14, 8192).all { it == 0.toByte() })
        assertThrows(PairingException::class.java) { PeerInfo.decode(ByteArray(8191)) }
        val guid = PeerInfo.decode(ByteArray(8192).also { it[0] = 1; "adb-XYZ".toByteArray().copyInto(it, 1) })
        assertEquals(PeerInfo.TYPE_DEVICE_GUID, guid.type); assertEquals("adb-XYZ", guid.text)
    }

    @Test
    fun `pairing QR is the Settings ADB format and escapes reserved characters`() {
        assertEquals("WIFI:T:ADB;S:sc-abc;P:secret;;", PairingQr("sc-abc", "secret").text)
        assertEquals("WIFI:T:ADB;S:a\\;b;P:c\\:d\\\\;;", PairingQr("a;b", "c:d\\").text)
        val r1 = PairingQr.random(); val r2 = PairingQr.random()
        assertTrue(r1.serviceName.startsWith("sc-") && r1.serviceName.length == 13 && r1.password.length == 17)
        assertNotEquals(r1, r2)
        assertTrue(Regex("[A-Za-z0-9-]+").matches(r1.serviceName + r1.password))
    }
}
