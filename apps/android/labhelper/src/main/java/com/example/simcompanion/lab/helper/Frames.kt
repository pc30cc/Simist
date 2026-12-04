// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/HelperMain.kt (object Frames)
package com.example.simcompanion.lab.helper

import java.io.DataInputStream
import java.io.DataOutputStream

/**
 * The length-prefixed frame format on the lab helper socket: one byte type, a 4-byte big-endian length, then the
 * payload. This is the LAB-001 helper's **local** control/audio link only (helper on the phone ⇄ lab app on the same
 * phone); it is never the SIM Companion link transport (LF1/EV1), which this workstream does not build.
 */
object Frames {
    /** Frame type bytes. UP/DOWN carry PCM; the rest carry JSON (or are empty). */
    const val HELLO = 1
    const val START = 2
    const val STOP = 3
    const val DOWN = 4          // helper → app: captured downlink PCM (far end)
    const val UP = 5            // app → helper: uplink PCM to inject (synthetic phrase in the lab)
    const val INFO = 6
    const val PROBE = 7
    const val QUIT = 8
    const val SELFTEST = 9
    const val AUTH = 10
    const val CHALLENGE = 12
    const val PROOF = 14

    /** The largest payload accepted (a 20 ms 16 kHz PCM frame is 640 bytes; JSON infos are small). */
    const val MAX = 1 shl 20

    /** The next frame, or null when the stream ended before it or its length is out of range (the session ends). */
    fun read(input: DataInputStream): Pair<Int, ByteArray>? {
        val type = try { input.readUnsignedByte() } catch (e: Exception) { return null }
        val len = input.readInt()
        if (len < 0 || len > MAX) return null
        return type to ByteArray(len).also { input.readFully(it) }
    }

    fun write(o: DataOutputStream, type: Int, payload: ByteArray) {
        o.writeByte(type); o.writeInt(payload.size); o.write(payload); o.flush()
    }

    /** An UP/DOWN payload parsed as 16-bit little-endian mono PCM (an odd last byte is ignored). */
    fun pcm(payload: ByteArray): ShortArray =
        ShortArray(payload.size / 2) { (payload[2 * it].toInt() and 0xff or (payload[2 * it + 1].toInt() shl 8)).toShort() }

    /** 16-bit little-endian mono PCM as bytes. */
    fun bytes(pcm: ShortArray, n: Int = pcm.size): ByteArray =
        ByteArray(n * 2).also { for (i in 0 until n) { it[2 * i] = pcm[i].toInt().toByte(); it[2 * i + 1] = (pcm[i].toInt() shr 8).toByte() } }
}
