// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/CallAudio.kt
// (via the LAB-001 helper's copy, apps/android/labhelper/…/CallAudio.kt, measured on the owner's phone in H2–H4).
// Capture/inject routes only: probe and selftest are not shipped.
package com.example.simcompanion.prodhelper

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.os.Build
import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.HelperAudio
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.NoDeviceException

/**
 * The phone's call-audio routes as the shell uid. On Android 13+ the interception API comes first (it needs the
 * CALL_AUDIO_INTERCEPTION permission the shell holds), with the older routes as fallbacks; on Android 11–12 only the
 * older ones exist. What each route does on a given phone is a device question (S7); the app asks for a route and the
 * helper answers honestly whether it opened ([com.example.simcompanion.selfadb.helper.HelperMessage.Started]).
 */
class AndroidHelperAudio(override val sdk: Int = Build.VERSION.SDK_INT) : HelperAudio {
    private val am: AudioManager get() = ShellEnv.audioManager

    override val captureMethods: Set<CaptureMethod> = when {
        sdk >= 33 -> setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK, CaptureMethod.TELEPHONY_RX, CaptureMethod.VOICE_CALL)
        sdk >= 30 -> setOf(CaptureMethod.VOICE_DOWNLINK, CaptureMethod.VOICE_CALL, CaptureMethod.TELEPHONY_RX)
        else -> emptySet()
    }

    override val injectMethods: Set<InjectMethod> = when {
        sdk >= 33 -> setOf(InjectMethod.INTERCEPT, InjectMethod.TELEPHONY_TX)
        sdk >= 30 -> setOf(InjectMethod.TELEPHONY_TX)
        else -> emptySet()
    }

    private fun inFormat(rate: Int): AudioFormat = AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_IN_MONO).build()

    private fun outFormat(rate: Int): AudioFormat = AudioFormat.Builder()
        .setEncoding(AudioFormat.ENCODING_PCM_16BIT).setSampleRate(rate).setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build()

    private fun telephonyDevice(output: Boolean): AudioDeviceInfo? =
        am.getDevices(if (output) AudioManager.GET_DEVICES_OUTPUTS else AudioManager.GET_DEVICES_INPUTS)
            .firstOrNull { it.type == AudioDeviceInfo.TYPE_TELEPHONY }

    override fun openCapture(method: CaptureMethod, rate: Int): HelperAudio.Capture {
        require(method in captureMethods) { "capture route not offered on this Android version" }
        val rec: AudioRecord = when (method) {
            CaptureMethod.INTERCEPT -> AudioManager::class.java
                .getMethod("getCallDownlinkExtractionAudioRecord", AudioFormat::class.java)
                .invoke(am, inFormat(rate)) as AudioRecord
            CaptureMethod.VOICE_DOWNLINK -> buildRecord(MediaRecorder.AudioSource.VOICE_DOWNLINK, rate)
            CaptureMethod.VOICE_CALL -> buildRecord(MediaRecorder.AudioSource.VOICE_CALL, rate)
            CaptureMethod.TELEPHONY_RX -> buildRecord(MediaRecorder.AudioSource.DEFAULT, rate).also { r ->
                val dev = telephonyDevice(false) ?: run { r.release(); throw NoDeviceException("no telephony input") }
                r.preferredDevice = dev
            }
        }
        if (rec.state != AudioRecord.STATE_INITIALIZED) {
            rec.release()
            throw IllegalStateException("AudioRecord not initialized")
        }
        rec.startRecording()
        if (rec.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            rec.release()
            throw IllegalStateException("startRecording failed")
        }
        return object : HelperAudio.Capture {
            override fun read(buf: ShortArray): Int = rec.read(buf, 0, buf.size, AudioRecord.READ_BLOCKING)

            override fun drain(max: Int): Int {
                val scratch = ShortArray(minOf(max, 4096).coerceAtLeast(1))
                var total = 0
                while (total < max) {
                    val n = rec.read(scratch, 0, minOf(scratch.size, max - total), AudioRecord.READ_NON_BLOCKING)
                    if (n <= 0) break
                    total += n
                }
                return total
            }

            override fun stop() {
                runCatching { rec.stop() }
                runCatching { rec.release() }
            }
        }
    }

    // The shell uid holds RECORD_AUDIO (and CALL_AUDIO_INTERCEPTION on 13+); the gateway app does not, and never runs
    // this class: it is loaded only by app_process as shell. A missing grant surfaces as a SecurityException, which
    // HelperSession reports as ErrorKind.SECURITY.
    @SuppressLint("MissingPermission")
    private fun buildRecord(source: Int, rate: Int): AudioRecord {
        val min = AudioRecord.getMinBufferSize(rate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        return AudioRecord.Builder().setAudioSource(source).setAudioFormat(inFormat(rate))
            .setBufferSizeInBytes(maxOf(min, rate / 25 * 2)).setContext(ShellEnv.context).build()
    }

    override fun openInject(method: InjectMethod, rate: Int): HelperAudio.Inject {
        require(method in injectMethods) { "inject route not offered on this Android version" }
        val track: AudioTrack = when (method) {
            InjectMethod.INTERCEPT -> AudioManager::class.java
                .getMethod("getCallUplinkInjectionAudioTrack", AudioFormat::class.java)
                .invoke(am, outFormat(rate)) as AudioTrack
            InjectMethod.TELEPHONY_TX -> buildTrack(rate).also { t ->
                val dev = telephonyDevice(true) ?: run { t.release(); throw NoDeviceException("no telephony output") }
                if (!t.setPreferredDevice(dev)) {
                    t.release()
                    throw IllegalStateException("setPreferredDevice refused")
                }
            }
        }
        if (track.state != AudioTrack.STATE_INITIALIZED) {
            track.release()
            throw IllegalStateException("AudioTrack not initialized")
        }
        track.play()
        return object : HelperAudio.Inject {
            override fun write(buf: ShortArray, n: Int) {
                track.write(buf, 0, n, AudioTrack.WRITE_BLOCKING)
            }

            override fun routedToCall(): Boolean? = track.routedDevice?.let { it.type == AudioDeviceInfo.TYPE_TELEPHONY }

            override fun stop() {
                runCatching { track.stop() }
                runCatching { track.release() }
            }
        }
    }

    private fun buildTrack(rate: Int): AudioTrack {
        val min = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_16BIT)
        return AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build(),
            )
            .setAudioFormat(outFormat(rate)).setBufferSizeInBytes(min).setTransferMode(AudioTrack.MODE_STREAM).build()
    }
}
