package com.example.simcompanion.selfadb.tls

import com.example.simcompanion.selfadb.pair.PairingChannel
import java.io.EOFException
import javax.net.ssl.SSLSocket

/**
 * A [PairingChannel] over a handshaken JSSE [SSLSocket]. The exporter is injected because JSSE has no portable one:
 * on the gateway it is `android.net.ssl.SSLSockets.exportKeyingMaterial(socket, label, null, length)` (API 29+,
 * Conscrypt). The label reaches it as a String whose chars are the label bytes (ISO-8859-1), so adb's trailing NUL
 * stays one 0x00 byte — that Conscrypt passes it through unchanged is checked on the device (S7).
 */
class SslSocketPairingChannel(
    private val socket: SSLSocket,
    private val exporter: (socket: SSLSocket, label: String, length: Int) -> ByteArray,
) : PairingChannel {
    private val input = socket.inputStream
    private val output = socket.outputStream

    override fun readFully(length: Int): ByteArray {
        val b = ByteArray(length)
        var off = 0
        while (off < length) {
            val r = input.read(b, off, length - off)
            if (r < 0) throw EOFException("pairing connection closed after $off of $length bytes")
            off += r
        }
        return b
    }

    override fun write(bytes: ByteArray) {
        output.write(bytes)
        output.flush()
    }

    override fun exportKeyingMaterial(label: ByteArray, length: Int): ByteArray =
        exporter(socket, String(label, Charsets.ISO_8859_1), length)
}
