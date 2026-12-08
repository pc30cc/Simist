package com.example.simcompanion.selfadb.helper

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * The product call-audio helper's wire format (WS-SELFADB S3, docs/lab/CALL-AUDIO-2-product-route.md §4 item 5).
 *
 * The helper is started by the gateway app over its own paired adb connection as `exec:` (raw, no pty) and speaks
 * this protocol on that stream: the helper's **stdin** carries the app's frames, its **stdout** the helper's. There
 * is no listening socket at all (unlike the LAB-001 helper's 127.0.0.1 port, peer-uid check and launch token): the
 * only way to reach the helper is the adb TLS session, which only a key paired with adbd can open. When that stream
 * closes — the app stopped it, the app died, adbd or Wi-Fi went away — the helper reads end-of-file and exits, so a
 * helper never outlives the app's connection and never captures with nobody listening.
 *
 * A frame is `type u8 · length u32 big-endian · payload`; [MAX_PAYLOAD] bounds the length. Control payloads are
 * small fixed binary records (no JSON: the same code runs in the helper, the app and the host tests); PCM is 16-bit
 * little-endian mono. Every decoder here is strict: an unknown type, a wrong length or a bad value is an error that
 * ends the session (`HelperProtocolException`) rather than being skipped, because on a byte stream a skipped error
 * means every later frame is misread.
 */
object HelperWire {
    const val PROTOCOL_VERSION = 1
    /** "SCAH": the first four bytes of HELLO; anything else on the stream first means it is not our helper. */
    val MAGIC = byteArrayOf(0x53, 0x43, 0x41, 0x48)
    const val HEADER_SIZE = 5
    /** 64 KiB: a 20 ms frame at 48 kHz is 1920 bytes; control records are a few bytes. */
    const val MAX_PAYLOAD = 1 shl 16
    /** The shell uid: the helper runs as `shell` (adbd's `exec:`), never as an app or as root. */
    const val SHELL_UID = 2000

    /** Sample rates the helper accepts (the AudioRecord/AudioTrack rates the call path uses). */
    val RATES = setOf(8000, 16000, 24000, 32000, 48000)

    // Frame types. Helper → app: HELLO, STARTED, DOWN, STOPPED, PONG, FAULT. App → helper: START, UP, STOP, PING, BYE.
    const val T_HELLO = 1
    const val T_START = 2
    const val T_STARTED = 3
    const val T_STOP = 4
    const val T_DOWN = 5
    const val T_UP = 6
    const val T_STOPPED = 7
    const val T_BYE = 8
    const val T_PING = 9
    const val T_PONG = 10
    const val T_FAULT = 11

    fun encode(m: HelperMessage): ByteArray {
        val payload = m.payload()
        require(payload.size <= MAX_PAYLOAD) { "payload ${payload.size} > $MAX_PAYLOAD" }
        return ByteBuffer.allocate(HEADER_SIZE + payload.size).order(ByteOrder.BIG_ENDIAN)
            .put(m.type.toByte()).putInt(payload.size).put(payload).array()
    }

    fun write(out: OutputStream, m: HelperMessage) {
        out.write(encode(m))
        out.flush()
    }

    /** The next message from a blocking stream, or null on a clean end of stream before a new frame. */
    @Throws(IOException::class)
    fun read(input: InputStream): HelperMessage? {
        val first = input.read()
        if (first < 0) return null
        val lenBytes = ByteArray(4)
        readFully(input, lenBytes)
        val len = ByteBuffer.wrap(lenBytes).int
        if (len < 0 || len > MAX_PAYLOAD) throw HelperProtocolException("frame length $len")
        val payload = ByteArray(len)
        readFully(input, payload)
        return decode(first, payload)
    }

    private fun readFully(input: InputStream, b: ByteArray) {
        var off = 0
        while (off < b.size) {
            val n = input.read(b, off, b.size - off)
            if (n < 0) throw EOFException("stream ended inside a frame")
            off += n
        }
    }

    fun decode(type: Int, p: ByteArray): HelperMessage {
        val b = ByteBuffer.wrap(p).order(ByteOrder.BIG_ENDIAN)
        fun need(n: Int) { if (p.size != n) throw HelperProtocolException("type $type: payload ${p.size} != $n") }
        return when (type) {
            T_HELLO -> {
                need(HelperMessage.Hello.SIZE)
                val magic = ByteArray(4).also { b.get(it) }
                if (!magic.contentEquals(MAGIC)) throw HelperProtocolException("HELLO magic")
                HelperMessage.Hello(
                    version = b.short.toInt() and 0xffff,
                    sdk = b.short.toInt() and 0xffff,
                    uid = b.int,
                    pid = b.int,
                    captureMethods = CaptureMethod.fromMask(b.get().toInt() and 0xff),
                    injectMethods = InjectMethod.fromMask(b.get().toInt() and 0xff),
                )
            }
            T_START -> {
                need(7)
                val rate = b.int
                if (rate !in RATES) throw HelperProtocolException("START rate $rate")
                val capture = CaptureMethod.of(b.get().toInt() and 0xff) ?: throw HelperProtocolException("START capture")
                val injectId = b.get().toInt() and 0xff
                val inject = if (injectId == 0) null else InjectMethod.of(injectId) ?: throw HelperProtocolException("START inject")
                val flags = b.get().toInt() and 0xff
                if (flags and HelperMessage.Start.KNOWN_FLAGS.inv() != 0) throw HelperProtocolException("START flags")
                HelperMessage.Start(rate, capture, inject, trimBacklog = flags and HelperMessage.Start.FLAG_TRIM != 0)
            }
            T_STARTED -> {
                need(13)
                val seq = b.int
                val rate = b.int
                val cap = Opened.of(b.get().toInt() and 0xff)
                val capErr = ErrorKind.of(b.get().toInt() and 0xff)
                val inj = Opened.of(b.get().toInt() and 0xff)
                val injErr = ErrorKind.of(b.get().toInt() and 0xff)
                val routed = when (b.get().toInt() and 0xff) { 0 -> false; 1 -> true; 2 -> null; else -> throw HelperProtocolException("STARTED routed") }
                if ((cap == Opened.FAILED) != (capErr != ErrorKind.NONE)) throw HelperProtocolException("STARTED capture error")
                if ((inj == Opened.FAILED) != (injErr != ErrorKind.NONE)) throw HelperProtocolException("STARTED inject error")
                if (rate !in RATES) throw HelperProtocolException("STARTED rate $rate")
                HelperMessage.Started(seq, rate, cap, capErr, inj, injErr, routed)
            }
            T_STOP -> { need(0); HelperMessage.Stop }
            T_BYE -> { need(0); HelperMessage.Bye }
            T_DOWN, T_UP -> {
                if (p.isEmpty() || p.size % 2 != 0) throw HelperProtocolException("PCM payload ${p.size}")
                val pcm = Pcm.fromBytes(p)
                if (type == T_DOWN) HelperMessage.Down(pcm) else HelperMessage.Up(pcm)
            }
            T_STOPPED -> {
                need(5)
                HelperMessage.Stopped(b.int, StopReason.of(b.get().toInt() and 0xff))
            }
            T_PING -> { need(4); HelperMessage.Ping(b.int) }
            T_PONG -> { need(4); HelperMessage.Pong(b.int) }
            T_FAULT -> { need(1); HelperMessage.Fault(FaultCode.of(b.get().toInt() and 0xff)) }
            else -> throw HelperProtocolException("unknown frame type $type")
        }
    }

    /**
     * Frames from a stream that arrives in arbitrary chunks (an adb stream's WRTE payloads): [feed] appends bytes and
     * returns every message completed by them, in order. A malformed frame throws and the decoder stays failed.
     */
    class Decoder {
        private var pending = ByteArray(0)
        private var failed = false

        fun feed(chunk: ByteArray): List<HelperMessage> {
            if (failed) throw HelperProtocolException("decoder failed earlier")
            val all = if (pending.isEmpty()) chunk else pending + chunk
            val out = ArrayList<HelperMessage>()
            var off = 0
            try {
                while (all.size - off >= HEADER_SIZE) {
                    val type = all[off].toInt() and 0xff
                    val len = ByteBuffer.wrap(all, off + 1, 4).int
                    if (len < 0 || len > MAX_PAYLOAD) throw HelperProtocolException("frame length $len")
                    if (all.size - off - HEADER_SIZE < len) break
                    out += decode(type, all.copyOfRange(off + HEADER_SIZE, off + HEADER_SIZE + len))
                    off += HEADER_SIZE + len
                }
            } catch (e: HelperProtocolException) {
                failed = true
                throw e
            }
            pending = all.copyOfRange(off, all.size)
            return out
        }

        /** Bytes of an incomplete frame still held (0 between frames). */
        val buffered: Int get() = pending.size
    }
}

class HelperProtocolException(message: String) : IOException(message)

/** Downlink capture routes, as the LAB-001 helper names them (H2–H4 measured them on the owner's phone). */
enum class CaptureMethod(val id: Int) {
    INTERCEPT(1), VOICE_DOWNLINK(2), TELEPHONY_RX(3), VOICE_CALL(4);

    companion object {
        fun of(id: Int): CaptureMethod? = entries.firstOrNull { it.id == id }
        fun mask(set: Set<CaptureMethod>): Int = set.fold(0) { acc, m -> acc or (1 shl (m.id - 1)) }
        fun fromMask(mask: Int): Set<CaptureMethod> {
            if (mask and (1 shl entries.size) - 1 != mask) throw HelperProtocolException("capture mask $mask")
            return entries.filter { mask and (1 shl (it.id - 1)) != 0 }.toSet()
        }
    }
}

/** Uplink injection routes. */
enum class InjectMethod(val id: Int) {
    INTERCEPT(1), TELEPHONY_TX(2);

    companion object {
        fun of(id: Int): InjectMethod? = entries.firstOrNull { it.id == id }
        fun mask(set: Set<InjectMethod>): Int = set.fold(0) { acc, m -> acc or (1 shl (m.id - 1)) }
        fun fromMask(mask: Int): Set<InjectMethod> {
            if (mask and (1 shl entries.size) - 1 != mask) throw HelperProtocolException("inject mask $mask")
            return entries.filter { mask and (1 shl (it.id - 1)) != 0 }.toSet()
        }
    }
}

/** Whether one direction opened at START. */
enum class Opened(val id: Int) {
    OPEN(0), FAILED(1), NOT_REQUESTED(2);

    companion object {
        fun of(id: Int): Opened = entries.firstOrNull { it.id == id } ?: throw HelperProtocolException("opened $id")
    }
}

/**
 * Why a direction failed, by the root exception's kind only — never its message, which can carry device, path or
 * package names (the LAB-001 StartReport rule).
 */
enum class ErrorKind(val id: Int) {
    NONE(0), SECURITY(1), UNSUPPORTED(2), ILLEGAL_STATE(3), ILLEGAL_ARGUMENT(4), NO_DEVICE(5), OTHER(6);

    companion object {
        fun of(id: Int): ErrorKind = entries.firstOrNull { it.id == id } ?: throw HelperProtocolException("error kind $id")

        /** The kind of [t]'s root cause (reflection wraps the real exception). */
        fun classify(t: Throwable): ErrorKind {
            val root = generateSequence(t) { it.cause }.last()
            return when (root) {
                is SecurityException -> SECURITY
                is NoSuchMethodException, is UnsupportedOperationException, is ClassNotFoundException -> UNSUPPORTED
                is NoDeviceException -> NO_DEVICE
                is IllegalStateException -> ILLEGAL_STATE
                is IllegalArgumentException -> ILLEGAL_ARGUMENT
                else -> OTHER
            }
        }
    }
}

/** Thrown by an engine when the phone has no telephony audio device for the route asked. */
class NoDeviceException(message: String) : IllegalStateException(message)

enum class StopReason(val id: Int) {
    REQUESTED(0), CAPTURE_ENDED(1), SEND_FAILED(2), REPLACED(3);

    companion object {
        fun of(id: Int): StopReason = entries.firstOrNull { it.id == id } ?: throw HelperProtocolException("stop reason $id")
    }
}

/** Fatal conditions the helper reports before it exits. */
enum class FaultCode(val id: Int) {
    /** This Android version has no call-audio route the helper can open (below API 30). */
    UNSUPPORTED_SDK(1),
    /** The shell environment could not be set up (system context, audio service). */
    ENVIRONMENT(2),
    /** The app sent something the helper could not parse; the helper stops. */
    PROTOCOL(3);

    companion object {
        fun of(id: Int): FaultCode = entries.firstOrNull { it.id == id } ?: throw HelperProtocolException("fault $id")
    }
}

sealed class HelperMessage(val type: Int) {
    internal abstract fun payload(): ByteArray

    /** First frame from the helper: who it is and what this phone offers. */
    data class Hello(
        val version: Int,
        val sdk: Int,
        val uid: Int,
        val pid: Int,
        val captureMethods: Set<CaptureMethod>,
        val injectMethods: Set<InjectMethod>,
    ) : HelperMessage(HelperWire.T_HELLO) {
        override fun payload(): ByteArray = ByteBuffer.allocate(SIZE).order(ByteOrder.BIG_ENDIAN)
            .put(HelperWire.MAGIC).putShort(version.toShort()).putShort(sdk.toShort()).putInt(uid).putInt(pid)
            .put(CaptureMethod.mask(captureMethods).toByte()).put(InjectMethod.mask(injectMethods).toByte()).array()

        companion object {
            const val SIZE = 18
        }
    }

    /** Open capture (and injection, unless [inject] is null) at [rate]. A running START is replaced. */
    data class Start(val rate: Int, val capture: CaptureMethod, val inject: InjectMethod?, val trimBacklog: Boolean = false) :
        HelperMessage(HelperWire.T_START) {
        init {
            require(rate in HelperWire.RATES) { "rate $rate" }
        }

        override fun payload(): ByteArray = ByteBuffer.allocate(7).order(ByteOrder.BIG_ENDIAN)
            .putInt(rate).put(capture.id.toByte()).put((inject?.id ?: 0).toByte()).put((if (trimBacklog) FLAG_TRIM else 0).toByte())
            .array()

        companion object {
            const val FLAG_TRIM = 1
            const val KNOWN_FLAGS = FLAG_TRIM
        }
    }

    /**
     * The honest answer to START: audio flows only when [capture] is [Opened.OPEN] (LAB-001 audio r2 U2). [routedToCall]
     * is whether the injection track routed to the call's uplink device (null when unknown or injection is not open).
     */
    data class Started(
        val seq: Int,
        val rate: Int,
        val capture: Opened,
        val captureError: ErrorKind,
        val inject: Opened,
        val injectError: ErrorKind,
        val routedToCall: Boolean?,
    ) : HelperMessage(HelperWire.T_STARTED) {
        val audioFlows: Boolean get() = capture == Opened.OPEN

        override fun payload(): ByteArray = ByteBuffer.allocate(13).order(ByteOrder.BIG_ENDIAN)
            .putInt(seq).putInt(rate).put(capture.id.toByte()).put(captureError.id.toByte()).put(inject.id.toByte())
            .put(injectError.id.toByte()).put(when (routedToCall) { false -> 0; true -> 1; null -> 2 }.toByte()).array()
    }

    object Stop : HelperMessage(HelperWire.T_STOP) {
        override fun payload() = ByteArray(0)
        override fun toString() = "Stop"
    }

    object Bye : HelperMessage(HelperWire.T_BYE) {
        override fun payload() = ByteArray(0)
        override fun toString() = "Bye"
    }

    /** Captured downlink (the far end's voice), 16-bit mono PCM. */
    class Down(val pcm: ShortArray) : HelperMessage(HelperWire.T_DOWN) {
        override fun payload() = Pcm.toBytes(pcm, pcm.size)
        override fun equals(other: Any?) = other is Down && other.pcm.contentEquals(pcm)
        override fun hashCode() = pcm.contentHashCode()
        override fun toString() = "Down(${pcm.size})"
    }

    /** Uplink to inject (the companion user's voice), 16-bit mono PCM. */
    class Up(val pcm: ShortArray) : HelperMessage(HelperWire.T_UP) {
        override fun payload() = Pcm.toBytes(pcm, pcm.size)
        override fun equals(other: Any?) = other is Up && other.pcm.contentEquals(pcm)
        override fun hashCode() = pcm.contentHashCode()
        override fun toString() = "Up(${pcm.size})"
    }

    data class Stopped(val seq: Int, val reason: StopReason) : HelperMessage(HelperWire.T_STOPPED) {
        override fun payload(): ByteArray = ByteBuffer.allocate(5).order(ByteOrder.BIG_ENDIAN).putInt(seq).put(reason.id.toByte()).array()
    }

    data class Ping(val nonce: Int) : HelperMessage(HelperWire.T_PING) {
        override fun payload(): ByteArray = ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(nonce).array()
    }

    data class Pong(val nonce: Int) : HelperMessage(HelperWire.T_PONG) {
        override fun payload(): ByteArray = ByteBuffer.allocate(4).order(ByteOrder.BIG_ENDIAN).putInt(nonce).array()
    }

    data class Fault(val code: FaultCode) : HelperMessage(HelperWire.T_FAULT) {
        override fun payload() = byteArrayOf(code.id.toByte())
    }
}

/** 16-bit little-endian mono PCM. */
object Pcm {
    fun toBytes(pcm: ShortArray, n: Int): ByteArray {
        require(n in 0..pcm.size)
        val out = ByteArray(n * 2)
        for (i in 0 until n) {
            val s = pcm[i].toInt()
            out[2 * i] = s.toByte()
            out[2 * i + 1] = (s shr 8).toByte()
        }
        return out
    }

    fun fromBytes(b: ByteArray): ShortArray {
        require(b.size % 2 == 0)
        return ShortArray(b.size / 2) { ((b[2 * it].toInt() and 0xff) or (b[2 * it + 1].toInt() shl 8)).toShort() }
    }
}
