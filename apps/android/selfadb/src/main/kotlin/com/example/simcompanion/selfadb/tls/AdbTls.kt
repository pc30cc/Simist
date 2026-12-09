package com.example.simcompanion.selfadb.tls

import java.net.Socket
import java.security.MessageDigest
import java.security.Principal
import java.security.PrivateKey
import java.security.Provider
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLEngine
import javax.net.ssl.X509ExtendedKeyManager
import javax.net.ssl.X509ExtendedTrustManager

/**
 * TLS settings both adb TLS connections need (AOSP tls_connection.cpp): TLS 1.3 only; we always present our adb key's
 * certificate whatever CA names adbd sends (it lists the keys it knows; we have exactly one); and the server's
 * certificate is accepted as adb does — during pairing any certificate (the SPAKE2 exchange, bound to this TLS session
 * by the exporter, is what authenticates), and on the connect port either any (the first connect) or the one recorded
 * on the first successful connect ([ServerTrust.Pinned], the "adb proof" of CALL-AUDIO-2 §3, driven by
 * [com.example.simcompanion.selfadb.client.AdbConnectProof]). The pin is the CONNECT-port certificate, not the pairing
 * one: on the device (S7, EV-SELFADB-PROBE-1) adbd presented a different certificate on the two ports.
 */
object AdbTls {
    const val PROTOCOL = "TLSv1.3"
    private const val ALIAS = "adbkey"

    sealed interface ServerTrust {
        /** Accept any server certificate (pairing; adb's own host also does this on connect). */
        data object Any : ServerTrust

        /** Accept only a server whose certificate's public key has this SHA-256 (SubjectPublicKeyInfo DER): the
         *  connect-port key recorded on the first successful connect (see [AdbConnectProof]). */
        class Pinned(val spkiSha256: ByteArray) : ServerTrust
    }

    fun clientContext(key: PrivateKey, certificate: X509Certificate, trust: ServerTrust, provider: Provider? = null): SSLContext {
        val ctx = if (provider == null) SSLContext.getInstance(PROTOCOL) else SSLContext.getInstance(PROTOCOL, provider)
        ctx.init(arrayOf(SingleKeyManager(key, certificate)), arrayOf(ServerTrustManager(trust)), SecureRandom())
        return ctx
    }

    fun spkiSha256(certificate: X509Certificate): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(certificate.publicKey.encoded)

    /** Presents one key/certificate for every client-auth request, ignoring the server's CA list and key types. */
    class SingleKeyManager(private val key: PrivateKey, private val certificate: X509Certificate) : X509ExtendedKeyManager() {
        override fun getClientAliases(keyType: String?, issuers: Array<out Principal>?) = arrayOf(ALIAS)
        override fun chooseClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, socket: Socket?) = ALIAS
        override fun chooseEngineClientAlias(keyType: Array<out String>?, issuers: Array<out Principal>?, engine: SSLEngine?) = ALIAS
        override fun getServerAliases(keyType: String?, issuers: Array<out Principal>?) = arrayOf(ALIAS)
        override fun chooseServerAlias(keyType: String?, issuers: Array<out Principal>?, socket: Socket?) = ALIAS
        override fun chooseEngineServerAlias(keyType: String?, issuers: Array<out Principal>?, engine: SSLEngine?) = ALIAS
        override fun getCertificateChain(alias: String?) = if (alias == ALIAS) arrayOf(certificate) else null
        override fun getPrivateKey(alias: String?) = if (alias == ALIAS) key else null
    }

    class ServerTrustManager(private val trust: ServerTrust) : X509ExtendedTrustManager() {
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = check(chain)
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = check(chain)

        // A client never judges client certificates.
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) = deny()
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = deny()
        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: SSLEngine?) = deny()
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()

        private fun deny(): Nothing = throw CertificateException("client certificates are not judged here")

        private fun check(chain: Array<out X509Certificate>?) {
            val leaf = chain?.firstOrNull() ?: throw CertificateException("adbd sent no certificate")
            when (trust) {
                ServerTrust.Any -> Unit
                is ServerTrust.Pinned -> if (!MessageDigest.isEqual(spkiSha256(leaf), trust.spkiSha256)) {
                    throw CertificateException("adbd certificate key is not the one recorded on the first connect")
                }
            }
        }
    }
}
