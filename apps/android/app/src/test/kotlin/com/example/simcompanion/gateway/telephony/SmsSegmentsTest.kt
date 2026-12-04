// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/test/java/app/twotell/data/SmsPartsTest.kt
package com.example.simcompanion.gateway.telephony

import com.example.simcompanion.gateway.telephony.sms.SmsSegments
import com.example.simcompanion.gateway.telephony.sms.SmsSegments.Result
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The multipart combiner (spec §17 "Multipart"): the original's cases, plus persistence between callbacks. */
class SmsSegmentsTest {
    private fun SmsSegments.sent(part: Int, count: Int, err: Int?): Pair<SmsSegments, List<Result>> = onSent(part, count, err)

    @Test fun lastPartArrivingFirstDoesNotConfirmTheText() {
        var s = SmsSegments(3)
        s.sent(2, 3, null).let { (n, r) -> s = n; assertTrue(r.isEmpty()) }
        s.sent(0, 3, 7).let { (n, r) -> s = n; assertTrue(r.isEmpty()) }
        assertEquals(listOf(Result.SendFailed(7)), s.sent(1, 3, null).second)
    }

    @Test fun successfulTextWaitsForEveryDistinctPart() {
        var s = SmsSegments(2)
        s = s.sent(1, 2, null).also { assertTrue(it.second.isEmpty()) }.first
        s = s.sent(1, 2, null).also { assertTrue("duplicate segment", it.second.isEmpty()) }.first
        s = s.sent(0, 2, null).also { assertEquals(listOf(Result.Sent), it.second) }.first
        assertTrue(s.sent(0, 2, null).second.isEmpty())
    }

    @Test fun earlierFailureIsReportedWithItsActualError() {
        val s = SmsSegments(2).sent(0, 2, 4).first
        assertEquals(listOf(Result.SendFailed(4)), s.sent(1, 2, null).second)
    }

    @Test fun onlyTheFinalPartNeedsToReportDelivery() {
        var s = SmsSegments(2).sent(0, 2, null).first
        s = s.sent(1, 2, null).also { assertEquals(listOf(Result.Sent), it.second) }.first
        s = s.onDelivery(1, 2, null).also { assertEquals(listOf(Result.Delivered), it.second) }.first
        assertTrue(s.onDelivery(1, 2, null).second.isEmpty())
    }

    @Test fun earlyDeliveryIsReportedAfterSendSuccess() {
        var s = SmsSegments(2).sent(1, 2, null).first
        s = s.onDelivery(1, 2, null).also { assertTrue(it.second.isEmpty()) }.first
        assertEquals(listOf(Result.Sent, Result.Delivered), s.sent(0, 2, null).second)
    }

    @Test fun earlyDeliveryCannotHideSendFailure() {
        var s = SmsSegments(2).onDelivery(1, 2, null).first
        s = s.sent(1, 2, null).first
        s = s.sent(0, 2, 7).also { assertEquals(listOf(Result.SendFailed(7)), it.second) }.first
        assertTrue(s.onDelivery(1, 2, null).second.isEmpty())
    }

    @Test fun failedDeliveryReportsItsOwnError() {
        val s = SmsSegments(1).sent(0, 1, null).first
        assertEquals(listOf(Result.DeliveryFailed(5)), s.onDelivery(0, 1, 5).second)
    }

    @Test fun anEarlierSegmentsDeliveryErrorIsKept() {
        var s = SmsSegments(2).sent(0, 2, null).first.sent(1, 2, null).first
        s = s.onDelivery(0, 2, 70).first
        assertEquals(listOf(Result.DeliveryFailed(70)), s.onDelivery(1, 2, null).second)
    }

    @Test fun singlePartAndInvalidMetadata() {
        val s = SmsSegments(1)
        assertTrue(s.sent(0, 0, null).second.isEmpty())
        assertTrue(s.sent(-1, 1, null).second.isEmpty())
        assertTrue(s.sent(1, 1, null).second.isEmpty())
        assertTrue("a different segment count is another send", s.sent(0, 2, null).second.isEmpty())
        assertEquals(listOf(Result.SendFailed(2)), s.sent(0, 1, 2).second)
    }

    @Test fun stateSurvivesEncodingBetweenCallbacks() {
        var s = SmsSegments(3)
        s = SmsSegments.decode(s.sent(2, 3, null).first.encode())!!
        s = SmsSegments.decode(s.onDelivery(2, 3, null).first.encode())!!
        s = SmsSegments.decode(s.sent(0, 3, 9).first.encode())!!
        assertEquals(listOf(Result.SendFailed(9)), s.sent(1, 3, null).second)
        val early = SmsSegments(2, receipt = Result.DeliveryFailed(64), earlierDeliveryError = 3, sent = mapOf(0 to null, 1 to 5))
        assertEquals(early, SmsSegments.decode(early.encode()))
        assertNull(SmsSegments.decode("nonsense"))
        assertNull(SmsSegments.decode(null))
    }
}
