package com.example.simcompanion.selfadb.client

import com.example.simcompanion.selfadb.tls.AdbTls
import java.security.MessageDigest
import java.security.cert.X509Certificate

/**
 * The "adb proof" (docs/lab/CALL-AUDIO-2 §3): assurance that the TLS connection on the local Wireless-debugging
 * connect port is the same adbd we paired with on this device, and not something else that took the port.
 *
 * On the device (S7, EV-SELFADB-PROBE-1, SM-A185N / Android 17) adbd was observed to present a **different** leaf
 * certificate on the connect port than on the pairing port (`same as at pairing=false` on every connect). So the proof
 * cannot pin the pairing certificate. Instead it is **trust on first use for the connect port**: on the first
 * successful connect we accept adbd's certificate ([AdbTls.ServerTrust.Any]) and record its public-key hash; on every
 * later connect we pin that recorded hash ([AdbTls.ServerTrust.Pinned]), so the TLS handshake itself refuses a connect
 * port that presents a different key.
 *
 * Honest limits: the connection is localhost / this-device only, and our client certificate is the paired adb key, so
 * only the adbd that holds our paired key answers us with a device banner. The first-connect record is therefore
 * trust-on-first-use on a local port; it defends against a later swap of what listens on that port, not against a
 * process that already raced adbd for the port before we ever connected (the same bound that stock adb has). Pairing
 * must happen first, over the pairing port; this only governs the connect port.
 *
 * Pure policy, no Android types: the Android app supplies [Store] (the connect pin lives beside the adb key in
 * Keystore-wrapped storage) and reads the connect-port leaf certificate from the live `SSLSocket` after the handshake.
 */
class AdbConnectProof(private val store: Store) {

    /** Persisted connect-port pin: SHA-256 of the leaf certificate's SubjectPublicKeyInfo DER. Null before the first
     *  successful connect, and after [forget]. Implementations store it next to the adb private key, never in backup. */
    interface Store {
        fun loadConnectPin(): ByteArray?
        fun saveConnectPin(spkiSha256: ByteArray)
        fun clearConnectPin()
    }

    enum class Outcome {
        /** No pin existed; the observed connect certificate was recorded as the pin (first successful connect). */
        RECORDED,

        /** A pin existed and the observed connect certificate matches it (the normal steady state). */
        CONFIRMED,

        /** A pin existed and the observed certificate does NOT match it. Only reachable if the caller connected with a
         *  trust weaker than [trust] told it to; with [trust] the TLS handshake rejects the mismatch before this. The
         *  caller must drop the connection and require re-pairing. */
        MISMATCH,
    }

    /** The server trust to use for the NEXT connect: the recorded connect pin, or accept-any on the first connect. */
    fun trust(): AdbTls.ServerTrust =
        store.loadConnectPin()?.let { AdbTls.ServerTrust.Pinned(it) } ?: AdbTls.ServerTrust.Any

    /** True once a connect pin has been recorded (the app shows "paired + proven" rather than "first connect"). */
    fun hasPin(): Boolean = store.loadConnectPin() != null

    /**
     * Call exactly once after a successful connect, with the connect-port leaf certificate read from the live socket
     * (`sslSocket.session.peerCertificates.first() as X509Certificate`). Records the pin on the first connect, confirms
     * it on later connects, and reports a mismatch without changing the stored pin. See [Outcome].
     */
    fun recordOrConfirm(connectLeaf: X509Certificate): Outcome {
        val observed = AdbTls.spkiSha256(connectLeaf)
        val pinned = store.loadConnectPin()
        return when {
            pinned == null -> {
                store.saveConnectPin(observed)
                Outcome.RECORDED
            }
            MessageDigest.isEqual(pinned, observed) -> Outcome.CONFIRMED
            else -> Outcome.MISMATCH
        }
    }

    /** Forget the connect pin: on unpair, or before the user re-pairs after a factory reset or an adbd key change. */
    fun forget() = store.clearConnectPin()

    /** A simple in-memory [Store], for tests and for a session that must not persist the pin. */
    class MemoryStore(initial: ByteArray? = null) : Store {
        private var pin: ByteArray? = initial?.copyOf()
        override fun loadConnectPin(): ByteArray? = pin?.copyOf()
        override fun saveConnectPin(spkiSha256: ByteArray) {
            pin = spkiSha256.copyOf()
        }
        override fun clearConnectPin() {
            pin = null
        }
    }
}
