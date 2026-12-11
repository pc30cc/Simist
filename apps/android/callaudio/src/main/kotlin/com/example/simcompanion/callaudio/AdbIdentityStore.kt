package com.example.simcompanion.callaudio

import com.example.simcompanion.protocol.BlobStore
import com.example.simcompanion.protocol.RecordSealer
import com.example.simcompanion.selfadb.client.AdbConnectProof
import com.example.simcompanion.selfadb.key.SelfSignedCertificate
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.security.interfaces.RSAPrivateCrtKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.RSAPublicKeySpec

/**
 * This app's own adb identity on this phone (docs/lab/CALL-AUDIO-2-product-route.md §4 components 2–3, §5): the
 * RSA-2048 key adbd learns when the user pairs, whether that pairing succeeded, and the connect-port pin of
 * [AdbConnectProof]. All three live in **one** record, sealed by [sealer] (in the app: AES-256-GCM under a
 * non-exportable Android Keystore key of its own alias) and kept in **one** no-backup file [blobs] that is replaced
 * atomically, so the key, the paired mark and the pin can never disagree after a crash, and none of them leaves the
 * phone in a backup.
 *
 * Record, version 1: `SCAK` | 0x01 | flags (bit 0: paired) | u16 key length | PKCS#8 private key | u8 pin length (0 or
 * 32) | pin. A record that does not open or does not parse is [Loaded.Unreadable]: the caller treats it as "not paired"
 * (the next pairing writes a fresh key over it), never as a reason to trust anything.
 */
class AdbIdentityStore(
    private val blobs: BlobStore,
    private val sealer: RecordSealer,
    private val random: SecureRandom = SecureRandom(),
) : AdbConnectProof.Store {

    /** The adb key with the self-signed certificate TLS presents for it (adbd matches the key, not the certificate). */
    class Identity(val keyPair: KeyPair) {
        val certificate: X509Certificate by lazy { SelfSignedCertificate.create(keyPair) }
    }

    sealed interface Loaded {
        data object Absent : Loaded
        class Ok(val identity: Identity, val paired: Boolean, val connectPin: ByteArray?) : Loaded
        data class Unreadable(val reason: String) : Loaded
    }

    @Synchronized
    fun load(): Loaded {
        val sealed = blobs.read() ?: return Loaded.Absent
        val plain = sealer.open(sealed) ?: return Loaded.Unreadable("the stored adb identity does not open")
        try {
            return decode(plain) ?: Loaded.Unreadable("the stored adb identity is malformed")
        } finally {
            plain.fill(0)
        }
    }

    /** True only when a readable record says the pairing succeeded. */
    val paired: Boolean
        get() = (load() as? Loaded.Ok)?.paired == true

    /** The identity to connect with: present only once paired. */
    fun pairedIdentity(): Identity? = (load() as? Loaded.Ok)?.takeIf { it.paired }?.identity

    /**
     * The identity to pair with: the stored key when one is readable (pairing the same key again is harmless: adbd
     * keeps one entry per key), otherwise a new RSA-2048 key stored as not yet paired. An unreadable record is
     * replaced here.
     */
    @Synchronized
    fun identityForPairing(): Identity {
        (load() as? Loaded.Ok)?.let { return it.identity }
        val g = KeyPairGenerator.getInstance("RSA")
        g.initialize(KEY_BITS, random)
        val kp = g.generateKeyPair()
        write(kp, paired = false, pin = null)
        return Identity(kp)
    }

    /**
     * The pairing with [identity] succeeded: mark it paired and drop any connect pin, so the first connect after a
     * (re)pairing the user just did records the connect port afresh ([AdbConnectProof] trust on first use).
     */
    @Synchronized
    fun markPaired(identity: Identity) {
        val now = load() as? Loaded.Ok ?: throw IllegalStateException("no stored adb identity to mark paired")
        check(now.identity.keyPair.public.encoded.contentEquals(identity.keyPair.public.encoded)) { "the stored adb key changed during pairing" }
        write(identity.keyPair, paired = true, pin = null)
    }

    /** Unpair in the app, or adbd no longer knows our key: delete the key, the mark and the pin. */
    @Synchronized
    fun forget() = blobs.delete()

    override fun loadConnectPin(): ByteArray? = (load() as? Loaded.Ok)?.connectPin

    @Synchronized
    override fun saveConnectPin(spkiSha256: ByteArray) {
        require(spkiSha256.size == PIN_BYTES) { "a connect pin is a SHA-256 hash" }
        val now = load() as? Loaded.Ok ?: throw IllegalStateException("no stored adb identity to pin against")
        check(now.paired) { "the connect port is pinned only after pairing" }
        write(now.identity.keyPair, paired = true, pin = spkiSha256)
    }

    @Synchronized
    override fun clearConnectPin() {
        val now = load() as? Loaded.Ok ?: return
        write(now.identity.keyPair, now.paired, pin = null)
    }

    private fun write(kp: KeyPair, paired: Boolean, pin: ByteArray?) {
        val key = kp.private.encoded
        val buf = ByteBuffer.allocate(MAGIC.size + 4 + key.size + 1 + (pin?.size ?: 0))
        buf.put(MAGIC).put(VERSION).put(if (paired) FLAG_PAIRED else 0).putShort(key.size.toShort()).put(key)
        buf.put((pin?.size ?: 0).toByte())
        pin?.let { buf.put(it) }
        val plain = buf.array()
        try {
            blobs.write(sealer.seal(plain))
        } finally {
            plain.fill(0)
            key.fill(0)
        }
    }

    private fun decode(b: ByteArray): Loaded? {
        if (b.size < MAGIC.size + 4 + 1 || !b.copyOfRange(0, MAGIC.size).contentEquals(MAGIC)) return null
        val buf = ByteBuffer.wrap(b, MAGIC.size, b.size - MAGIC.size)
        if (buf.get() != VERSION) return null
        val flags = buf.get().toInt()
        if ((flags and FLAG_PAIRED.toInt().inv()) != 0) return null
        val keyLen = buf.short.toInt() and 0xFFFF
        if (keyLen == 0 || buf.remaining() < keyLen + 1) return null
        val pkcs8 = ByteArray(keyLen).also { buf.get(it) }
        val pinLen = buf.get().toInt() and 0xFF
        if ((pinLen != 0 && pinLen != PIN_BYTES) || buf.remaining() != pinLen) {
            pkcs8.fill(0)
            return null
        }
        val pin = if (pinLen == 0) null else ByteArray(pinLen).also { buf.get(it) }
        val kp = try {
            val kf = KeyFactory.getInstance("RSA")
            val priv = kf.generatePrivate(PKCS8EncodedKeySpec(pkcs8)) as? RSAPrivateCrtKey ?: return null
            KeyPair(kf.generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent)), priv)
        } catch (e: GeneralSecurityException) {
            return null
        } finally {
            pkcs8.fill(0)
        }
        return Loaded.Ok(Identity(kp), paired = flags == FLAG_PAIRED.toInt(), connectPin = pin)
    }

    private companion object {
        val MAGIC = "SCAK".toByteArray(Charsets.US_ASCII)
        const val VERSION: Byte = 1
        const val FLAG_PAIRED: Byte = 1
        const val KEY_BITS = 2048
        const val PIN_BYTES = 32
    }
}
