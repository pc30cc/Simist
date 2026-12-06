package com.example.simcompanion.gateway.pairing

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.example.simcompanion.protocol.PairingAction
import com.example.simcompanion.protocol.PairingConstants
import com.example.simcompanion.protocol.PairingEvent
import com.example.simcompanion.protocol.PairingFlow
import com.example.simcompanion.protocol.PairingState
import com.example.simcompanion.protocol.PairingWindow
import com.example.simcompanion.protocol.TrustRecord
import com.example.simcompanion.protocol.TrustStore
import com.example.simcompanion.securesession.GatewayNoiseKeyring
import com.example.simcompanion.securesession.generateStaticKeypair
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.security.SecureRandom

/**
 * The gateway's pairing (ADR-0007 rev 2; spec §11): its static key and the paired companion's key in the stored
 * trust ([TrustStore] sealed by [KeystoreSealer] in no-backup storage), the [PairingFlow] states, the [PairingWindow]
 * whose QR text the screen shows, and the [GatewayNoiseKeyring] the LK1 session authenticates with.
 *
 * Pairing needs no tap after the scan: the companion is stored when its PAIRING session finished key confirmation
 * (READY), and only then. No person compares a code and no switch confirms one (owner, 2026-12-04).
 *
 * Every flow event runs on the main thread. The keyring is called from the link thread; its window and pin are
 * thread-safe. Logs states and the handshake check only: never key material or the QR text.
 *
 * Key lifetime (DECISIONS D19 item 4): this object keeps only public keys. The gateway's static private key is read
 * from the sealed store for each handshake and zeroed once the handshake object is built ([TrustStore.localPrivateKey]),
 * and for each change of the stored pairing ([TrustStore.updatePeer]). If the stored trust can no longer be read while
 * the app runs, handshakes are refused (fail closed) instead of going on with a key held in memory.
 */
class GatewayPairing(
    context: Context,
    private val log: (String) -> Unit,
    /**
     * Remove what a pairing left outside the trust record (the command layer's epoch data, the SMS observer's cursor;
     * CommandHost.forgetPairing, PRIVACY_DATA_MAP RG3/RG18): at Unpair once the peer is forgotten, and at a start that
     * finds no paired companion (never paired, unpaired, or a record found unreadable: REPAIR_REQUIRED). Main thread.
     */
    private val forgetPairingData: () -> Unit,
    /**
     * Unpair while PAIRED ([PairingAction.SEND_REVOKE]; ADR-0007 decision 10 amendment, PROPOSED): send Revoke in the
     * running session before [closeSession] ends it. The link sends it only in READY or DEGRADED of an authenticated
     * session of this pairing (LinkDriver.sendRevokeIfOpen); it must be queued on the link thread ahead of
     * [closeSession]'s close, so that Revoke goes out before Close(SHUTDOWN). Host test: LinkTestControllerRevokeTest.
     */
    private val sendRevoke: () -> Unit,
    /** Close the current link session (the companion is disconnected; a forgotten peer is refused afterwards). */
    private val closeSession: () -> Unit,
) {
    data class Ui(
        val state: PairingState = PairingState.UNPAIRED,
        /** The QR text while the window is open; shown as a QR code only, never logged. */
        val qrText: String? = null,
        /** `SystemClock.elapsedRealtime()` at which the window ends. */
        val deadline: Long? = null,
        /** An iPhone used the QR (the window is consumed): the QR is gone and the session is finishing its check. */
        val verifying: Boolean = false,
        /** Where the Keystore wrapping key lives (diagnostics). */
        val keyStorage: String? = null,
    )

    private val main = Handler(Looper.getMainLooper())
    private val sealer = KeystoreSealer()
    private val store = TrustStore(FileBlobStore(context.noBackupFilesDir, TRUST_FILE), sealer, TrustRecord.Role.GATEWAY)
    private val rng = SecureRandom()
    private val flow: PairingFlow

    /** This gateway's static public key (the QR names it); the private key stays in [store]. */
    private val localPublic: ByteArray

    /** Whether the stored trust holds a paired companion. */
    private var peerStored: Boolean
    private val _ui = MutableStateFlow(Ui())
    val ui: StateFlow<Ui> = _ui.asStateFlow()

    val keyring: GatewayNoiseKeyring

    init {
        var initial = PairingState.UNPAIRED
        val record = when (val loaded = store.load()) {
            is TrustStore.Loaded.Ok -> loaded.record.also { if (it.peerPublic != null) initial = PairingState.PAIRED }
            TrustStore.Loaded.Absent -> newRecord("no stored trust: new gateway key")
            is TrustStore.Loaded.Unreadable -> {
                initial = PairingState.REPAIR_REQUIRED // the flow's TrustUnreadable: clear and start over
                store.clear()
                newRecord("stored trust unreadable (${loaded.reason}): cleared, new gateway key, pairing required")
            }
        }
        localPublic = record.localPublic
        val peerPublic = record.peerPublic
        peerStored = peerPublic != null
        record.erase()
        // No paired companion: nothing of an earlier pairing stays outside the record. A record found unreadable never
        // runs Unpair's step, and an Unpair whose step was cut short by the process ending is completed here (RG3).
        if (peerPublic == null) {
            runCatching { forgetPairingData() }.onFailure { log("pairing: cleanup at start failed: ${it.javaClass.simpleName}") }
        }
        flow = PairingFlow(initial)
        val window = PairingWindow(localPublic, { SystemClock.elapsedRealtime() }, { n -> ByteArray(n).also(rng::nextBytes) })
        keyring = GatewayNoiseKeyring(::readLocalPrivate, window, peerPublic, ::onWindowChange)
        val level = sealer.securityLevel()
        log("pairing state ${flow.state}; trust sealed by a Keystore key ($level)")
        _ui.value = Ui(state = flow.state, keyStorage = level)
    }

    /** For one handshake, on the link thread: the private key from the sealed store, or null (handshake refused). */
    private fun readLocalPrivate(): ByteArray? =
        store.localPrivateKey(localPublic) ?: null.also { log("pairing: the stored gateway key could not be read: handshake refused") }

    /** The record is erased by the caller once its public parts are taken. */
    private fun newRecord(why: String): TrustRecord {
        val kp = generateStaticKeypair()
        return TrustRecord(TrustRecord.Role.GATEWAY, kp.privateKey, kp.publicKey).also {
            kp.privateKey.fill(0)
            store.save(it)
            log("pairing: $why")
        }
    }

    /**
     * The user asked to pair: open a window and show its QR. [onOpened] runs once the window is open, on the main thread,
     * and not when the flow refuses Begin (no window opens then): the gateway's UI ends the link's idle pause there
     * (MainActivity.beginPairing, LinkTestController.resumeDiscoveryNow). Host tests: GatewayPairingBeginTest,
     * MainActivityPairTest; mutations KB41-KB43.
     */
    fun begin(onOpened: () -> Unit = {}) = onMain {
        if (apply(PairingEvent.Begin) == null) return@onMain
        graced = false
        val b = keyring.openWindow()
        val deadline = SystemClock.elapsedRealtime() + PairingConstants.WINDOW_MS
        publish(qrText = b.encode(), deadline = deadline, verifying = false)
        main.postDelayed(windowTimeout, PairingConstants.WINDOW_MS + 50)
        onOpened()
    }

    fun cancel() = onMain { apply(PairingEvent.Cancel) }

    fun unpair() = onMain { apply(PairingEvent.Unpair) }

    /**
     * The LK1 session of a PAIRING reached READY: the companion proved the QR's PSK and its static key, and both sides
     * opened each other's first transport record. The pairing is committed now ([PairingAction.PERSIST_PEER]).
     * [check] is the handshake check (PAIRING.md section 6), already logged by the link: not used here.
     */
    @Suppress("UNUSED_PARAMETER")
    fun onKeyConfirmed(check: String) = onMain { apply(PairingEvent.KeyConfirmed) }

    private var graced = false

    /** At the window's end: expire the attempt, unless a PAIRING consumed it just now and is still negotiating. */
    private val windowTimeout: Runnable = object : Runnable {
        override fun run() {
            if (flow.state != PairingState.PENDING_LOCAL_CONSENT) return
            if (keyring.window.state == PairingWindow.State.CONSUMED && !graced) {
                graced = true
                main.postDelayed(this, CONSUMED_GRACE_MS)
                return
            }
            apply(PairingEvent.AttemptExpired)
        }
    }

    private fun onWindowChange(s: PairingWindow.State) {
        log("pairing window $s")
        if (s == PairingWindow.State.CONSUMED) {
            // The QR is used up: hide it at once and show that the check is running.
            onMain { if (flow.state == PairingState.PENDING_LOCAL_CONSENT) publish(qrText = null, verifying = true) }
        }
        if (s == PairingWindow.State.TOO_MANY_FAILURES || s == PairingWindow.State.EXPIRED) {
            onMain { if (flow.state == PairingState.PENDING_LOCAL_CONSENT) apply(PairingEvent.AttemptExpired) }
        }
    }

    private fun apply(e: PairingEvent): PairingFlow.Transition? {
        val t = flow.on(e) ?: return null.also { log("pairing: ${e.javaClass.simpleName} ignored in ${flow.state}") }
        for (a in t.actions) when (a) {
            PairingAction.SEND_REVOKE -> sendRevoke() // queued before CLOSE_SESSION's close; the session keys do not need the pin
            PairingAction.ERASE_ATTEMPT -> keyring.window.cancel()
            PairingAction.FORGET_PEER -> {
                keyring.unpair()
                if (peerStored) storePeer(null)
                forgetPairingData()
            }
            PairingAction.CLOSE_SESSION -> closeSession()
            PairingAction.PERSIST_PEER -> {
                val peer = keyring.pinnedPeer
                if (peer == null) {
                    log("pairing: no pinned companion to store")
                } else {
                    storePeer(peer)
                }
            }
            PairingAction.CLEAR_TRUST -> store.clear()
        }
        // A pin from a PAIRING that did not reach key confirmation never outlives the attempt (the keyring pins at
        // message 3, before the companion has opened a record of this gateway).
        val attemptOver = t.to != PairingState.PENDING_LOCAL_CONSENT && t.to != PairingState.PAIRED
        if (attemptOver && !peerStored && keyring.pinnedPeer != null) {
            keyring.unpair()
            closeSession()
        }
        if (t.to != PairingState.PENDING_LOCAL_CONSENT) main.removeCallbacks(windowTimeout)
        log("pairing ${t.from} -> ${t.to}${if (t.actions.isEmpty()) "" else " (${t.actions.joinToString()})"}")
        val pending = t.to == PairingState.PENDING_LOCAL_CONSENT
        _ui.value = _ui.value.copy(
            state = t.to,
            qrText = if (pending) _ui.value.qrText else null,
            deadline = if (pending) _ui.value.deadline else null,
            verifying = pending && _ui.value.verifying,
        )
        return t
    }

    /** Stores the paired companion's key, or forgets it ([peer] null); the private key is read only for this call. */
    private fun storePeer(peer: ByteArray?) {
        if (store.updatePeer(localPublic, peer)) {
            peerStored = peer != null
        } else {
            log("pairing: the stored trust could not be read: the pairing change was not stored")
        }
    }

    private fun publish(
        qrText: String? = _ui.value.qrText,
        deadline: Long? = _ui.value.deadline,
        verifying: Boolean = _ui.value.verifying,
    ) {
        _ui.value = _ui.value.copy(state = flow.state, qrText = qrText, deadline = deadline, verifying = verifying)
    }

    companion object {
        private const val TRUST_FILE = "trust-v1.bin"

        /** How long a window consumed at its very end may wait for its session's READY. */
        private const val CONSUMED_GRACE_MS = 15_000L

        fun hasStoredTrust(context: Context) = java.io.File(context.noBackupFilesDir, TRUST_FILE).isFile
    }

    private inline fun onMain(crossinline f: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) f() else main.post { f() }
    }
}
