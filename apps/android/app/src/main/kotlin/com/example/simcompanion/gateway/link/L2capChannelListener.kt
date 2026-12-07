package com.example.simcompanion.gateway.link

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import com.example.simcompanion.protocol.BoundedUnitQueue
import com.example.simcompanion.protocol.ChannelStream
import com.example.simcompanion.protocol.L2capServer
import com.example.simcompanion.protocol.L2capServerPort
import com.example.simcompanion.protocol.ProtocolLimits
import com.example.simcompanion.protocol.StreamDeframer
import com.example.simcompanion.protocol.StreamFraming
import java.io.IOException
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/*
 * The gateway's side of L2CAP CoC channels (ADR-0008 PROPOSED; LINK.md 5.3 and 6): the platform ports of
 * L2capGatewayChannels (:protocol), which owns offers, the channel handshake, the bind check and every decision.
 * This file only moves bytes: one listener per offer, one accept, LS1 framing. Every callback is posted to the link
 * Handler, the managers' serialized context. Wired by GatewayLinkSession (WS-W); never run on a phone yet.
 *
 * Records reach the manager posted, so the LS1 limit switch at the end of the channel handshake happens on the link
 * thread, not inside the reader's feed. That is exact enough here: the gateway is the KK responder and finishes its
 * handshake in the same Handler task that queues message 2, before the companion can answer it, and the companion's
 * first record (the bind, < 256 bytes) is within the handshake limit anyway.
 */

/**
 * Opens insecure LE CoC listeners (security comes from the channel's Noise session, not from LE pairing or bonding)
 * after a BLUETOOTH_CONNECT check. The manager closes each when its offer is used, expires, is released or the control
 * session ends: no PSM stays open without an offer.
 */
class AndroidL2capServers(private val context: Context, private val handler: Handler) : L2capServerPort {
    @SuppressLint("MissingPermission") // BLUETOOTH_CONNECT is checked just below
    override fun listen(): L2capServerPort.Listen {
        if (context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            return L2capServerPort.Listen.Failed("BLUETOOTH_CONNECT not granted")
        }
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
            ?: return L2capServerPort.Listen.Failed("no Bluetooth adapter")
        val server = try {
            adapter.listenUsingInsecureL2capChannel()
        } catch (e: IOException) {
            return L2capServerPort.Listen.Failed("listen failed: ${e.javaClass.simpleName}")
        }
        return L2capServerPort.Listen.Listening(AndroidL2capServer(server, handler))
    }
}

/** One listener: [acceptOne] blocks a worker thread for at most the timeout; the server socket closes after it. */
private class AndroidL2capServer(private val socket: BluetoothServerSocket, private val handler: Handler) : L2capServer {
    override val psm: Int = socket.psm

    /** Set on the link thread by [close]; read there by the posted result, so a closed listener reports nothing. */
    private var closedByOwner = false

    override fun acceptOne(timeoutMs: Long, onAccepted: (ChannelStream) -> Unit, onFailed: (String) -> Unit) {
        Thread({
            val result: Any = try {
                if (timeoutMs <= 0) throw IOException("expired")
                socket.accept(timeoutMs.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
            } catch (e: IOException) {
                "accept ended: ${e.javaClass.simpleName}"
            } finally {
                closeQuietly() // one accept only, whatever happened
            }
            handler.post {
                when {
                    result is BluetoothSocket && closedByOwner -> closeQuietly(result)
                    result is BluetoothSocket -> onAccepted(HandlerChannelStream(L2capStreamChannel(result), handler))
                    !closedByOwner -> onFailed(result.toString())
                }
            }
        }, "sc-l2cap-accept").apply { isDaemon = true }.start()
    }

    override fun close() {
        closedByOwner = true
        closeQuietly()
    }

    private fun closeQuietly() {
        try {
            socket.close()
        } catch (_: IOException) {
        }
    }

    private fun closeQuietly(s: BluetoothSocket) {
        try {
            s.close()
        } catch (_: IOException) {
        }
    }
}

/**
 * [L2capStreamChannel] as the manager's [ChannelStream]: records and the end are posted to [handler], in order; after
 * a local [close] nothing more is delivered.
 */
class HandlerChannelStream(private val channel: L2capStreamChannel, private val handler: Handler) : ChannelStream {
    private var closedLocally = false // link thread only

    override fun start(onRecord: (ByteArray) -> Unit, onClosed: (String?) -> Unit) {
        channel.start(
            { r -> handler.post { if (!closedLocally) onRecord(r) } },
            { why ->
                handler.post {
                    if (!closedLocally) {
                        closedLocally = true
                        onClosed(why)
                    }
                }
            },
        )
    }

    override fun handshakeFinished() = channel.handshakeFinished()

    override fun send(record: ByteArray): Boolean = channel.send(record)

    override fun close() {
        closedLocally = true
        channel.close()
    }

    override fun describe(): String = channel.describe()

    override val pendingSends: Int get() = channel.pendingSends
}

/**
 * One accepted channel's streams with LS1: a reader thread feeds [StreamDeframer] and hands each record to
 * [onRecord]; a writer thread drains a bounded queue of frames (a full queue closes the channel instead of buffering
 * without limit). [onClosed] is called once, with null for a clean end of the stream.
 */
class L2capStreamChannel internal constructor(
    private val socket: BluetoothSocket,
    maxFrames: Int = 8,
    maxBytes: Int = 2 * (4 + ProtocolLimits.MAX_RECORD_BYTES),
) {
    private val deframer = StreamDeframer()
    private val lock = ReentrantLock()
    private val ready = lock.newCondition()
    private val queue = BoundedUnitQueue(maxFrames, maxBytes)
    private var closed = false
    /** The writer thread holds a frame it took from [queue] and has not finished writing (under [lock]). */
    private var writing = false
    private var onRecord: (ByteArray) -> Unit = {}
    private var onClosed: (String?) -> Unit = {}

    /** Starts reading and writing; call once. */
    fun start(onRecord: (ByteArray) -> Unit, onClosed: (String?) -> Unit) {
        this.onRecord = onRecord
        this.onClosed = onClosed
        Thread(::readLoop, "sc-l2cap-read").apply { isDaemon = true }.start()
        Thread(::writeLoop, "sc-l2cap-write").apply { isDaemon = true }.start()
    }

    /** The LE CoC packet sizes the stack reports (diagnostics; null when it does not). */
    fun describe(): String = try {
        "le_coc_tx_mtu=${socket.maxTransmitPacketSize} le_coc_rx_mtu=${socket.maxReceivePacketSize}"
    } catch (e: RuntimeException) {
        "le_coc_mtu=unknown"
    }

    /** The channel handshake finished: records up to max_record_bytes from now on (both directions). */
    fun handshakeFinished() = lock.withLock { deframer.handshakeFinished() }

    /** Frames queued plus the one the writer thread is writing (FRAMING.md 7.7); any thread. */
    val pendingSends: Int get() = lock.withLock { queue.size + if (writing) 1 else 0 }

    /** Queues one record as an LS1 frame; false (and the channel closes) when it is refused or the queue is full. */
    fun send(record: ByteArray): Boolean {
        val failure = lock.withLock {
            if (closed) return false
            try {
                queue.offer(StreamFraming.encode(record, deframer.limit))
                ready.signalAll()
                null
            } catch (e: IllegalArgumentException) {
                "send refused: ${e.message}"
            } catch (e: IllegalStateException) {
                "send refused: ${e.message}"
            }
        }
        if (failure != null) close(failure)
        return failure == null
    }

    /** Closes the channel; [onClosed] runs once with [reason] if nothing closed it before. */
    fun close(reason: String? = "closed locally") {
        lock.withLock {
            if (closed) return
            closed = true
            deframer.close()
            queue.clear()
            ready.signalAll()
        }
        try {
            socket.close()
        } catch (_: IOException) {
        }
        onClosed(reason)
    }

    private fun readLoop() {
        val buf = ByteArray(4096)
        val input = try {
            socket.inputStream
        } catch (e: IOException) {
            return close("no input stream")
        }
        while (true) {
            val n = try {
                input.read(buf)
            } catch (e: IOException) {
                return close("read failed: ${e.javaClass.simpleName}")
            }
            // Records are handed over from inside feed (the lock is reentrant), so a handshake that finishes in
            // onRecord switches the limit before the next header of the same read is parsed (FRAMING.md 5.3).
            val error = lock.withLock {
                if (closed) return
                if (n < 0) deframer.end() else deframer.feed(buf, 0, n) { onRecord(it) }
            }
            if (error != null) return close("LS1 $error")
            if (n < 0) return close(null)
        }
    }

    private fun writeLoop() {
        val out = try {
            socket.outputStream
        } catch (e: IOException) {
            return close("no output stream")
        }
        while (true) {
            val frame = lock.withLock {
                writing = false
                while (!closed && queue.peek() == null) ready.await()
                if (closed) return
                writing = true
                queue.poll()!!
            }
            try {
                out.write(frame) // blocking: returns when the whole frame is written
                out.flush()
            } catch (e: IOException) {
                return close("write failed: ${e.javaClass.simpleName}")
            }
        }
    }
}
