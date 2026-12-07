// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/CallAudio.kt
package com.example.simcompanion.lab.helper

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTimestamp
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject

/**
 * The LAB-001 call-audio surface, reduced to exactly what the hypotheses need (docs/lab/LAB-001-*.md):
 *  - the `isPstnCallAudioInterceptable()` probe (H2);
 *  - downlink capture via `VOICE_DOWNLINK` / `getCallDownlinkExtractionAudioRecord` (H3);
 *  - uplink injection via `getCallUplinkInjectionAudioTrack` / `telephony_tx` (H4).
 *
 * The 2tell helper's vendor earpiece/mic muting, redirect-mode ladder, network switching and diagnostics are **not**
 * adapted: they are out of LAB-001's scope and write vendor audio parameters, which this lab does not do. Hidden/system
 * APIs are reached only by reflection, only here. No audio is written to any file, log or network: capture is scored in
 * memory ([ToneDetector]) and discarded, injection plays a [SynthPhrase]; neither leaves the phone.
 */
@SuppressLint("MissingPermission", "PrivateApi", "DiscouragedPrivateApi", "WrongConstant")
object CallAudio {
    /** 13+: the interception API, with the older routes as fallbacks; 11-12: downlink + telephony_tx; below: nothing. */
    const val MIN_SDK_AUDIO = 30
    const val FULL_SDK_AUDIO = 33

    private val am get() = ShellEnv.audioManager

    fun captureMethodsFor(sdk: Int): List<String> = when {
        sdk >= FULL_SDK_AUDIO -> listOf("intercept", "voice_downlink", "telephony_rx", "voice_call")
        sdk >= MIN_SDK_AUDIO -> listOf("voice_downlink", "voice_call", "telephony_rx")
        else -> emptyList()
    }

    fun injectMethodsFor(sdk: Int): List<String> = when {
        sdk >= FULL_SDK_AUDIO -> listOf("intercept", "telephony_tx")
        sdk >= MIN_SDK_AUDIO -> listOf("telephony_tx")
        else -> emptyList()
    }

    val captureMethods: List<String> get() = captureMethodsFor(Build.VERSION.SDK_INT)
    val injectMethods: List<String> get() = injectMethodsFor(Build.VERSION.SDK_INT)

    // ---- capture (downlink) ------------------------------------------------

    interface Capture {
        val name: String
        fun read(buf: ShortArray): Int
        /**
         * Samples captured but not read yet, from the AudioRecord's timestamp (audio r2 U5); negative when there is no
         * timestamp. See [CaptureBacklogGuard.backlog].
         */
        fun backlogFrames(): Int
        /** Discards up to [max] buffered samples with non-blocking reads; returns how many (audio r2 U5). */
        fun drain(max: Int): Int
        fun stop()
    }

    fun format(rate: Int): AudioFormat = AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build()

    private fun outFormat(rate: Int): AudioFormat = AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build()

    fun telephonyDevice(output: Boolean): AudioDeviceInfo? =
        am.getDevices(if (output) AudioManager.GET_DEVICES_OUTPUTS else AudioManager.GET_DEVICES_INPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_TELEPHONY }

    fun isInterceptable(): Boolean? = try {
        AudioManager::class.java.getMethod("isPstnCallAudioInterceptable").invoke(am) as Boolean
    } catch (t: Throwable) {
        null
    }

    fun openCapture(method: String, rate: Int): Capture {
        val rec: AudioRecord = when (method) {
            "intercept" -> AudioManager::class.java
                .getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat::class.java)
                .invoke(am, format(rate)) as AudioRecord
            "voice_downlink" -> buildRecord(MediaRecorder.AudioSource.VOICE_DOWNLINK, rate)
            "voice_call" -> buildRecord(MediaRecorder.AudioSource.VOICE_CALL, rate)
            "voice_uplink" -> buildRecord(MediaRecorder.AudioSource.VOICE_UPLINK, rate)
            "telephony_rx" -> buildRecord(MediaRecorder.AudioSource.DEFAULT, rate).also { r ->
                val dev = telephonyDevice(false) ?: run { r.release(); error("no telephony input device") }
                r.preferredDevice = dev
            }
            else -> error("unknown capture method $method")
        }
        if (rec.state != AudioRecord.STATE_INITIALIZED) { rec.release(); error("AudioRecord not initialized") }
        rec.startRecording()
        if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) { rec.release(); error("startRecording failed") }
        return object : Capture {
            override val name = method
            /** Every sample read so far, blocking or drained: the backlog is what was captured beyond it. */
            private var readFrames = 0L
            private val ts = AudioTimestamp()
            override fun read(buf: ShortArray) =
                rec.read(buf, 0, buf.size, AudioRecord.READ_BLOCKING).also { if (it > 0) readFrames += it }
            override fun backlogFrames(): Int {
                if (rec.getTimestamp(ts, AudioTimestamp.TIMEBASE_MONOTONIC) != AudioRecord.SUCCESS) return -1
                return CaptureBacklogGuard.backlog(ts.framePosition, ts.nanoTime, System.nanoTime(), rec.sampleRate, readFrames)
            }
            override fun drain(max: Int): Int = CaptureBacklogGuard.drain(max) { b, n ->
                rec.read(b, 0, n, AudioRecord.READ_NON_BLOCKING).also { if (it > 0) readFrames += it }
            }
            override fun stop() { runCatching { rec.stop() }; runCatching { rec.release() } }
        }
    }

    private fun buildRecord(source: Int, rate: Int): AudioRecord {
        val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        val b = AudioRecord.Builder().setAudioSource(source).setAudioFormat(format(rate))
            .setBufferSizeInBytes(maxOf(min, rate / 25 * 2))
        if (Build.VERSION.SDK_INT >= 31) b.setContext(ShellEnv.context)
        return b.build()
    }

    // ---- inject (uplink) ---------------------------------------------------

    interface Inject {
        val name: String
        fun write(buf: ShortArray, n: Int = buf.size)
        /** The routed device's type only (AudioDeviceInfo.TYPE_*; -1 for none), never its product name. */
        fun routedType(): Int
        fun stop()
    }

    fun openInject(method: String, rate: Int): Inject {
        val track: AudioTrack = when (method) {
            "intercept" -> AudioManager::class.java
                .getMethod("getCallUplinkInjectionAudioTrack", AudioFormat::class.java)
                .invoke(am, outFormat(rate)) as AudioTrack
            "telephony_tx" -> buildTrack(rate).also { t ->
                val dev = telephonyDevice(true) ?: run { t.release(); error("no telephony output device") }
                if (!t.setPreferredDevice(dev)) { t.release(); error("setPreferredDevice refused") }
            }
            else -> error("unknown inject method $method")
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) { track.release(); error("AudioTrack not initialized") }
        track.play()
        return object : Inject {
            override val name = method
            override fun write(buf: ShortArray, n: Int) { track.write(buf, 0, n, AudioTrack.WRITE_BLOCKING) }
            override fun routedType(): Int = track.routedDevice?.type ?: -1
            override fun stop() { runCatching { track.stop() }; runCatching { track.release() } }
        }
    }

    private fun buildTrack(rate: Int): AudioTrack {
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        return AudioTrack.Builder()
            .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            .setAudioFormat(outFormat(rate)).setBufferSizeInBytes(min).setTransferMode(AudioTrack.MODE_STREAM).build()
    }

    fun routedToCall(type: Int): Boolean = type == AudioDeviceInfo.TYPE_TELEPHONY

    // ---- probe (H2) --------------------------------------------------------

    /** A read-only snapshot: SDK, model, uid, audio mode, interceptable flag, and the telephony devices present. */
    fun probe(): JSONObject {
        val o = JSONObject()
        o.put("sdk", Build.VERSION.SDK_INT).put("model", Build.MODEL).put("uid", android.os.Process.myUid())
        o.put("mode", runCatching { am.mode }.getOrDefault(-1)).put("interceptable", isInterceptable())
        o.put("captureMethods", JSONArray(captureMethods)).put("injectMethods", JSONArray(injectMethods))
        o.put("telephonyInput", telephonyDevice(false) != null).put("telephonyOutput", telephonyDevice(true) != null)
        return o
    }

    // ---- H3: capture the synthetic phrase, score in memory, discard ------

    /**
     * Opens [method] capture, reads [seconds] of downlink, and returns the best [ToneDetector] score for [phrase]
     * together with the RMS of what was read. The samples are never returned, written or logged (LAB-001).
     */
    fun captureScore(method: String, phrase: SynthPhrase, seconds: Int): JSONObject {
        val rate = phrase.sampleRate
        val r = JSONObject().put("method", method)
        var cap: Capture? = null
        try {
            cap = openCapture(method, rate)
            val wanted = rate * seconds
            val pcm = ShortArray(maxOf(wanted, phrase.totalSamples + rate))
            var got = 0
            val frame = ShortArray(rate / 50)
            while (got < pcm.size) {
                val n = cap.read(frame)
                if (n <= 0) break
                val take = minOf(n, pcm.size - got)
                System.arraycopy(frame, 0, pcm, got, take)
                got += take
            }
            val score = ToneDetector.detect(phrase, pcm, got)
            r.put("ok", got > 0).put("samples", got).put("rms", rmsOf(pcm, got))
                .put("score", score.score).put("segmentsMatched", score.segmentsMatched)
                .put("segmentsTotal", score.segmentsTotal).put("present", score.score >= ToneDetector.PRESENT_THRESHOLD)
        } catch (t: Throwable) {
            r.put("ok", false).put("error", describe(t))
        } finally {
            cap?.stop()
        }
        return r
    }

    // ---- H4: inject the synthetic phrase into the uplink -------------------

    /**
     * Opens [method] injection and plays [phrase] [repeat] times; returns the type of the device Android routed the
     * track to, never its product name (a Bluetooth headset's name is the owner's; audio r2 U8 review).
     */
    fun injectPhrase(method: String, phrase: SynthPhrase, repeat: Int): JSONObject {
        val rate = phrase.sampleRate
        val r = JSONObject().put("method", method)
        var inj: Inject? = null
        try {
            inj = openInject(method, rate)
            val pcm = phrase.pcm()
            val frame = rate / 50
            repeat(repeat) {
                var off = 0
                while (off < pcm.size) {
                    val n = minOf(frame, pcm.size - off)
                    inj.write(pcm.copyOfRange(off, off + n), n)
                    off += n
                }
            }
            r.put("ok", true).put("routedType", inj.routedType()).put("routedToCall", routedToCall(inj.routedType()))
        } catch (t: Throwable) {
            r.put("ok", false).put("error", describe(t))
        } finally {
            inj?.stop()
        }
        return r
    }

    private fun rmsOf(b: ShortArray, n: Int): Double {
        var s = 0.0
        for (i in 0 until n) s += b[i].toDouble() * b[i]
        return Math.sqrt(s / maxOf(1, n))
    }

    fun describe(t: Throwable): String {
        val root = generateSequence(t) { it.cause }.last()
        val at = if (root.message.isNullOrBlank()) root.stackTrace.take(2).joinToString(" < ", " at ") {
            "${it.className.substringAfterLast('.')}.${it.methodName}:${it.lineNumber}"
        }.takeIf { root.stackTrace.isNotEmpty() } ?: "" else ""
        return "${root.javaClass.simpleName}: ${root.message}$at"
    }
}
