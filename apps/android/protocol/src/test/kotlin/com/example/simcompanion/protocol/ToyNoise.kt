package com.example.simcompanion.protocol

import java.security.MessageDigest

/*
 * NOT cryptography. A deterministic stand-in for the secure-session library so that the driver tests
 * can run NoiseLinkAuthenticator's message flow without native code. The real library is tested
 * through the binding in :securesession (NoiseLinkAuthenticatorTest) and in Rust.
 */

/**
 * A side whose handshakes succeed only against a peer holding the same [secret] (changeable between handshakes).
 * Like XKpsk3, a PAIRING also carries [psk] in its third message only, which the initiator writes: a wrong PSK is
 * seen by the responder alone, after the initiator's handshake has finished. Pins like InMemoryNoiseKeyring: the
 * responder when its PAIRING finishes, the initiator only at [sessionConfirmed]. [binding] is the PB1 binding the
 * PAIRING prologue carries (null: no pairing bootstrap); like Noise, a prologue mismatch fails message 1.
 */
internal class ToyNoiseKeyring(
    var secret: Int,
    var psk: Int = 0,
    var binding: ByteArray? = PairingBootstrap.binding(1, 0, ByteArray(PairingConstants.ATTEMPT_ID_BYTES)),
) : NoiseKeyring {
    var pinned = false
    val modes = mutableListOf<NoiseMode>()
    val confirmations = mutableListOf<String>()
    val failures = mutableListOf<String>()
    val prologues = mutableListOf<ByteArray>()

    override fun initiatorMode() = if (pinned) NoiseMode.RECONNECT else NoiseMode.PAIRING

    override fun pairingBinding(): ByteArray? = binding?.copyOf()

    override fun handshakeFailed(mode: NoiseMode?, initiator: Boolean) {
        failures += "$mode ${if (initiator) "initiator" else "responder"}"
    }

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine {
        modes += mode
        prologues += prologue
        val pairing = mode == NoiseMode.PAIRING
        return ToyEngine(if (pairing) 3 else 2, initiator, secret, if (pairing) psk else null, prologue) {
            if (pairing && !initiator) pinned = true
        }
    }

    override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
        confirmations += "$mode ${if (initiator) "initiator" else "responder"}"
        if (mode == NoiseMode.PAIRING && initiator) pinned = true
    }
}

internal class ToyEngine(
    private val total: Int,
    private val initiator: Boolean,
    private val secret: Int,
    /** Carried by message 3 (index 2) only, as in XKpsk3; null for a handshake without a PSK. */
    private val psk: Int?,
    prologue: ByteArray,
    private val onFinished: () -> Unit,
) : NoiseHandshakeEngine {
    private var index = 0
    private val transcript = MessageDigest.getInstance("SHA-256").also { it.update(prologue) }

    /** Message 1 carries a tag of the prologue, so a different prologue fails it, as in Noise. */
    private val prologueTag = MessageDigest.getInstance("SHA-256").digest(prologue)[0]

    private fun myTurn() = (index % 2 == 0) == initiator

    private fun header(): ByteArray =
        byteArrayOf(index.toByte(), secret.toByte()) +
            (if (index == 0) byteArrayOf(prologueTag) else ByteArray(0)) +
            (if (psk != null && index == 2) byteArrayOf(psk.toByte()) else ByteArray(0))

    override fun writeMessage(payload: ByteArray): ByteArray {
        check(index < total && myTurn()) { "out of turn" }
        val m = header() + payload
        transcript.update(m)
        index++
        return m
    }

    override fun readMessage(message: ByteArray): ByteArray {
        check(index < total && !myTurn()) { "out of turn" }
        val h = header()
        require(message.size >= h.size && message.copyOf(h.size).contentEquals(h)) { "rejected" }
        transcript.update(message)
        index++
        return message.copyOfRange(h.size, message.size)
    }

    override fun isFinished() = index == total
    override fun handshakeHash(): ByteArray = (transcript.clone() as MessageDigest).digest()

    override fun intoTransport(): NoiseTransport {
        check(isFinished())
        onFinished()
        return ToyTransport(secret)
    }

    override fun close() {}
}

internal class ToyTransport(private val secret: Int) : NoiseTransport {
    override fun seal(plaintext: ByteArray) = byteArrayOf(secret.toByte()) + plaintext

    override fun open(ciphertext: ByteArray): ByteArray {
        require(ciphertext.isNotEmpty() && ciphertext[0] == secret.toByte()) { "rejected" }
        return ciphertext.copyOfRange(1, ciphertext.size)
    }
}
