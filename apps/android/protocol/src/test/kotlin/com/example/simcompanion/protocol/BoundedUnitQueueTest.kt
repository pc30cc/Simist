package com.example.simcompanion.protocol

import org.junit.jupiter.api.Assertions.assertArrayEquals
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertThrows
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

class BoundedUnitQueueTest {
    @Test
    fun fifoOrderAndAccounting() {
        val q = BoundedUnitQueue(maxUnits = 4, maxBytes = 100)
        assertTrue(q.isEmpty)
        assertNull(q.peek())
        assertNull(q.poll())
        q.offer(byteArrayOf(1))
        q.offer(byteArrayOf(2, 2))
        q.offer(byteArrayOf(3, 3, 3))
        assertEquals(3, q.size)
        assertEquals(6, q.queuedBytes)
        assertArrayEquals(byteArrayOf(1), q.peek())
        assertEquals(3, q.size, "peek does not remove")
        assertArrayEquals(byteArrayOf(1), q.poll())
        assertArrayEquals(byteArrayOf(2, 2), q.poll())
        assertEquals(3, q.queuedBytes)
        assertArrayEquals(byteArrayOf(3, 3, 3), q.poll())
        assertTrue(q.isEmpty)
        assertEquals(0, q.queuedBytes)
    }

    @Test
    fun unitLimitRejectsWithoutChangingTheQueue() {
        val q = BoundedUnitQueue(maxUnits = 2, maxBytes = 100)
        q.offer(byteArrayOf(1))
        q.offer(byteArrayOf(2))
        assertThrows(TransportOverflowException::class.java) { q.offer(byteArrayOf(3)) }
        assertEquals(2, q.size)
        assertEquals(2, q.queuedBytes)
        q.poll()
        q.offer(byteArrayOf(3))
        assertArrayEquals(byteArrayOf(2), q.poll())
        assertArrayEquals(byteArrayOf(3), q.poll())
    }

    @Test
    fun byteLimitRejectsWithoutChangingTheQueue() {
        val q = BoundedUnitQueue(maxUnits = 10, maxBytes = 5)
        q.offer(byteArrayOf(1, 1, 1))
        assertThrows(TransportOverflowException::class.java) { q.offer(byteArrayOf(2, 2, 2)) }
        assertEquals(1, q.size)
        assertEquals(3, q.queuedBytes)
        q.offer(byteArrayOf(2, 2)) // exactly at the limit is allowed
        assertEquals(5, q.queuedBytes)
    }

    @Test
    fun orderSurvivesManyInterleavedOperations() {
        val q = BoundedUnitQueue(maxUnits = 50, maxBytes = 10_000)
        var next = 0
        var expect = 0
        fun unit(n: Int) = byteArrayOf((n and 0xFF).toByte(), (n shr 8 and 0xFF).toByte())
        for (round in 0 until 2_000) {
            repeat(round % 3 + 1) { if (q.size < 50) q.offer(unit(next++)) }
            repeat(round % 2 + 1) { q.poll()?.let { assertArrayEquals(unit(expect++), it) } }
        }
        while (true) {
            val u = q.poll() ?: break
            assertArrayEquals(unit(expect++), u)
        }
        assertEquals(next, expect)
        assertEquals(0, q.queuedBytes)
    }

    @Test
    fun clearEmptiesEverythingAndLimitsMustBePositive() {
        val q = BoundedUnitQueue(maxUnits = 3, maxBytes = 30)
        q.offer(byteArrayOf(1))
        q.offer(byteArrayOf(2))
        q.clear()
        assertTrue(q.isEmpty)
        assertEquals(0, q.queuedBytes)
        q.offer(byteArrayOf(9))
        assertArrayEquals(byteArrayOf(9), q.poll())
        assertThrows(IllegalArgumentException::class.java) { BoundedUnitQueue(0, 1) }
        assertThrows(IllegalArgumentException::class.java) { BoundedUnitQueue(1, 0) }
    }
}
