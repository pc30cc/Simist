package com.example.simcompanion.gateway.command

import android.content.ContentValues
import android.provider.CallLog
import android.provider.Telephony
import com.example.simcompanion.gateway.telephony.FakeCallLogProvider
import com.example.simcompanion.gateway.telephony.FakeSmsProvider
import com.example.simcompanion.gateway.telephony.Synthetic
import com.example.simcompanion.gateway.telephony.TelephonyGraph
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/**
 * [AndroidGatewayData] over the real WS-T readers and fake providers (Robolectric, in-memory SQLite): the sync window
 * reaches the provider queries. Host-tested only; synthetic rows.
 */
@RunWith(RobolectricTestRunner::class)
class AndroidGatewayDataTest {
    private val sms = Robolectric.setupContentProvider(FakeSmsProvider::class.java, "sms")
    private val calls = Robolectric.setupContentProvider(FakeCallLogProvider::class.java, CallLog.AUTHORITY)
    private val data = AndroidGatewayData(TelephonyGraph(RuntimeEnvironment.getApplication()))

    private fun sms(date: Long) = sms.db.insert("sms", null, ContentValues().apply {
        put("thread_id", 1); put("address", Synthetic.NUMBER_A); put("body", Synthetic.BODY); put("date", date)
        put("type", Telephony.Sms.MESSAGE_TYPE_INBOX); put("read", 0); put("seen", 0); put("sub_id", Synthetic.SUB_A)
    })

    private fun call(date: Long) = calls.db.insert("calls", null, ContentValues().apply {
        put("number", Synthetic.NUMBER_B); put("name", null as String?); put("date", date); put("duration", 5)
        put("type", CallLog.Calls.INCOMING_TYPE); put("subscription_id", null as String?)
    })

    @Test fun smsReadsCarryTheWindowIntoTheProviderQuery() {
        val o1 = sms(100)
        val o2 = sms(200)
        val n1 = sms(5_000)
        val n2 = sms(6_000)
        assertEquals(listOf(n1, n2), data.smsAfter(0, 2, minDateMs = 5_000).map { it.providerId })
        assertEquals("_id > ? AND date >= ?", sms.lastSelection)
        assertEquals(listOf("0", "5000"), sms.lastArgs)
        assertEquals(listOf(o1, o2), data.smsAfter(-1, 2, minDateMs = 0).map { it.providerId })
        assertEquals(listOf("0"), sms.lastArgs)
    }

    @Test fun callLogReadsCarryTheWindowIntoTheProviderQuery() {
        val n1 = call(5_000)
        val n2 = call(5_100)
        val n3 = call(5_200)
        val o1 = call(100)
        assertEquals("recent calls: the newest rows inside the window", listOf(n2, n3),
            data.callLogNewest(2, minDateMs = 5_000, maxId = null).map { it.providerId })
        assertEquals("date >= ?", calls.lastSelection)
        assertEquals("read up to the highest id seen before", listOf(n1, n2),
            data.callLogNewest(2, minDateMs = 5_000, maxId = n2).map { it.providerId })
        assertEquals("_id <= ? AND date >= ?", calls.lastSelection)
        assertEquals(listOf(n2.toString(), "5000"), calls.lastArgs)
        assertEquals("the highest id, whatever its date", o1, data.callLogMaxId())
        assertEquals("after id 0: from the first row, oldest first", listOf(n1, n2),
            data.callLogAfter(0, 2, minDateMs = 5_000).map { it.providerId })
        assertEquals("_id > ? AND date >= ?", calls.lastSelection)
        assertEquals(listOf("0", "5000"), calls.lastArgs)
        assertEquals(listOf(n3), data.callLogAfter(n2, 5, minDateMs = 5_000).map { it.providerId })
        assertEquals(listOf(n3, o1), data.callLogAfter(n2, 5, minDateMs = 0).map { it.providerId })
        assertEquals("_id > ?", calls.lastSelection)
        assertEquals(listOf(n3, o1), data.callLogNewest(2, minDateMs = 0, maxId = null).map { it.providerId })
        assertEquals(null, calls.lastSelection)
        calls.db.delete("calls", null, null)
        assertEquals("an empty call log", 0L, data.callLogMaxId())
    }
}
