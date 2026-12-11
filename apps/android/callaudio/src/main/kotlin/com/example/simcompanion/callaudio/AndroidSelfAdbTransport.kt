package com.example.simcompanion.callaudio

import android.net.ssl.SSLSockets
import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.AdbTransport
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingFailure
import com.example.simcompanion.selfadb.pair.PairingSession
import com.example.simcompanion.selfadb.pair.PeerInfo
import com.example.simcompanion.selfadb.tls.AdbTls
import com.example.simcompanion.selfadb.tls.SslSocketPairingChannel
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLHandshakeException
import javax.net.ssl.SSLSocket

/**
 * [SelfAdbTransport] on Android: plain sockets to **127.0.0.1** only (CALL-AUDIO-2 §5: adb never leaves the device),
 * TLS 1.3 from the platform's Conscrypt with our adb key as the client certificate, and the TLS exporter from
 * `android.net.ssl.SSLSockets` with adb's label byte for byte (its trailing NUL included). The same calls ran on the
 * phone in EV-SELFADB-PROBE-1 (paired in 451 ms, connected in 555 ms after a restart and unlock); this class lifts them
 * out of the debug probe. Verified on a device only (S7): the JVM has no `SSLSockets`.
 */
class AndroidSelfAdbTransport(
    private val connectTimeoutMillis: Int = 5_000,
    private val pairingReadTimeoutMillis: Int = 15_000,
) : SelfAdbTransport<AdbConnection> {

    override fun pair(port: Int, identity: AdbIdentityStore.Identity, code: ByteArray, myInfo: PeerInfo) {
        val ssl = try {
            tls(Socket().apply { connect(InetSocketAddress(LOOPBACK, port), connectTimeoutMillis) }, port, identity, AdbTls.ServerTrust.Any)
                .apply { soTimeout = pairingReadTimeoutMillis }
        } catch (e: IOException) {
            throw PairingException(PairingFailure.TRANSPORT, "pairing TLS failed", e)
        }
        ssl.use {
            val channel = SslSocketPairingChannel(ssl) { s, label, length ->
                SSLSockets.exportKeyingMaterial(s, label, null, length) ?: throw IOException("the TLS exporter returned nothing")
            }
            PairingSession(PairingSession.Role.CLIENT, channel).pair(code, myInfo)
        }
    }

    override fun connect(port: Int, identity: AdbIdentityStore.Identity, trust: AdbTls.ServerTrust): SelfAdbTransport.Connected<AdbConnection> {
        val raw = Socket()
        try {
            raw.connect(InetSocketAddress(LOOPBACK, port), connectTimeoutMillis)
            raw.tcpNoDelay = true
            val leaf = AtomicReference<X509Certificate?>(null)
            val connection = AdbConnection.connect(SocketTransport(raw)) { _ ->
                val ssl = try {
                    tls(raw, port, identity, trust)
                } catch (e: SSLHandshakeException) {
                    if (trust is AdbTls.ServerTrust.Pinned && e.causes().any { it is CertificateException }) {
                        throw ConnectPinMismatchException(e)
                    }
                    throw e
                }
                leaf.set(ssl.session.peerCertificates.first() as X509Certificate)
                SslTransport(ssl)
            }
            return SelfAdbTransport.Connected(connection, leaf.get() ?: throw IOException("no adbd certificate after TLS"))
        } catch (e: IOException) {
            runCatching { raw.close() }
            throw e
        } catch (e: RuntimeException) {
            runCatching { raw.close() }
            throw IOException("connect failed", e)
        }
    }

    private fun tls(raw: Socket, port: Int, identity: AdbIdentityStore.Identity, trust: AdbTls.ServerTrust): SSLSocket {
        val context = AdbTls.clientContext(identity.keyPair.private, identity.certificate, trust)
        val ssl = context.socketFactory.createSocket(raw, LOOPBACK.hostAddress, port, true) as SSLSocket
        ssl.useClientMode = true
        ssl.enabledProtocols = arrayOf(AdbTls.PROTOCOL)
        ssl.startHandshake()
        return ssl
    }

    private fun Throwable.causes(): Sequence<Throwable> = generateSequence(this) { it.cause }.take(8)

    private class SocketTransport(private val socket: Socket) : AdbTransport {
        override val input: InputStream = socket.getInputStream()
        override val output: OutputStream = socket.getOutputStream()
        override fun close() = socket.close()
    }

    private class SslTransport(private val socket: SSLSocket) : AdbTransport {
        override val input: InputStream = socket.inputStream
        override val output: OutputStream = socket.outputStream
        override fun close() = socket.close()
    }

    private companion object {
        val LOOPBACK: InetAddress = InetAddress.getByAddress("localhost", byteArrayOf(127, 0, 0, 1))
    }
}
