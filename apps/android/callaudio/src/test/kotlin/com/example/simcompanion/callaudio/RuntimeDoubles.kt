package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.ErrorKind
import com.example.simcompanion.selfadb.helper.HelperChannel
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.HelperWire
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.Opened
import java.io.Closeable
import java.io.IOException
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executor
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** A [CallAudioRuntime.Loop] in virtual time: nothing runs until the test says so. Posts may come from any thread. */
class ManualLoop : CallAudioRuntime.Loop {
    private class Timed(val at: Long, val seq: Long, val task: () -> Unit)

    private val lock = Any()
    private val now = ArrayDeque<() -> Unit>()
    private val timed = mutableListOf<Timed>()
    private var seq = 0L
    var time = 0L
        private set

    override fun post(task: () -> Unit) = synchronized(lock) { now.addLast(task) }

    override fun postDelayed(delayMillis: Long, task: () -> Unit) = synchronized(lock) { timed += Timed(time + delayMillis, seq++, task) }

    val pending: Int get() = synchronized(lock) { now.size }

    /** Runs the posted tasks (and those they post) until none is left; timers wait for [advance]. */
    fun runAll(): Int {
        var n = 0
        while (true) {
            val t = synchronized(lock) { now.removeFirstOrNull() } ?: return n
            t()
            n++
        }
    }

    /** Moves the clock on, running each timer that falls due (in order) as a posted task. */
    fun advance(millis: Long) {
        val end = time + millis
        while (true) {
            val next = synchronized(lock) { timed.filter { it.at <= end }.minWithOrNull(compareBy({ it.at }, { it.seq })) } ?: break
            synchronized(lock) { timed.remove(next) }
            time = next.at
            next.task()
            runAll()
        }
        time = end
    }
}

/** Runs the worker's jobs only when the test says so. */
class QueueExecutor : Executor {
    private val jobs = LinkedBlockingQueue<Runnable>()
    override fun execute(command: Runnable) {
        jobs += command
    }

    val pending: Int get() = jobs.size

    fun runAll(): Int {
        var n = 0
        while (true) {
            val j = jobs.poll() ?: return n
            j.run()
            n++
        }
    }
}

/**
 * The helper's side of a [HelperLink], in memory: the HELLO is ready to read, the frames the app writes are decoded
 * into [sent], [push] plays a helper frame, and [hangUp] ends the stream as a dying helper or adb connection would.
 */
class FakeHelperChannel(hello: HelperMessage.Hello = HELLO) : HelperChannel {
    private val incoming = LinkedBlockingQueue<ByteArray>()
    private val decoder = HelperWire.Decoder()
    val sent = CopyOnWriteArrayList<HelperMessage>()
    val closed = AtomicBoolean(false)

    /**
     * When set, the reader sees nothing at all, not even a timeout, until [deliverEnd]: the link's reader stays inside
     * [read] (so it never looks at its own closed flag either) and reports the link's end only after the test says so
     * (a late close report, at a moment the test chooses). It holds only a reader already inside [read]: one between
     * two reads still looks at its closed flag, so wait for [held] before closing the link.
     */
    @Volatile var deferEnd = false

    /** True once the reader is inside [read] with [deferEnd] set; it then stays there until [deliverEnd]. */
    @Volatile var held = false

    init {
        incoming += HelperWire.encode(hello)
    }

    fun push(m: HelperMessage) {
        incoming += HelperWire.encode(m)
    }

    fun hangUp() {
        closed.set(true)
        if (!deferEnd) incoming += END
    }

    fun deliverEnd() {
        deferEnd = false
        incoming += END
    }

    override fun read(timeoutMillis: Long): ByteArray? {
        while (true) {
            if (deferEnd) held = true
            val b = incoming.poll(timeoutMillis, TimeUnit.MILLISECONDS)
            if (b != null) return if (b === END) null else b
            if (deferEnd) continue
            return if (closed.get()) null else ByteArray(0)
        }
    }

    override fun write(bytes: ByteArray) {
        if (closed.get()) throw IOException("closed")
        sent += synchronized(decoder) { decoder.feed(bytes) }
    }

    override fun close() = hangUp()

    companion object {
        private val END = ByteArray(0)
        val HELLO = HelperMessage.Hello(
            version = HelperWire.PROTOCOL_VERSION, sdk = 36, uid = HelperWire.SHELL_UID, pid = 4321,
            captureMethods = setOf(CaptureMethod.INTERCEPT), injectMethods = setOf(InjectMethod.INTERCEPT),
        )

        fun started(seq: Int, inject: Opened = Opened.OPEN, routed: Boolean? = true) = HelperMessage.Started(
            seq = seq, rate = 16_000, capture = Opened.OPEN, captureError = ErrorKind.NONE,
            inject = inject, injectError = if (inject == Opened.FAILED) ErrorKind.OTHER else ErrorKind.NONE,
            routedToCall = if (inject == Opened.OPEN) routed else null,
        )
    }
}

/** A closeable that counts its closes (the adb connection under a helper link). */
class CountingCloseable : Closeable {
    @Volatile var closes = 0
    override fun close() {
        closes++
    }
}

/** [RouteOps] played by the test: each connect takes the next scripted outcome. */
class FakeRouteOps : RouteOps {
    val outcomes = ArrayDeque<() -> RouteOps.Connected>()
    val grants = CopyOnWriteArrayList<Boolean>()
    var reEnableResult = true
    @Volatile var reEnables = 0
    var pairResult: SelfAdbClient.PairResult = SelfAdbClient.PairResult.Paired
    val codes = CopyOnWriteArrayList<String>()
    @Volatile var forgets = 0

    /** The sessions handed out, newest last. */
    val channels = CopyOnWriteArrayList<FakeHelperChannel>()
    val connections = CopyOnWriteArrayList<CountingCloseable>()

    /** A scripted connect that reaches the helper (over a fresh [FakeHelperChannel]). */
    fun ready(granted: Boolean = false, hello: HelperMessage.Hello = FakeHelperChannel.HELLO): () -> RouteOps.Connected = {
        val ch = FakeHelperChannel(hello).also { channels += it }
        val conn = CountingCloseable().also { connections += it }
        RouteOps.Connected.Ready(HelperLink.open(ch), conn, granted)
    }

    override fun connect(grant: Boolean): RouteOps.Connected {
        grants += grant
        return (outcomes.removeFirstOrNull() ?: { RouteOps.Connected.Failed("no script") })()
    }

    override fun reEnableDebugging(): Boolean {
        reEnables++
        return reEnableResult
    }

    override fun pair(code: String): SelfAdbClient.PairResult {
        codes += code
        return pairResult
    }

    override fun forgetPairing() {
        forgets++
    }
}

fun waitUntil(what: String, cond: () -> Boolean) {
    val end = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
    while (!cond()) {
        if (System.nanoTime() > end) throw AssertionError("not reached in 10 s: $what")
        Thread.sleep(10)
    }
}
