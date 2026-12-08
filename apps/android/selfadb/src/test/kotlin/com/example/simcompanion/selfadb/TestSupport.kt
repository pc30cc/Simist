package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.client.AdbTransport
import com.example.simcompanion.selfadb.key.SelfSignedCertificate
import com.example.simcompanion.selfadb.tls.AdbTls
import org.bouncycastle.jsse.provider.BouncyCastleJsseProvider
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.SecureRandom
import java.security.cert.X509Certificate
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLServerSocket
import javax.net.ssl.SSLSocket
import javax.net.ssl.X509ExtendedTrustManager

/** An adb-style identity: RSA-2048 key + the AOSP-shaped self-signed certificate. */
class AdbIdentity(val keyPair: KeyPair, val certificate: X509Certificate) {
    companion object {
        fun generate(): AdbIdentity {
            val g = KeyPairGenerator.getInstance("RSA")
            g.initialize(2048, SecureRandom())
            val kp = g.generateKeyPair()
            return AdbIdentity(kp, SelfSignedCertificate.create(kp))
        }
    }
}

object TestTls {
    /**
     * Bouncy Castle JSSE: TLS 1.3 with RFC 8446 exporters (test-only; the gateway uses Android's Conscrypt). Its crypto
     * comes from the Bouncy Castle provider: over the JDK's providers it offers no RSA-PSS, which TLS 1.3 needs.
     */
    val bcJsse = BouncyCastleJsseProvider(org.bouncycastle.jce.provider.BouncyCastleProvider())

    /** Server side as adbd sets it up: TLS 1.3 only, client certificate required, any client certificate accepted. */
    fun serverContext(identity: AdbIdentity, provider: java.security.Provider?, onClientCert: (X509Certificate) -> Unit = {}): SSLContext {
        val ctx = if (provider == null) SSLContext.getInstance(AdbTls.PROTOCOL) else SSLContext.getInstance(AdbTls.PROTOCOL, provider)
        ctx.init(
            arrayOf(AdbTls.SingleKeyManager(identity.keyPair.private, identity.certificate)),
            arrayOf(AcceptAnyClient(onClientCert)),
            SecureRandom(),
        )
        return ctx
    }

    fun serverSocket(ctx: SSLContext): SSLServerSocket {
        val ss = ctx.serverSocketFactory.createServerSocket(0, 4, java.net.InetAddress.getLoopbackAddress()) as SSLServerSocket
        ss.needClientAuth = true
        ss.enabledProtocols = arrayOf(AdbTls.PROTOCOL)
        return ss
    }

    class AcceptAnyClient(private val onClientCert: (X509Certificate) -> Unit) : X509ExtendedTrustManager() {
        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String?) = onClientCert(chain[0])
        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String?, socket: Socket?) = onClientCert(chain[0])
        override fun checkClientTrusted(chain: Array<out X509Certificate>, authType: String?, engine: javax.net.ssl.SSLEngine?) = onClientCert(chain[0])
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) = throw java.security.cert.CertificateException()
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, socket: Socket?) = throw java.security.cert.CertificateException()
        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?, engine: javax.net.ssl.SSLEngine?) = throw java.security.cert.CertificateException()
        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }
}

class SocketTransport(val socket: Socket) : AdbTransport {
    override val input: InputStream = socket.inputStream
    override val output: OutputStream = socket.outputStream
    override fun close() = socket.close()
}

fun hex(s: String): ByteArray = ByteArray(s.length / 2) { s.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
fun ByteArray.toHex(): String = joinToString("") { "%02x".format(it) }
