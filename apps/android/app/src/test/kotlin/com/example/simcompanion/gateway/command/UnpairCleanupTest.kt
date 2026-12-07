package com.example.simcompanion.gateway.command

import android.content.ContentValues
import android.content.Context
import android.provider.Telephony
import com.example.simcompanion.gateway.telephony.FakeSmsProvider
import com.example.simcompanion.gateway.telephony.Synthetic
import com.example.simcompanion.gateway.telephony.contacts.ContactIdSalt
import com.example.simcompanion.gateway.telephony.sms.SmsObserver
import com.example.simcompanion.gateway.telephony.telephonyGraph
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import java.io.File

/**
 * Unpair's cleanup ([CommandHost.forgetPairing], called by GatewayPairing at FORGET_PEER) over the app's real
 * SharedPreferences and the telephony graph's SMS observer on a fake provider, and the contacts' id salt (Robolectric;
 * PRIVACY_DATA_MAP RG3, RG18, G26).
 * Host-tested only; synthetic rows.
 */
@RunWith(RobolectricTestRunner::class)
class UnpairCleanupTest {
    private val app = RuntimeEnvironment.getApplication()
    private val sms = Robolectric.setupContentProvider(FakeSmsProvider::class.java, "sms")

    private fun row(body: String) = sms.db.insert("sms", null, ContentValues().apply {
        put("thread_id", 1); put("address", Synthetic.NUMBER_A); put("body", body); put("date", 1_000)
        put("type", Telephony.Sms.MESSAGE_TYPE_INBOX); put("read", 0); put("seen", 0); put("sub_id", Synthetic.SUB_A)
    })

    @Test fun unpairRemovesTheEpochDataAndMovesTheSmsCursor() {
        val commands = app.getSharedPreferences("commands", Context.MODE_PRIVATE)
        val epoch = "ab".repeat(16)
        val older = "cd".repeat(16)
        commands.edit()
            .putStringSet(AuthorizationEpochs.KEY, setOf("$epoch:${"ef".repeat(32)}"))
            .putStringSet(SimRefs.keyFor(epoch), setOf("1:00112233445566778899aabb"))
            .putLong(EventSequence.keyFor(epoch), 5)
            .putLong(EventSequence.keyFor(older), 9)
            .putStringSet(EventSequence.contactsKeyFor(epoch), setOf("0123456789abcdef"))
            .putLong("unrelated_setting", 1)
            .commit()
        val reported = row("reported while paired")
        row("received after the unpair 1")
        val newest = row("received after the unpair 2")
        val telephony = app.getSharedPreferences("telephony", Context.MODE_PRIVATE)
        telephony.edit().putLong(SmsObserver.KEY_CURSOR, reported).commit()
        val salt = File(File(app.noBackupFilesDir, "telephony"), ContactIdSalt.FILE_NAME)
        val before = app.telephonyGraph().contactIdSalt.get()
        assertTrue("the contacts' id salt is in no-backup storage", salt.exists())

        CommandHost.forgetPairing(app)

        assertEquals("the epoch, the key's hash and every epoch's data are gone", setOf("unrelated_setting"), commands.all.keys)
        assertFalse("the contacts' id salt is gone (ids of a later pairing are unlinkable)", salt.exists())
        assertFalse(before.contentEquals(app.telephonyGraph().contactIdSalt.get()))
        assertEquals("the SMS on the phone now are never reported to a later pairing", newest,
            telephony.getLong(SmsObserver.KEY_CURSOR, -1))
    }

    @Test fun unpairWithAnUnreadableProviderLeavesTheCursorUnknownNeverOld() {
        val reported = row("reported while paired")
        row("received after the unpair")
        val telephony = app.getSharedPreferences("telephony", Context.MODE_PRIVATE)
        telephony.edit().putLong(SmsObserver.KEY_CURSOR, reported).commit()
        sms.denyReads = true

        CommandHost.forgetPairing(app)

        assertEquals(-1L, telephony.getLong(SmsObserver.KEY_CURSOR, -1))
        assertTrue("the boundary's time is kept: only SMS dated after it can be reported later",
            telephony.getLong(SmsObserver.KEY_FLOOR, 0) > 0)
    }

    @Test fun aNewPairingsBoundaryMovesTheAppsSmsCursor() {
        // The router's call at a new pairing's first authorized session, over the app's real telephony graph.
        val reported = row("reported to an earlier pairing")
        val newest = row("received before the new pairing")
        val telephony = app.getSharedPreferences("telephony", Context.MODE_PRIVATE)
        telephony.edit().putLong(SmsObserver.KEY_CURSOR, reported).commit()
        val data = AndroidGatewayData(app.telephonyGraph())

        data.smsEventsFromNow()

        assertEquals(newest, telephony.getLong(SmsObserver.KEY_CURSOR, -1))
        assertTrue(telephony.getLong(SmsObserver.KEY_FLOOR, 0) > 0)
        sms.denyReads = true
        data.smsEventsFromNow()
        assertEquals("unreadable: unknown, never the old cursor", -1L, telephony.getLong(SmsObserver.KEY_CURSOR, 0))
    }
}
