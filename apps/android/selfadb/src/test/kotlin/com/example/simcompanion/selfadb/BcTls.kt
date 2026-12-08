package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.pair.PairingChannel
import com.example.simcompanion.selfadb.pair.PairingSession
import org.bouncycastle.jce.provider.BouncyCastleProvider
import org.bouncycastle.tls.Certificate
import org.bouncycastle.tls.CertificateEntry
import org.bouncycastle.tls.CertificateRequest
import org.bouncycastle.tls.DefaultTlsClient
import org.bouncycastle.tls.DefaultTlsServer
import org.bouncycastle.tls.ProtocolVersion
import org.bouncycastle.tls.SignatureAndHashAlgorithm
import org.bouncycastle.tls.TlsAuthentication
import org.bouncycastle.tls.TlsClientProtocol
import org.bouncycastle.tls.TlsCredentials
import org.bouncycastle.tls.TlsProtocol
import org.bouncycastle.tls.TlsServerCertificate
import org.bouncycastle.tls.TlsServerProtocol
import org.bouncycastle.tls.TlsUtils
import org.bouncycastle.tls.crypto.TlsCryptoParameters
import org.bouncycastle.tls.crypto.impl.jcajce.JcaDefaultTlsCredentialedSigner
import org.bouncycastle.tls.crypto.impl.jcajce.JcaTlsCrypto
import org.bouncycastle.tls.crypto.impl.jcajce.JcaTlsCryptoProvider
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.net.Socket
import java.security.SecureRandom
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.util.Vector

/**
 * Bouncy Castle's low-level TLS 1.3 (test-only), used where a test needs the RFC 8446 exporter: BC JSSE 1.87 exposes
 * exporters only on JDK 25, and the gateway's own pairing uses Android's Conscrypt (SSLSockets.exportKeyingMaterial).
 * Set up as AOSP tls_connection.cpp does: TLS 1.3 only, the server requires a client certificate, every peer
 * certificate is accepted (pairing authenticates through SPAKE2 bound to the exporter, not through certificates).
 */
object BcTls {
    private val jcaCrypto: JcaTlsCrypto = JcaTlsCryptoProvider().setProvider(BouncyCastleProvider()).create(SecureRandom())
    private val RSA_PSS = SignatureAndHashAlgorithm.rsa_pss_rsae_sha256

    // BC allows exporting only inside notifyHandshakeComplete(), so the adb exporter value is taken there. The label
    // is a Java String in BC's API; ISO-8859-1 maps each byte of adb's label (trailing NUL included) to one char.
    private val ADB_LABEL = String(PairingSession.EXPORTED_KEY_LABEL, Charsets.ISO_8859_1)

    private fun tlsCertificate(context: ByteArray, cert: X509Certificate) =
        Certificate(context, arrayOf(CertificateEntry(jcaCrypto.createCertificate(cert.encoded), null)))

    private fun x509(certificate: Certificate): X509Certificate? = certificate.certificateList.firstOrNull()?.let {
        CertificateFactory.getInstance("X.509").generateCertificate(ByteArrayInputStream(it.encoded)) as X509Certificate
    }

    /** Server side of one connection on [socket]; [onClientCert] sees the client's leaf certificate. */
    fun accept(socket: Socket, identity: AdbIdentity, onClientCert: (X509Certificate) -> Unit = {}): BcPairingChannel {
        val protocol = TlsServerProtocol(socket.inputStream, socket.outputStream)
        val server = object : DefaultTlsServer(jcaCrypto) {
            override fun getSupportedVersions(): Array<ProtocolVersion> = ProtocolVersion.TLSv13.only()
            override fun getCredentials(): TlsCredentials = JcaDefaultTlsCredentialedSigner(
                TlsCryptoParameters(context), jcaCrypto, identity.keyPair.private,
                tlsCertificate(TlsUtils.EMPTY_BYTES, identity.certificate), RSA_PSS,
            )
            override fun getCertificateRequest(): CertificateRequest =
                CertificateRequest(TlsUtils.EMPTY_BYTES, TlsUtils.getDefaultSupportedSignatureAlgorithms(context), null, null)
            override fun notifyClientCertificate(clientCertificate: Certificate) {
                val leaf = x509(clientCertificate) ?: throw org.bouncycastle.tls.TlsFatalAlert(org.bouncycastle.tls.AlertDescription.certificate_required)
                onClientCert(leaf)
            }
            var exported: ByteArray? = null
            override fun notifyHandshakeComplete() {
                super.notifyHandshakeComplete()
                exported = context.exportKeyingMaterial(ADB_LABEL, null, PairingSession.EXPORTED_KEY_SIZE)
            }
        }
        protocol.accept(server)
        return BcPairingChannel(protocol, server.exported!!)
    }

    /** Client side on [socket], presenting [identity]'s certificate; [onServerCert] sees the server's leaf. */
    fun connect(socket: Socket, identity: AdbIdentity, onServerCert: (X509Certificate) -> Unit = {}): BcPairingChannel {
        val protocol = TlsClientProtocol(socket.inputStream, socket.outputStream)
        val client = object : DefaultTlsClient(jcaCrypto) {
            override fun getSupportedVersions(): Array<ProtocolVersion> = ProtocolVersion.TLSv13.only()
            override fun getAuthentication(): TlsAuthentication = object : TlsAuthentication {
                override fun notifyServerCertificate(serverCertificate: TlsServerCertificate) {
                    x509(serverCertificate.certificate)?.let(onServerCert)
                }
                override fun getClientCredentials(request: CertificateRequest): TlsCredentials = JcaDefaultTlsCredentialedSigner(
                    TlsCryptoParameters(context), jcaCrypto, identity.keyPair.private,
                    tlsCertificate(request.certificateRequestContext ?: TlsUtils.EMPTY_BYTES, identity.certificate), RSA_PSS,
                )
            }
            var exported: ByteArray? = null
            override fun notifyHandshakeComplete() {
                super.notifyHandshakeComplete()
                exported = context.exportKeyingMaterial(ADB_LABEL, null, PairingSession.EXPORTED_KEY_SIZE)
            }
        }
        protocol.connect(client)
        return BcPairingChannel(protocol, client.exported!!)
    }

}

/** A [PairingChannel] over a Bouncy Castle TLS 1.3 connection; [adbExporterValue] was exported at handshake end. */
class BcPairingChannel(private val protocol: TlsProtocol, private val adbExporterValue: ByteArray) : PairingChannel {
    override fun readFully(length: Int): ByteArray {
        val b = ByteArray(length)
        var off = 0
        while (off < length) {
            val r = protocol.inputStream.read(b, off, length - off)
            if (r < 0) throw EOFException("closed after $off of $length")
            off += r
        }
        return b
    }

    override fun write(bytes: ByteArray) {
        protocol.outputStream.write(bytes)
        protocol.outputStream.flush()
    }

    override fun exportKeyingMaterial(label: ByteArray, length: Int): ByteArray {
        check(label.contentEquals(PairingSession.EXPORTED_KEY_LABEL) && length == adbExporterValue.size) { "only adb's exporter is precomputed" }
        return adbExporterValue.copyOf()
    }

    fun close() = protocol.close()
}
