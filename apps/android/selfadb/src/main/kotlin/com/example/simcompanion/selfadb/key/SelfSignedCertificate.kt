package com.example.simcompanion.selfadb.key

import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.security.KeyPair
import java.security.MessageDigest
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.time.Instant
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter

/**
 * The client certificate adb presents in its TLS handshakes, as AOSP x509_generator.cpp builds it: X.509 v3, serial 1,
 * valid from now for 10 * 365 days, subject = issuer = C=US, O=Android, CN=Adb; extensions basicConstraints
 * critical CA:TRUE, keyUsage critical keyCertSign|cRLSign|digitalSignature, subjectKeyIdentifier = SHA-1 of the key;
 * signed with SHA256withRSA by the key itself. adbd only looks at the public key (it must be one it has paired).
 * Built with a small DER writer because Android has no public certificate-builder API.
 */
object SelfSignedCertificate {
    private const val LIFETIME_SECONDS = 10L * 365 * 24 * 60 * 60
    private val SHA256_WITH_RSA = byteArrayOf(0x2a, 0x86.toByte(), 0x48, 0x86.toByte(), 0xf7.toByte(), 0x0d, 0x01, 0x01, 0x0b)
    private val OID_C = byteArrayOf(0x55, 0x04, 0x06)
    private val OID_O = byteArrayOf(0x55, 0x04, 0x0a)
    private val OID_CN = byteArrayOf(0x55, 0x04, 0x03)
    private val OID_BASIC_CONSTRAINTS = byteArrayOf(0x55, 0x1d, 0x13)
    private val OID_KEY_USAGE = byteArrayOf(0x55, 0x1d, 0x0f)
    private val OID_SUBJECT_KEY_ID = byteArrayOf(0x55, 0x1d, 0x0e)
    private val UTC = DateTimeFormatter.ofPattern("yyMMddHHmmss'Z'").withZone(ZoneOffset.UTC)
    private val GENERALIZED = DateTimeFormatter.ofPattern("yyyyMMddHHmmss'Z'").withZone(ZoneOffset.UTC)

    fun create(keyPair: KeyPair, now: Instant = Instant.now()): X509Certificate {
        val spki = keyPair.public.encoded // SubjectPublicKeyInfo DER
        val name = seq(
            set(seq(oid(OID_C), printable("US"))),
            set(seq(oid(OID_O), utf8OrPrintable("Android"))),
            set(seq(oid(OID_CN), utf8OrPrintable("Adb"))),
        )
        val algorithm = seq(oid(SHA256_WITH_RSA), byteArrayOf(0x05, 0x00))
        val notAfter = now.plusSeconds(LIFETIME_SECONDS)
        val keyId = MessageDigest.getInstance("SHA-1").digest(subjectPublicKeyBits(spki))
        val extensions = seq(
            seq(oid(OID_BASIC_CONSTRAINTS), bool(true), octets(seq(bool(true)))),
            // keyUsage bits: digitalSignature(0), keyCertSign(5), cRLSign(6) -> 1000 0110, 1 unused bit
            seq(oid(OID_KEY_USAGE), bool(true), octets(tlv(0x03, byteArrayOf(0x01, 0x86.toByte())))),
            seq(oid(OID_SUBJECT_KEY_ID), octets(octets(keyId))),
        )
        val tbs = seq(
            tlv(0xa0, integer(BigInteger.valueOf(2))), // version v3
            integer(BigInteger.ONE),
            algorithm,
            name,
            seq(time(now), time(notAfter)),
            name,
            spki,
            tlv(0xa3, extensions),
        )
        val signer = Signature.getInstance("SHA256withRSA")
        signer.initSign(keyPair.private)
        signer.update(tbs)
        val signature = signer.sign()
        val der = seq(tbs, algorithm, tlv(0x03, byteArrayOf(0) + signature))
        return CertificateFactory.getInstance("X.509").generateCertificate(der.inputStream()) as X509Certificate
    }

    /** The BIT STRING contents (without the unused-bits byte) of a SubjectPublicKeyInfo: what RFC 5280 4.2.1.2 hashes. */
    private fun subjectPublicKeyBits(spki: ByteArray): ByteArray {
        var p = 0
        fun readHeader(): Pair<Int, Int> { // returns tag, length; advances p past the header
            val tag = spki[p++].toInt() and 0xff
            var len = spki[p++].toInt() and 0xff
            if (len and 0x80 != 0) {
                val n = len and 0x7f
                len = 0
                repeat(n) { len = (len shl 8) or (spki[p++].toInt() and 0xff) }
            }
            return tag to len
        }
        readHeader() // outer SEQUENCE
        val (_, algLen) = readHeader() // AlgorithmIdentifier
        p += algLen
        val (tag, bitsLen) = readHeader()
        require(tag == 0x03)
        return spki.copyOfRange(p + 1, p + bitsLen)
    }

    private fun time(t: Instant): ByteArray {
        val year = t.atZone(ZoneOffset.UTC).year
        return if (year in 1950..2049) tlv(0x17, UTC.format(t).toByteArray(Charsets.US_ASCII))
        else tlv(0x18, GENERALIZED.format(t).toByteArray(Charsets.US_ASCII))
    }

    private fun printable(s: String) = tlv(0x13, s.toByteArray(Charsets.US_ASCII))
    private fun utf8OrPrintable(s: String) = printable(s)
    private fun oid(body: ByteArray) = tlv(0x06, body)
    private fun bool(v: Boolean) = tlv(0x01, byteArrayOf(if (v) 0xff.toByte() else 0))
    private fun octets(body: ByteArray) = tlv(0x04, body)
    private fun integer(v: BigInteger) = tlv(0x02, v.toByteArray())
    private fun seq(vararg parts: ByteArray) = tlv(0x30, concat(parts))
    private fun set(vararg parts: ByteArray) = tlv(0x31, concat(parts))

    private fun concat(parts: Array<out ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        parts.forEach { out.write(it) }
        return out.toByteArray()
    }

    private fun tlv(tag: Int, body: ByteArray): ByteArray {
        val out = ByteArrayOutputStream(body.size + 6)
        out.write(tag)
        val n = body.size
        when {
            n < 0x80 -> out.write(n)
            n < 0x100 -> { out.write(0x81); out.write(n) }
            n < 0x10000 -> { out.write(0x82); out.write(n ushr 8); out.write(n and 0xff) }
            else -> { out.write(0x83); out.write(n ushr 16); out.write((n ushr 8) and 0xff); out.write(n and 0xff) }
        }
        out.write(body)
        return out.toByteArray()
    }
}
