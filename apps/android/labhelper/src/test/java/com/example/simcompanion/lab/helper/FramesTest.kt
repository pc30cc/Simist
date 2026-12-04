package com.example.simcompanion.lab.helper

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream

class FramesTest {
    @Test fun writeThenReadRoundTrips() {
        val bos = ByteArrayOutputStream()
        val o = DataOutputStream(bos)
        Frames.write(o, Frames.START, "hi".toByteArray())
        Frames.write(o, Frames.UP, byteArrayOf(1, 2, 3, 4))
        val input = DataInputStream(ByteArrayInputStream(bos.toByteArray()))
        val (t1, p1) = Frames.read(input)!!
        assertEquals(Frames.START, t1); assertEquals("hi", String(p1))
        val (t2, p2) = Frames.read(input)!!
        assertEquals(Frames.UP, t2); assertArrayEquals(byteArrayOf(1, 2, 3, 4), p2)
        assertNull(Frames.read(input)) // stream ended
    }

    @Test fun pcmBytesRoundTrip() {
        val pcm = shortArrayOf(0, 1, -1, 32767, -32768, 1000)
        assertArrayEquals(pcm, Frames.pcm(Frames.bytes(pcm)))
    }

    @Test fun oversizeLengthIsRejected() {
        val bos = ByteArrayOutputStream()
        val o = DataOutputStream(bos)
        o.writeByte(Frames.UP); o.writeInt(Frames.MAX + 1); o.flush()
        val input = DataInputStream(ByteArrayInputStream(bos.toByteArray()))
        assertNull(Frames.read(input))
    }
}
