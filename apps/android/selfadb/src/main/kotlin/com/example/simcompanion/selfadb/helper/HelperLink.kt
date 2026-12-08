package com.example.simcompanion.selfadb.helper

import com.example.simcompanion.selfadb.client.AdbStream
import java.io.Closeable
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean

/** A byte stream in chunks: an adb `exec:` stream in the app, anything in the tests. */
interface HelperChannel : Closeable {
    /** The next chunk, or null at end of stream; may wait up to [timeoutMillis] and then return an empty array. */
    fun read(timeoutMillis: Long): ByteArray?
    fun write(bytes: ByteArray)
}

/** [HelperChannel] over an [AdbStream]. */
class AdbStreamChannel(private val stream: AdbStream) : HelperChannel {
    override fun read(timeoutMillis: Long): ByteArray? = stream.read(timeoutMillis) ?: if (stream.isClosed) null else EMPTY
    override fun write(bytes: ByteArray) = stream.write(bytes)
    override fun close() = stream.close()

    private companion object {
        val EMPTY = ByteArray(0)
    }
}

/**
 * The app side of the product helper (WS-SELFADB S3): checks the helper's HELLO, then runs a reader thread that hands
 * frames to [Listener] until the stream ends. [start]/[stop]/[sendUplink]/[ping] write frames; [close] says BYE and
 * closes the stream (the helper then exits on end of input).
 *
 * The HELLO check is the app's proof that what answered is our helper running as the shell uid, at our protocol
 * version: anything else — a different first frame, a wrong magic, another uid — and the link is refused.
 */
class HelperLink private constructor(
    private val channel: HelperChannel,
    val hello: HelperMessage.Hello,
    private val decoder: HelperWire.Decoder,
    private val leftover: List<HelperMessage>,
) : Closeable {
    interface Listener {
        fun onStarted(started: HelperMessage.Started) {}
        fun onDownlink(pcm: ShortArray) {}
        fun onStopped(stopped: HelperMessage.Stopped) {}
        fun onPong(nonce: Int) {}

        /** The link ended: [fault] when the helper reported one, [error] on a protocol or I/O failure, both null on a clean end. */
        fun onClosed(fault: FaultCode?, error: IOException?) {}
    }

    private val closed = AtomicBoolean(false)
    private val writeLock = Any()
    private var reader: Thread? = null

    /** Starts the reader thread; frames go to [listener] on that thread. Call once. */
    fun listen(listener: Listener, threadName: String = "callaudio-link") {
        check(reader == null) { "already listening" }
        reader = Thread({ readLoop(listener) }, threadName).apply { isDaemon = true; start() }
    }

    private fun readLoop(listener: Listener) {
        var fault: FaultCode? = null
        var error: IOException? = null
        try {
            for (m in leftover) fault = deliver(m, listener) ?: fault
            while (fault == null && !closed.get()) {
                val chunk = channel.read(POLL_MILLIS) ?: break
                if (chunk.isEmpty()) continue
                for (m in decoder.feed(chunk)) {
                    fault = deliver(m, listener)
                    if (fault != null) break
                }
            }
        } catch (e: IOException) {
            if (!closed.get()) error = e
        } finally {
            closeQuietly()
            listener.onClosed(fault, error)
        }
    }

    /** Delivers one helper frame; returns a fault code when the helper reported one (the link then ends). */
    private fun deliver(m: HelperMessage, listener: Listener): FaultCode? {
        when (m) {
            is HelperMessage.Started -> listener.onStarted(m)
            is HelperMessage.Down -> listener.onDownlink(m.pcm)
            is HelperMessage.Stopped -> listener.onStopped(m)
            is HelperMessage.Pong -> listener.onPong(m.nonce)
            is HelperMessage.Fault -> return m.code
            else -> throw HelperProtocolException("helper sent an app-to-helper frame type ${m.type}")
        }
        return null
    }

    fun start(request: HelperMessage.Start) = send(request)
    fun stop() = send(HelperMessage.Stop)
    fun ping(nonce: Int) = send(HelperMessage.Ping(nonce))

    fun sendUplink(pcm: ShortArray, n: Int = pcm.size) {
        if (n <= 0) return
        send(HelperMessage.Up(if (n == pcm.size) pcm else pcm.copyOf(n)))
    }

    private fun send(m: HelperMessage) {
        if (closed.get()) throw IOException("helper link closed")
        synchronized(writeLock) { channel.write(HelperWire.encode(m)) }
    }

    val isOpen: Boolean get() = !closed.get()

    override fun close() {
        if (closed.get()) return
        runCatching { synchronized(writeLock) { channel.write(HelperWire.encode(HelperMessage.Bye)) } }
        closeQuietly()
    }

    private fun closeQuietly() {
        if (closed.compareAndSet(false, true)) runCatching { channel.close() }
    }

    companion object {
        const val POLL_MILLIS = 500L
        const val HELLO_TIMEOUT_MILLIS = 15_000L

        /**
         * Waits for the helper's HELLO on [channel] and checks it. Throws [HelperRefusedException] when the helper
         * reports a fault before HELLO (e.g. this Android version is unsupported) and [HelperProtocolException] for
         * anything that is not our helper. Closes [channel] on any failure.
         */
        @Throws(IOException::class)
        fun open(channel: HelperChannel, timeoutMillis: Long = HELLO_TIMEOUT_MILLIS, nowMillis: () -> Long = System::currentTimeMillis): HelperLink {
            val decoder = HelperWire.Decoder()
            val deadline = nowMillis() + timeoutMillis
            try {
                while (true) {
                    val left = deadline - nowMillis()
                    if (left <= 0) throw IOException("no HELLO from the helper in $timeoutMillis ms")
                    val chunk = channel.read(minOf(left, POLL_MILLIS)) ?: throw IOException("helper stream ended before HELLO")
                    if (chunk.isEmpty()) continue
                    val msgs = decoder.feed(chunk)
                    if (msgs.isEmpty()) continue
                    val first = msgs.first()
                    if (first is HelperMessage.Fault) throw HelperRefusedException(first.code)
                    if (first !is HelperMessage.Hello) throw HelperProtocolException("first helper frame is type ${first.type}, not HELLO")
                    if (first.version != HelperWire.PROTOCOL_VERSION) throw HelperProtocolException("helper protocol ${first.version}")
                    if (first.uid != HelperWire.SHELL_UID) throw HelperProtocolException("helper uid ${first.uid} is not shell")
                    return HelperLink(channel, first, decoder, msgs.drop(1))
                }
            } catch (e: IOException) {
                runCatching { channel.close() }
                throw e
            }
        }
    }
}

/** The helper started but reported that it cannot serve (its [code]); the phone or setup is not supported. */
class HelperRefusedException(val code: FaultCode) : IOException("helper fault $code")
