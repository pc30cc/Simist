package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.client.AdbConnectProof
import com.example.simcompanion.selfadb.client.AdbNotAuthorizedException
import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.pair.AdbMdns
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PeerInfo
import com.example.simcompanion.selfadb.tls.AdbTls
import java.io.Closeable
import java.io.IOException
import java.security.cert.X509Certificate
import java.security.interfaces.RSAPublicKey

/**
 * The two network steps of the route, behind an interface so [SelfAdbClient]'s decisions are tested without an adbd.
 * Both talk to this phone's own adbd over **loopback** only (CALL-AUDIO-2 §5); the Android implementation is
 * [AndroidSelfAdbTransport] (connections are `AdbConnection`s; tests use a stand-in).
 */
interface SelfAdbTransport<C : Closeable> {
    /** TLS 1.3 to the pairing [port], then the SPAKE2 exchange of the pairing code; throws [PairingException]. */
    fun pair(port: Int, identity: AdbIdentityStore.Identity, code: ByteArray, myInfo: PeerInfo)

    /**
     * TCP, CNXN, STLS, TLS 1.3 with [trust], CNXN on the connect [port]. Throws [AdbNotAuthorizedException] when adbd
     * does not know our key, [ConnectPinMismatchException] when the TLS handshake refused adbd's key under a pin, and
     * [IOException] otherwise.
     */
    fun connect(port: Int, identity: AdbIdentityStore.Identity, trust: AdbTls.ServerTrust): Connected<C>

    class Connected<C>(val connection: C, val serverLeaf: X509Certificate)
}

/** The connect port presented a key other than the one recorded on the first connect (the TLS handshake refused it). */
class ConnectPinMismatchException(cause: Throwable? = null) : IOException("connect port key does not match the pin", cause)

/**
 * Pairs this app with this phone's own adbd and connects to it (CALL-AUDIO-2 §4 components 2–4): finds the service by
 * mDNS ([finder]), keeps the key and the connect pin in [store], and applies the connect-port "adb proof"
 * ([AdbConnectProof]: trust on first use, then a pin). Every outcome is a value the lifecycle can act on; none throws.
 * Blocking: call off the main thread. Nothing here turns a switch on: the user enables Wireless debugging and opens the
 * pairing dialog (ADR-0011 R9).
 */
class SelfAdbClient<C : Closeable>(
    private val store: AdbIdentityStore,
    private val finder: AdbServiceFinder,
    private val transport: SelfAdbTransport<C>,
    /** The name adbd lists under "Paired devices" in Wireless debugging (see [keyLabel]). */
    private val label: String,
    private val pairingSearchMillis: Long = 15_000,
    private val connectSearchMillis: Long = 10_000,
) {
    private val proof = AdbConnectProof(store)

    sealed interface PairResult {
        /** Paired; the stored identity is marked paired and the connect pin cleared. */
        data object Paired : PairResult

        /** Not six digits: refused before anything is sent. */
        data object BadCode : PairResult

        /** No pairing service of this phone was seen: the "Pair device with pairing code" dialog is not open. */
        data object NoPairingService : PairResult

        /** adbd's answer did not decrypt: almost always a mistyped code (the dialog then shows a new one). */
        data object WrongCode : PairResult

        /** Any other failure (TLS, protocol, socket); [failure] when the pairing protocol named one. */
        data class Failed(val failure: PairingFailure?) : PairResult
    }

    sealed interface ConnectResult<out C> {
        /** Connected; [proof] says whether this connect recorded the pin or confirmed it. The caller owns [connection]. */
        class Connected<C>(val connection: C, val proof: AdbConnectProof.Outcome) : ConnectResult<C>

        /** No readable paired identity: setup is needed. */
        data object NotPaired : ConnectResult<Nothing>

        /** No connect service of this phone was seen (Wireless debugging off, no Wi-Fi, or adbd not up yet). */
        data object NoConnectService : ConnectResult<Nothing>

        /** adbd does not accept our key any more (the user removed this pairing in Settings): pair again. */
        data object NotAuthorized : ConnectResult<Nothing>

        /** The connect port's key is not the recorded one: not trusted; the user pairs again. */
        data object ProofMismatch : ConnectResult<Nothing>

        /** A transient failure (socket, TLS, adb protocol): retry later. */
        data object Failed : ConnectResult<Nothing>
    }

    fun pair(code: String): PairResult {
        if (!PAIRING_CODE.matches(code)) return PairResult.BadCode
        val port = finder.findOwnPort(AdbMdns.PAIRING_SERVICE, pairingSearchMillis) ?: return PairResult.NoPairingService
        val identity = store.identityForPairing()
        val info = PeerInfo.rsaPublicKey(AdbPublicKey.line(identity.keyPair.public as RSAPublicKey, label))
        return try {
            transport.pair(port, identity, code.toByteArray(Charsets.US_ASCII), info)
            store.markPaired(identity)
            PairResult.Paired
        } catch (e: PairingException) {
            if (e.failure == PairingFailure.DECRYPT) PairResult.WrongCode else PairResult.Failed(e.failure)
        } catch (e: IOException) {
            PairResult.Failed(null)
        }
    }

    fun connect(): ConnectResult<C> {
        val identity = store.pairedIdentity() ?: return ConnectResult.NotPaired
        val port = finder.findOwnPort(AdbMdns.CONNECT_SERVICE, connectSearchMillis) ?: return ConnectResult.NoConnectService
        val connected = try {
            transport.connect(port, identity, proof.trust())
        } catch (e: AdbNotAuthorizedException) {
            return ConnectResult.NotAuthorized
        } catch (e: ConnectPinMismatchException) {
            return ConnectResult.ProofMismatch
        } catch (e: IOException) {
            return ConnectResult.Failed
        }
        return when (val outcome = proof.recordOrConfirm(connected.serverLeaf)) {
            AdbConnectProof.Outcome.MISMATCH -> {
                runCatching { connected.connection.close() }
                ConnectResult.ProofMismatch
            }
            else -> ConnectResult.Connected(connected.connection, outcome)
        }
    }

    /** Unpair in the app: delete the key, the paired mark and the pin (adbd's own entry is removed by the user). */
    fun forget() = store.forget()

    companion object {
        private val PAIRING_CODE = Regex("[0-9]{6}")
        private val PACKAGE = Regex("[A-Za-z][A-Za-z0-9_]*(\\.[A-Za-z][A-Za-z0-9_]*)+")
        private const val MAX_LABEL = 48

        /**
         * The label adbd shows for our key under "Paired devices": the app's own name, so the user recognises the entry
         * and can remove it. Kept to printable ASCII without spaces at the ends; [fallback] when nothing is left.
         */
        fun keyLabel(appName: CharSequence?, fallback: String = "callaudio"): String {
            val cleaned = appName?.toString().orEmpty().filter { it in ' '..'~' }.trim().take(MAX_LABEL).trim()
            return cleaned.ifEmpty { fallback }
        }

        /**
         * The one shell command the app runs during setup besides the helper (CALL-AUDIO-2 §5): grant itself
         * WRITE_SECURE_SETTINGS, used only to turn Wireless debugging back on after the system turned it off (owner
         * decision 2026-12-08, behind a user switch). The package name is checked so nothing else reaches the shell.
         */
        fun grantWriteSecureSettingsCommand(packageName: String): String {
            require(PACKAGE.matches(packageName)) { "not a package name" }
            return "pm grant $packageName android.permission.WRITE_SECURE_SETTINGS"
        }
    }
}
