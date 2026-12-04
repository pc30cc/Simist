package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.NoiseHandshakeEngine
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.NoiseTransport

/*
 * Adapters from the generated UniFFI binding (sc_secure_session.kt) to the :protocol Noise
 * interfaces (ADR-0005 candidate A, PROPOSED). Hand-written; the binding itself is generated.
 */

/** [NoiseHandshakeEngine] over one [NoiseHandshake]; [onFinished] gets the peer's static key. */
class UniffiNoiseEngine(
    private val handshake: NoiseHandshake,
    private val onFinished: (peerStatic: ByteArray?) -> Unit = {},
) : NoiseHandshakeEngine {
    override fun writeMessage(payload: ByteArray): ByteArray = handshake.writeMessage(payload)
    override fun readMessage(message: ByteArray): ByteArray = handshake.readMessage(message)
    override fun isFinished(): Boolean = handshake.isFinished()
    override fun handshakeHash(): ByteArray = handshake.handshakeHash() ?: throw IllegalStateException("no handshake hash")

    override fun intoTransport(): NoiseTransport {
        val peer = handshake.peerStatic()
        val session = handshake.intoSession()
        handshake.close()
        onFinished(peer)
        return UniffiNoiseTransport(session)
    }

    override fun close() = handshake.close()
}

/** [NoiseTransport] over a [NoiseSession]. The native session is freed when this is collected. */
class UniffiNoiseTransport(private val session: NoiseSession) : NoiseTransport {
    override fun seal(plaintext: ByteArray): ByteArray = session.seal(plaintext)
    override fun open(ciphertext: ByteArray): ByteArray = session.open(ciphertext)
}

/**
 * Keys held in memory for the life of the process: the B02 device spike and tests only. Not the
 * product's key storage (ADR-0005 item 6: Android Keystore / iOS Keychain, open), and a PSK given
 * here is not single-use (item 3, open).
 *
 * Initiator (companion): [localPrivate], the gateway's static key [gatewayPublic] and [psk] from the
 * QR. Responder (gateway): [localPrivate] and [psk]. After a successful pairing the peer's static key
 * is pinned and later handshakes use [NoiseMode.RECONNECT]; [unpair] forgets it. The responder pins
 * when its XKpsk3 handshake finishes (message 3 proved the initiator's PSK and static key); the
 * initiator pins only at [sessionConfirmed], when the gateway's first record opens, because its own
 * handshake finishes before it can know whether the gateway accepted the PSK.
 */
class InMemoryNoiseKeyring(
    private val localPrivate: ByteArray,
    private val gatewayPublic: ByteArray? = null,
    private val psk: ByteArray? = null,
) : NoiseKeyring {
    @Volatile
    var pinnedPeer: ByteArray? = null
        private set

    override fun initiatorMode(): NoiseMode = if (pinnedPeer != null) NoiseMode.RECONNECT else NoiseMode.PAIRING

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
        val h = when (mode) {
            NoiseMode.PAIRING -> {
                val k = psk ?: return null
                if (initiator) {
                    NoiseHandshake.pairingInitiator(localPrivate, gatewayPublic ?: return null, k, prologue)
                } else {
                    NoiseHandshake.pairingResponder(localPrivate, k, prologue)
                }
            }
            NoiseMode.RECONNECT -> NoiseHandshake.reconnect(initiator, localPrivate, pinnedPeer ?: return null, prologue)
        }
        return UniffiNoiseEngine(h) { peer ->
            if (mode == NoiseMode.PAIRING && !initiator) pinnedPeer = peer
        }
    }

    override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
        if (mode == NoiseMode.PAIRING && initiator) pinnedPeer = gatewayPublic
    }

    fun unpair() {
        pinnedPeer = null
    }
}
