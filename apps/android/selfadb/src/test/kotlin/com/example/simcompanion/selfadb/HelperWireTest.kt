package com.example.simcompanion.selfadb

import com.example.simcompanion.selfadb.helper.CaptureMethod
import com.example.simcompanion.selfadb.helper.ErrorKind
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.HelperProtocolException
import com.example.simcompanion.selfadb.helper.HelperWire
import com.example.simcompanion.selfadb.helper.InjectMethod
import com.example.simcompanion.selfadb.helper.NoDeviceException
import com.example.simcompanion.selfadb.helper.Opened
import com.example.simcompanion.selfadb.helper.StopReason
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.lang.reflect.InvocationTargetException

class HelperWireTest {
    private val all: List<HelperMessage> = listOf(
        HelperMessage.Hello(1, 35, 2000, 4242, setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_CALL), setOf(InjectMethod.TELEPHONY_TX)),
        HelperMessage.Start(16000, CaptureMethod.VOICE_DOWNLINK, InjectMethod.INTERCEPT, trimBacklog = true),
        HelperMessage.Start(48000, CaptureMethod.INTERCEPT, null),
        HelperMessage.Started(7, 16000, Opened.OPEN, ErrorKind.NONE, Opened.FAILED, ErrorKind.SECURITY, null),
        HelperMessage.Started(8, 8000, Opened.FAILED, ErrorKind.NO_DEVICE, Opened.NOT_REQUESTED, ErrorKind.NONE, null),
        HelperMessage.Started(9, 16000, Opened.OPEN, ErrorKind.NONE, Opened.OPEN, ErrorKind.NONE, true),
        HelperMessage.Stop,
        HelperMessage.Bye,
        HelperMessage.Down(shortArrayOf(0, 1, -1, Short.MAX_VALUE, Short.MIN_VALUE)),
        HelperMessage.Up(ShortArray(320) { (it * 97).toShort() }),
        HelperMessage.Stopped(7, StopReason.CAPTURE_ENDED),
        HelperMessage.Ping(-5),
        HelperMessage.Pong(123456789),
        HelperMessage.Fault(FaultCode.UNSUPPORTED_SDK),
    )

    @Test
    fun `every message round-trips through the stream reader and the chunk decoder`() {
        val bytes = all.map { HelperWire.encode(it) }.reduce { a, b -> a + b }
        val input = ByteArrayInputStream(bytes)
        for (m in all) assertEquals(m, HelperWire.read(input))
        assertNull(HelperWire.read(input))
        // Byte by byte: frames complete only when their last byte arrives.
        val d = HelperWire.Decoder()
        val got = bytes.flatMap { d.feed(byteArrayOf(it)) }
        assertEquals(all, got)
        assertEquals(0, d.buffered)
        // All at once.
        assertEquals(all, HelperWire.Decoder().feed(bytes))
    }

    @Test
    fun `fixed layouts - header, HELLO, START, PCM little-endian`() {
        assertEquals("0400000000", HelperWire.encode(HelperMessage.Stop).toHex())
        val hello = HelperWire.encode(HelperMessage.Hello(1, 34, 2000, 77, setOf(CaptureMethod.INTERCEPT, CaptureMethod.VOICE_DOWNLINK), setOf(InjectMethod.TELEPHONY_TX)))
        assertEquals("01" + "00000012" + "53434148" + "0001" + "0022" + "000007d0" + "0000004d" + "03" + "02", hello.toHex())
        assertEquals("02" + "00000007" + "00003e80" + "02" + "00" + "01", HelperWire.encode(HelperMessage.Start(16000, CaptureMethod.VOICE_DOWNLINK, null, true)).toHex())
        assertEquals("05" + "00000004" + "0100" + "ff7f", HelperWire.encode(HelperMessage.Down(shortArrayOf(1, Short.MAX_VALUE))).toHex())
    }

    @Test
    fun `strict decoding - unknown type, bad lengths, bad values all fail`() {
        fun bad(hex: String) = assertThrows(HelperProtocolException::class.java) { HelperWire.Decoder().feed(hex.hex()) }
        bad("63" + "00000000")                                   // unknown type
        bad("04" + "00000001" + "00")                            // STOP with a payload
        bad("05" + "00000003" + "000000")                        // odd PCM
        bad("05" + "00000000")                                   // empty PCM
        bad("01" + "00000012" + "58585858" + "0001" + "0022" + "000007d0" + "0000004d" + "03" + "02") // HELLO magic
        bad("02" + "00000007" + "00003e81" + "020001")           // START rate 16001
        bad("02" + "00000007" + "00003e80" + "090000")           // START capture id 9
        bad("02" + "00000007" + "00003e80" + "020300")           // START inject id 3
        bad("02" + "00000007" + "00003e80" + "020002")           // START unknown flag
        bad("03" + "0000000d" + "00000001" + "00003e80" + "01" + "00" + "02" + "00" + "02") // capture FAILED without error
        bad("03" + "0000000d" + "00000001" + "00003e80" + "00" + "01" + "02" + "00" + "02") // capture OPEN with error
        bad("0b" + "00000001" + "09")                            // fault code 9
        bad("01" + "00010001")                                   // length over the maximum
        bad("01" + "ffffffff")                                   // negative length
        // A failed decoder stays failed: the stream is unreadable from that point.
        val d = HelperWire.Decoder()
        assertThrows(HelperProtocolException::class.java) { d.feed("63000000 00".replace(" ", "").hex()) }
        assertThrows(HelperProtocolException::class.java) { d.feed(HelperWire.encode(HelperMessage.Stop)) }
        // A frame cut off by the end of the stream is an error, not a silent end.
        assertThrows(EOFException::class.java) { HelperWire.read(ByteArrayInputStream("0900000004 0000".replace(" ", "").hex())) }
    }

    @Test
    fun `error kinds name the root cause class only`() {
        assertEquals(ErrorKind.SECURITY, ErrorKind.classify(InvocationTargetException(SecurityException("uid 2000 lacks CALL_AUDIO_INTERCEPTION"))))
        assertEquals(ErrorKind.UNSUPPORTED, ErrorKind.classify(NoSuchMethodException("getCallDownlinkExtractionAudioRecord")))
        assertEquals(ErrorKind.NO_DEVICE, ErrorKind.classify(NoDeviceException("no telephony input")))
        assertEquals(ErrorKind.ILLEGAL_STATE, ErrorKind.classify(IllegalStateException("AudioRecord not initialized")))
        assertEquals(ErrorKind.OTHER, ErrorKind.classify(RuntimeException()))
    }

    @Test
    fun `launch command is constant apart from a validated apk path`() {
        val apk = "/data/app/~~Rv2w9bS3sQ_x-Ab==/com.example.simcompanion-AbC_d-ef12==/base.apk"
        assertEquals(
            "export CLASSPATH='$apk'; exec app_process / --nice-name=simcompanion-callaudio " +
                "com.example.simcompanion.prodhelper.ProductHelperMain 1 2>/dev/null",
            HelperLaunch.command(apk),
        )
        HelperLaunch.checkApkPath("/data/app/com.example.simcompanion-1/base.apk")
        HelperLaunch.checkApkPath("/mnt/expand/8a2f1c3e-0b6d-4c1e-9f00-123456789abc/app/~~x==/com.example.simcompanion-y==/base.apk")
        val refused = listOf(
            "/data/app/x/base.apk'; reboot; '",
            "/data/app/x y/base.apk",
            "/data/app/x\$(id)/base.apk",
            "/data/app/x/base.apk\nreboot",
            "/data/app/../../system/base.apk",
            "/data/app/x/split_config.arm64_v8a.apk",
            "/sdcard/Download/base.apk",
            "data/app/x/base.apk",
            "/data/app/base.apk",
            "/data/app/a/b/c/d/e/base.apk",
            "/mnt/expand/../app/x/base.apk",
            "/data/app/x;/base.apk",
            "/data/app/x`id`/base.apk",
        )
        for (p in refused) assertThrows(IllegalArgumentException::class.java, { HelperLaunch.command(p) }, p)
        assertThrows(IllegalArgumentException::class.java) { HelperLaunch.command("/data/app/x/base.apk", mainClass = "a;b") }
        assertThrows(IllegalArgumentException::class.java) { HelperLaunch.command("/data/app/x/base.apk", niceName = "Bad Name") }
        assertEquals(1, HelperLaunch.parseArgs(arrayOf("1")))
        assertNull(HelperLaunch.parseArgs(arrayOf("2")))
        assertNull(HelperLaunch.parseArgs(arrayOf()))
        assertNull(HelperLaunch.parseArgs(arrayOf("1", "x")))
        assertTrue(HelperLaunch.NICE_NAME.contains("callaudio"))
    }

    private fun String.hex(): ByteArray = chunked(2).map { it.toInt(16).toByte() }.toByteArray()
}
