package com.example.simcompanion.selfadb.client

import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** A byte stream pair, plain TCP or TLS. */
interface AdbTransport : Closeable {
    val input: InputStream
    val output: OutputStream
}

/** Wraps the plain socket in a TLS 1.3 client handshake once adbd asks for it (A_STLS). */
fun interface TlsUpgrade {
    @Throws(IOException::class)
    fun upgrade(plain: AdbTransport): AdbTransport
}

/**
 * adb host-side transport over one connection to adbd's Wireless-debugging connect port (always TLS: adbd answers our
 * CNXN with A_STLS). After [connect] the device banner is known and streams can be opened ([exec]).
 *
 * The gateway uses it to start its own helper as the shell user, on this device only (docs/lab/CALL-AUDIO-2 §3).
 */
class AdbConnection private constructor(
    private val transport: AdbTransport,
    val deviceBanner: String,
    private val maxPayload: Int,
) : Closeable {
    private val nextLocalId = AtomicInteger(1)
    private val streams = ConcurrentHashMap<Int, AdbStream>()
    private val writeLock = Any()
    @Volatile private var closed = false
    @Volatile private var failure: IOException? = null
    private val reader = Thread(::readLoop, "adb-reader").apply { isDaemon = true }

    init {
        reader.start()
    }

    /** Opens `exec:<command>` (raw stdout, no pty) and returns its stream. */
    fun exec(command: String, timeoutMillis: Long = 10_000): AdbStream = open("exec:$command", timeoutMillis)

    /** Opens a service by destination (e.g. "shell:id"); throws when adbd refuses it. */
    fun open(destination: String, timeoutMillis: Long = 10_000): AdbStream {
        failure?.let { throw IOException("adb connection is down", it) }
        val localId = nextLocalId.getAndIncrement()
        val stream = AdbStream(this, localId)
        streams[localId] = stream
        send(AdbMessage(AdbMessage.A_OPEN, localId, 0, (destination + "\u0000").toByteArray(Charsets.UTF_8)))
        if (!stream.awaitOpened(timeoutMillis)) {
            streams.remove(localId)
            throw AdbProtocolException("adbd did not open '$destination'")
        }
        return stream
    }

    internal fun send(message: AdbMessage) {
        if (closed) throw IOException("adb connection closed")
        require(message.payload.size <= maxPayload)
        synchronized(writeLock) { AdbMessage.write(transport.output, message) }
    }

    internal fun maxWrite(): Int = maxPayload

    internal fun forget(localId: Int) {
        streams.remove(localId)
    }

    private fun readLoop() {
        try {
            while (!closed) {
                val m = AdbMessage.read(transport.input, maxPayload)
                val stream = streams[m.arg1]
                when (m.command) {
                    AdbMessage.A_OKAY -> stream?.onOkay(m.arg0)
                    AdbMessage.A_WRTE -> if (stream != null) {
                        stream.onData(m.payload)
                        send(AdbMessage(AdbMessage.A_OKAY, stream.localId, m.arg0))
                    }
                    AdbMessage.A_CLSE -> stream?.onClose()
                    else -> {} // CNXN/AUTH/SYNC mid-session: ignore, as adb does for unsolicited ones
                }
            }
        } catch (e: IOException) {
            if (!closed) failure = e
        } finally {
            streams.values.forEach { it.onClose() }
        }
    }

    val isAlive: Boolean get() = !closed && failure == null

    override fun close() {
        closed = true
        try {
            transport.close()
        } catch (_: IOException) {
        }
        streams.values.forEach { it.onClose() }
    }

    companion object {
        /** What we tell adbd we are. No feature list: we use exec: (raw) streams only. */
        const val HOST_BANNER = "host::features=shell_v2,cmd"

        /**
         * CNXN → A_STLS → TLS → device CNXN. Throws [AdbNotAuthorizedException] when adbd wants the old RSA AUTH
         * (we never do legacy auth; Wireless debugging uses TLS) and [AdbProtocolException] on anything else unexpected.
         */
        @Throws(IOException::class)
        fun connect(plain: AdbTransport, tls: TlsUpgrade): AdbConnection {
            AdbMessage.write(
                plain.output,
                AdbMessage(AdbMessage.A_CNXN, AdbMessage.A_VERSION, AdbMessage.MAX_PAYLOAD, HOST_BANNER.toByteArray(Charsets.UTF_8)),
            )
            val first = AdbMessage.read(plain.input, AdbMessage.MAX_PAYLOAD)
            val transport: AdbTransport
            val cnxn: AdbMessage
            when (first.command) {
                AdbMessage.A_STLS -> {
                    AdbMessage.write(plain.output, AdbMessage(AdbMessage.A_STLS, AdbMessage.A_STLS_VERSION, 0))
                    transport = tls.upgrade(plain)
                    cnxn = try {
                        AdbMessage.read(transport.input, AdbMessage.MAX_PAYLOAD)
                    } catch (e: IOException) {
                        // adbd closes the TLS session when our key is not paired with it.
                        throw AdbNotAuthorizedException("adbd closed the session after TLS (key not paired?): ${e.message}")
                    }
                }
                AdbMessage.A_AUTH -> throw AdbNotAuthorizedException("adbd asked for legacy RSA AUTH, not TLS")
                else -> throw AdbProtocolException("expected STLS, got $first")
            }
            if (cnxn.command != AdbMessage.A_CNXN) {
                transport.close()
                if (cnxn.command == AdbMessage.A_AUTH) throw AdbNotAuthorizedException("adbd asked for AUTH after TLS")
                throw AdbProtocolException("expected CNXN after TLS, got $cnxn")
            }
            val version = cnxn.arg0
            if (version < AdbMessage.A_VERSION_MIN) throw AdbProtocolException("device protocol version 0x${Integer.toHexString(version)}")
            val maxPayload = minOf(cnxn.arg1, AdbMessage.MAX_PAYLOAD).coerceAtLeast(AdbMessage.MAX_PAYLOAD_V1)
            val banner = String(cnxn.payload, Charsets.UTF_8).trimEnd('\u0000')
            return AdbConnection(transport, banner, maxPayload)
        }
    }
}

/** One adb stream (one OPEN). Data arrives in order; [readAll] collects until adbd closes the stream. */
class AdbStream internal constructor(private val connection: AdbConnection, val localId: Int) : Closeable {
    private val opened = java.util.concurrent.CountDownLatch(1)
    private val incoming = LinkedBlockingQueue<ByteArray>()
    private val writeAcks = java.util.concurrent.Semaphore(0)
    @Volatile private var remoteId = 0
    @Volatile var isClosed = false
        private set

    /**
     * True once adbd accepted the stream (its OKAY), even if the stream has already ended: a short command (an `echo`,
     * `pm grant`, a helper that answers FAULT and exits) can open, write and close before the opener looks, and its
     * output must still be read. A refusal is a CLSE without an OKAY.
     */
    internal fun awaitOpened(timeoutMillis: Long): Boolean = opened.await(timeoutMillis, TimeUnit.MILLISECONDS) && remoteId != 0

    internal fun onOkay(remote: Int) {
        if (remoteId == 0) {
            remoteId = remote
            opened.countDown()
        } else {
            writeAcks.release()
        }
    }

    internal fun onData(data: ByteArray) {
        incoming.put(data)
    }

    internal fun onClose() {
        if (isClosed) return
        isClosed = true
        opened.countDown()
        writeAcks.release()
        incoming.put(END)
    }

    /** Next chunk, or null at end of stream / on timeout. */
    fun read(timeoutMillis: Long): ByteArray? {
        val chunk = incoming.poll(timeoutMillis, TimeUnit.MILLISECONDS) ?: return null
        if (chunk === END) {
            incoming.put(END)
            return null
        }
        return chunk
    }

    /** Everything until adbd closes the stream; throws if it stays open longer than [timeoutMillis]. */
    fun readAll(timeoutMillis: Long): ByteArray {
        val out = ByteArrayOutputStream()
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMillis)
        while (true) {
            val left = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime())
            if (left <= 0) throw IOException("stream still open after ${timeoutMillis} ms")
            val chunk = incoming.poll(left, TimeUnit.MILLISECONDS) ?: continue
            if (chunk === END) {
                incoming.put(END)
                return out.toByteArray()
            }
            out.write(chunk)
        }
    }

    /** Writes data, waiting for adbd's OKAY after each message (no delayed_ack). */
    fun write(data: ByteArray, timeoutMillis: Long = 10_000) {
        var off = 0
        while (off < data.size) {
            if (isClosed) throw IOException("stream closed")
            val n = minOf(connection.maxWrite(), data.size - off)
            connection.send(AdbMessage(AdbMessage.A_WRTE, localId, remoteId, data.copyOfRange(off, off + n)))
            if (!writeAcks.tryAcquire(timeoutMillis, TimeUnit.MILLISECONDS) || isClosed) throw IOException("no OKAY for write")
            off += n
        }
    }

    override fun close() {
        if (!isClosed && remoteId != 0) {
            try {
                connection.send(AdbMessage(AdbMessage.A_CLSE, localId, remoteId))
            } catch (_: IOException) {
            }
        }
        onClose()
        connection.forget(localId)
    }

    private companion object {
        val END = ByteArray(0)
    }
}
