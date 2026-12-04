package com.example.simcompanion.gateway.link

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.content.Context
import android.content.pm.PackageManager
import android.os.SystemClock
import com.example.simcompanion.protocol.BoundedUnitQueue
import com.example.simcompanion.protocol.ChannelOffer
import com.example.simcompanion.protocol.ChannelPurpose
import com.example.simcompanion.protocol.L2capOfferBook
import com.example.simcompanion.protocol.OfferOpenResult
import com.example.simcompanion.protocol.ProtocolLimits
import com.example.simcompanion.protocol.StreamDeframer
import com.example.simcompanion.protocol.StreamFraming
import java.io.IOException
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/*
 * The gateway's side of L2CAP CoC channels (ADR-0008 PROPOSED; LINK.md 5.3 and 6). NOT WIRED: nothing in the app
 * creates it yet, and it has never run on a phone (compiled only). It moves bytes: one listener per offer, one accept,
 * LS1 framing. The channel's Noise session is ChannelAuthenticator's (:protocol) over PinnedChannelKeyring
 * (:securesession); the bind check is the offer book's.
 */

/**
 * Opens one insecure LE CoC listener per offer of [offers] (security comes from the channel's Noise session, not from
 * LE pairing or bonding). The listener accepts one connection on a worker thread, with the offer's remaining validity
 * as timeout, and its server socket is closed after that accept, on expiry, on [release] or on [closeAll]: no PSM stays
 * open without an offer. [now] must be the monotonic clock the book was built with.
 */
class L2capChannelListener(
    private val context: Context,
    private val offers: L2capOfferBook,
    private val now: () -> Long = { SystemClock.elapsedRealtime() },
    private val onEvent: (Event) -> Unit,
) {
    sealed interface Event {
        /** A channel connected to [offer]'s listener; run the channel handshake on [channel]. */
        class Accepted(val offer: ChannelOffer, val channel: L2capStreamChannel) : Event

        /** [offer]'s listener closed without a connection (expired, released, failed). */
        class ListenerClosed(val offer: ChannelOffer, val reason: String) : Event
    }

    sealed interface ListenResult {
        /** Send `l2cap_offer` for [offer] on control now. */
        class Offered(val offer: ChannelOffer) : ListenResult
        data class Failed(val reason: String) : ListenResult
    }

    private val listeners = HashMap<String, BluetoothServerSocket>()

    /** Listens for one channel of [purpose] and records the offer; the caller then sends `l2cap_offer`. */
    @SuppressLint("MissingPermission") // BLUETOOTH_CONNECT is checked just below
    fun listen(purpose: ChannelPurpose, validForMs: Int): ListenResult {
        if (context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED) {
            return ListenResult.Failed("BLUETOOTH_CONNECT not granted")
        }
        val adapter = context.getSystemService(BluetoothManager::class.java)?.adapter
            ?: return ListenResult.Failed("no Bluetooth adapter")
        val server = try {
            adapter.listenUsingInsecureL2capChannel()
        } catch (e: IOException) {
            return ListenResult.Failed("listen failed: ${e.javaClass.simpleName}")
        }
        val offer = when (val r = offers.open(purpose.wire, server.psm, validForMs)) {
            is OfferOpenResult.Opened -> r.offer
            is OfferOpenResult.Refused -> {
                closeQuietly(server)
                return ListenResult.Failed("offer refused: ${r.refusal}")
            }
        }
        synchronized(listeners) { listeners[key(offer.offerId)] = server }
        Thread({ acceptOne(offer, server) }, "sc-l2cap-accept").apply { isDaemon = true }.start()
        return ListenResult.Offered(offer)
    }

    /** Closes [offerId]'s listener if it still listens (the offer was released). The book is the caller's. */
    fun release(offerId: ByteArray) {
        synchronized(listeners) { listeners.remove(key(offerId)) }?.let(::closeQuietly)
    }

    /** The control session ended: every listener closes. */
    fun closeAll() {
        val all = synchronized(listeners) { listeners.values.toList().also { listeners.clear() } }
        all.forEach(::closeQuietly)
    }

    private fun acceptOne(offer: ChannelOffer, server: BluetoothServerSocket) {
        val remaining = offer.expiresAt - now()
        val socket = try {
            if (remaining <= 0) throw IOException("expired")
            server.accept(remaining.coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
        } catch (e: IOException) {
            null
        } finally {
            closeQuietly(server) // one accept only, whatever happened
            synchronized(listeners) { listeners.remove(key(offer.offerId)) }
        }
        if (socket == null) {
            offers.expire()
            onEvent(Event.ListenerClosed(offer, if (offer.expiresAt <= now()) "expired" else "closed"))
            return
        }
        onEvent(Event.Accepted(offer, L2capStreamChannel(socket)))
    }

    private fun closeQuietly(s: BluetoothServerSocket) {
        try {
            s.close()
        } catch (_: IOException) {
        }
    }

    private fun key(id: ByteArray) = id.joinToString("") { "%02x".format(it) }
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
    private var onRecord: (ByteArray) -> Unit = {}
    private var onClosed: (String?) -> Unit = {}

    /** Starts reading and writing; call once. */
    fun start(onRecord: (ByteArray) -> Unit, onClosed: (String?) -> Unit) {
        this.onRecord = onRecord
        this.onClosed = onClosed
        Thread(::readLoop, "sc-l2cap-read").apply { isDaemon = true }.start()
        Thread(::writeLoop, "sc-l2cap-write").apply { isDaemon = true }.start()
    }

    /** The channel handshake finished: records up to max_record_bytes from now on (both directions). */
    fun handshakeFinished() = lock.withLock { deframer.handshakeFinished() }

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
                while (!closed && queue.peek() == null) ready.await()
                if (closed) return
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
