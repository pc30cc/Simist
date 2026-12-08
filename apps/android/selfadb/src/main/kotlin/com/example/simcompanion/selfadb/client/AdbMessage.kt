package com.example.simcompanion.selfadb.client

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream

/**
 * One adb transport message (AOSP adb.h `amessage` + payload): six little-endian u32 — command, arg0, arg1,
 * data_length, data_check (sum of payload bytes; ignored from A_VERSION_SKIP_CHECKSUM on) and magic = command ^ ~0.
 */
class AdbMessage(val command: Int, val arg0: Int, val arg1: Int, val payload: ByteArray = EMPTY) {

    fun encode(): ByteArray {
        val out = ByteArray(HEADER_SIZE + payload.size)
        putU32(out, 0, command)
        putU32(out, 4, arg0)
        putU32(out, 8, arg1)
        putU32(out, 12, payload.size)
        putU32(out, 16, checksum(payload))
        putU32(out, 20, command xor -1)
        payload.copyInto(out, HEADER_SIZE)
        return out
    }

    override fun toString(): String =
        "AdbMessage(${commandName(command)}, arg0=0x${Integer.toHexString(arg0)}, arg1=0x${Integer.toHexString(arg1)}, ${payload.size} bytes)"

    companion object {
        const val HEADER_SIZE = 24
        const val A_SYNC = 0x434e5953
        const val A_CNXN = 0x4e584e43
        const val A_OPEN = 0x4e45504f
        const val A_OKAY = 0x59414b4f
        const val A_CLSE = 0x45534c43
        const val A_WRTE = 0x45545257
        const val A_AUTH = 0x48545541
        const val A_STLS = 0x534c5453
        const val A_VERSION_MIN = 0x01000000
        const val A_VERSION = 0x01000001
        const val A_STLS_VERSION = 0x01000000
        const val MAX_PAYLOAD_V1 = 4 * 1024
        const val MAX_PAYLOAD = 1024 * 1024
        private val EMPTY = ByteArray(0)

        private val KNOWN = setOf(A_SYNC, A_CNXN, A_OPEN, A_OKAY, A_CLSE, A_WRTE, A_AUTH, A_STLS)

        fun commandName(c: Int): String = when (c) {
            A_SYNC -> "SYNC"; A_CNXN -> "CNXN"; A_OPEN -> "OPEN"; A_OKAY -> "OKAY"; A_CLSE -> "CLSE"
            A_WRTE -> "WRTE"; A_AUTH -> "AUTH"; A_STLS -> "STLS"; else -> "0x" + Integer.toHexString(c)
        }

        fun checksum(payload: ByteArray): Int {
            var sum = 0
            for (b in payload) sum += b.toInt() and 0xff
            return sum
        }

        /**
         * Reads one message. Rejects a bad magic, an unknown command or a payload above [maxPayload] (the size this
         * side announced; adbd closes on the same checks). The checksum is not checked: every adbd that has Wireless
         * debugging speaks A_VERSION_SKIP_CHECKSUM.
         */
        @Throws(IOException::class)
        fun read(input: InputStream, maxPayload: Int): AdbMessage {
            val h = readFully(input, HEADER_SIZE)
            val command = getU32(h, 0)
            val length = getU32(h, 12)
            if (getU32(h, 20) != command xor -1) throw AdbProtocolException("bad magic for ${commandName(command)}")
            if (command !in KNOWN) throw AdbProtocolException("unknown command ${commandName(command)}")
            if (length < 0 || length > maxPayload) throw AdbProtocolException("payload of ${length.toUInt()} bytes")
            return AdbMessage(command, getU32(h, 4), getU32(h, 8), if (length == 0) EMPTY else readFully(input, length))
        }

        @Throws(IOException::class)
        fun write(output: OutputStream, message: AdbMessage) {
            output.write(message.encode())
            output.flush()
        }

        internal fun readFully(input: InputStream, n: Int): ByteArray {
            val b = ByteArray(n)
            var off = 0
            while (off < n) {
                val r = input.read(b, off, n - off)
                if (r < 0) throw EOFException("connection closed after $off of $n bytes")
                off += r
            }
            return b
        }

        private fun putU32(out: ByteArray, off: Int, v: Int) {
            out[off] = v.toByte(); out[off + 1] = (v ushr 8).toByte()
            out[off + 2] = (v ushr 16).toByte(); out[off + 3] = (v ushr 24).toByte()
        }

        private fun getU32(b: ByteArray, off: Int): Int =
            (b[off].toInt() and 0xff) or ((b[off + 1].toInt() and 0xff) shl 8) or
                ((b[off + 2].toInt() and 0xff) shl 16) or ((b[off + 3].toInt() and 0xff) shl 24)
    }
}

open class AdbProtocolException(message: String, cause: Throwable? = null) : IOException(message, cause)

/** adbd answered CNXN with AUTH (old RSA token auth) or closed: our key is not (or no longer) paired. */
class AdbNotAuthorizedException(message: String) : AdbProtocolException(message)
