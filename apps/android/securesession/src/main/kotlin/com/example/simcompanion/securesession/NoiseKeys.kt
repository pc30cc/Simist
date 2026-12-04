package com.example.simcompanion.securesession

import com.example.simcompanion.protocol.NoiseHandshakeEngine
import com.example.simcompanion.protocol.NoiseKeyring
import com.example.simcompanion.protocol.NoiseMode
import com.example.simcompanion.protocol.NoiseTransport
import com.example.simcompanion.protocol.PairingAttempt
import com.example.simcompanion.protocol.PairingBootstrap
import com.example.simcompanion.protocol.PairingConstants
import com.example.simcompanion.protocol.PairingWindow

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
        try {
            onFinished(peer)
        } catch (e: Exception) {
            session.close() // a refused PAIRING: free its keys now, not at collection
            throw e
        }
        return UniffiNoiseTransport(session)
    }

    override fun close() = handshake.close()
}

/** [NoiseTransport] over a [NoiseSession]. [close] frees the native session at once (the driver calls it when the session ends). */
class UniffiNoiseTransport(private val session: NoiseSession) : NoiseTransport {
    override fun seal(plaintext: ByteArray): ByteArray = session.seal(plaintext)
    override fun open(ciphertext: ByteArray): ByteArray = session.open(ciphertext)
    override fun close() = session.close()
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
 * handshake finishes before it can know whether the gateway accepted the PSK. The PAIRING prologue carries the PB1
 * binding of [attemptId] (PAIRING.md section 5); both sides must use the same one.
 */
class InMemoryNoiseKeyring(
    private val localPrivate: ByteArray,
    private val gatewayPublic: ByteArray? = null,
    private val psk: ByteArray? = null,
    private val attemptId: ByteArray = ByteArray(PairingConstants.ATTEMPT_ID_BYTES),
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

    override fun pairingBinding(): ByteArray? = if (psk == null) null else PairingBootstrap.binding(PairingConstants.FORMAT, 0, attemptId)

    override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
        if (mode == NoiseMode.PAIRING && initiator) pinnedPeer = gatewayPublic
    }

    fun unpair() {
        pinnedPeer = null
    }
}

/**
 * Reads the static private key from [source] for one handshake and zeroes that copy as soon as [use] returns or throws
 * (DECISIONS D19 item 4): the keyrings below hold no private key between handshakes. Null when [source] cannot read it.
 * The copies the binding and `snow` make are outside this wipe (docs/security/RA-001-snow-key-state.md).
 */
internal inline fun <T> withLocalKey(source: () -> ByteArray?, use: (ByteArray) -> T): T? {
    val key = source() ?: return null
    try {
        return use(key)
    } finally {
        key.fill(0)
    }
}

/** A PAIRING whose message 3 opened after its window had closed: refused, nothing pinned. */
class PairingRefused(message: String) : IllegalStateException(message)

/**
 * The gateway's keyring over a [PairingWindow] (PAIRING.md section 3; ADR-0007 PROPOSED): a PAIRING runs only while the
 * window is open, with its PSK and PB1 binding; the first PAIRING whose message 3 opens consumes the window, and failed
 * PAIRINGs count towards its limit. The pinned companion key is held in memory (storage: ADR-0005 item 6, open).
 * [onWindowChange] reports each new window state seen by this keyring (opened through [openWindow], consumed, closed
 * by failures, or found expired or cancelled when a PAIRING needs it), for diagnostics: never key material.
 *
 * [localPrivateKey] reads the gateway's static private key for one handshake (the app: from the sealed stored trust):
 * a new copy, zeroed here once the handshake object exists; null refuses the handshake.
 */
class GatewayNoiseKeyring(
    private val localPrivateKey: () -> ByteArray?,
    val window: PairingWindow,
    /** The companion's static key from the stored trust, if this gateway is already paired. */
    pinnedPeer: ByteArray? = null,
    private val onWindowChange: (PairingWindow.State) -> Unit = {},
) : NoiseKeyring {
    /** The companion's static key: from a pairing whose message 3 opened, or from the stored trust at start. */
    @Volatile
    var pinnedPeer: ByteArray? = pinnedPeer?.copyOf()
        private set

    private var reported: PairingWindow.State? = null

    /** Opens a new pairing window (PAIRING.md section 3): its payload is what the QR shows. */
    fun openWindow(): PairingBootstrap = window.open().also { report() }

    @Synchronized
    private fun report() {
        val s = window.state
        if (s != reported) {
            reported = s
            onWindowChange(s)
        }
    }

    override fun initiatorMode(): NoiseMode = NoiseMode.RECONNECT // the gateway is never the initiator

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
        if (initiator) return null
        val h = when (mode) {
            NoiseMode.PAIRING -> {
                val psk = window.bootstrap()?.psk ?: return null
                try {
                    withLocalKey(localPrivateKey) { k -> NoiseHandshake.pairingResponder(k, psk, prologue) }
                } finally {
                    psk.fill(0)
                }
            }
            NoiseMode.RECONNECT -> {
                val peer = pinnedPeer ?: return null
                withLocalKey(localPrivateKey) { k -> NoiseHandshake.reconnect(false, k, peer, prologue) }
            }
        } ?: return null
        return UniffiNoiseEngine(h) { peer ->
            if (mode == NoiseMode.PAIRING) {
                // Consume the window first: only the PAIRING that does so pins its peer; any other is refused.
                val consumed = window.paired()
                report()
                if (!consumed) throw PairingRefused("the pairing window closed before this PAIRING's message 3")
                pinnedPeer = peer
            }
        }
    }

    override fun pairingBinding(): ByteArray? = window.bootstrap()?.binding().also { report() }

    override fun handshakeFailed(mode: NoiseMode?, initiator: Boolean) {
        if (mode != NoiseMode.PAIRING) return
        window.handshakeFailed()
        report()
    }

    fun unpair() {
        pinnedPeer = null
    }
}

/**
 * The companion's keyring over a [PairingAttempt] (PAIRING.md section 4; ADR-0007 PROPOSED): a PAIRING uses the scanned
 * payload's gateway key, PSK and PB1 binding; at key confirmation the gateway key used in that handshake is pinned and
 * the payload erased. Later handshakes are RECONNECT. Pins are held in memory (storage: ADR-0005 item 6, open).
 * [localPrivateKey] reads the companion's static private key for one handshake, as for [GatewayNoiseKeyring].
 */
class CompanionNoiseKeyring(
    private val localPrivateKey: () -> ByteArray?,
    val attempt: PairingAttempt,
    /** The gateway's static key from the stored trust, if this companion is already paired. */
    pinnedPeer: ByteArray? = null,
) : NoiseKeyring {
    @Volatile
    var pinnedPeer: ByteArray? = pinnedPeer?.copyOf()
        private set

    /** The gateway key of the PAIRING in progress: pinned at confirmation, whatever the attempt holds by then. */
    @Volatile
    private var pairingWith: ByteArray? = null

    override fun initiatorMode(): NoiseMode = if (pinnedPeer != null) NoiseMode.RECONNECT else NoiseMode.PAIRING

    override fun newHandshake(mode: NoiseMode, initiator: Boolean, prologue: ByteArray): NoiseHandshakeEngine? {
        if (!initiator) return null
        val h = when (mode) {
            NoiseMode.PAIRING -> {
                val b = attempt.bootstrap() ?: return null
                val gateway = b.gatewayStaticPublic
                val psk = b.psk
                try {
                    withLocalKey(localPrivateKey) { k -> NoiseHandshake.pairingInitiator(k, gateway, psk, prologue) }
                        ?.also { pairingWith = gateway }
                } finally {
                    psk.fill(0)
                }
            }
            NoiseMode.RECONNECT -> {
                val peer = pinnedPeer ?: return null
                withLocalKey(localPrivateKey) { k -> NoiseHandshake.reconnect(true, k, peer, prologue) }
            }
        } ?: return null
        return UniffiNoiseEngine(h)
    }

    override fun pairingBinding(): ByteArray? = attempt.bootstrap()?.binding()

    override fun sessionConfirmed(mode: NoiseMode, initiator: Boolean) {
        if (mode != NoiseMode.PAIRING || !initiator) return
        val gateway = pairingWith ?: return
        pinnedPeer = gateway
        pairingWith = null
        attempt.confirmed()
    }

    fun unpair() {
        pinnedPeer = null
    }
}
