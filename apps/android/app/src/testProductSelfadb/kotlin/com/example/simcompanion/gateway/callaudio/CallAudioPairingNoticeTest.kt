package com.example.simcompanion.gateway.callaudio

import android.app.Notification
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.os.Bundle
import androidx.core.app.NotificationCompat
import androidx.core.app.RemoteInput
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf

/**
 * The pairing code's notification and its receiver (S5-d): the reply box reaches only this app's receiver, declared
 * not exported in the route's manifest; a code that is not six digits is answered at once without building the route.
 */
@RunWith(RobolectricTestRunner::class)
class CallAudioPairingNoticeTest {
    private val app get() = RuntimeEnvironment.getApplication()

    private fun s(id: Int) = app.getString(id)

    private fun posted(): Notification {
        val manager = app.getSystemService(NotificationManager::class.java)
        return shadowOf(manager).allNotifications.single()
    }

    private fun text(n: Notification) = n.extras.getCharSequence(Notification.EXTRA_TEXT).toString()

    @Test
    fun `the code notification has one reply box whose answer reaches only our receiver`() {
        CallAudioPairingNotice.ask(app)
        val n = posted()
        assertEquals(CallAudioPairingNotice.CHANNEL, n.channelId)
        assertEquals(s(R.string.callaudio_notice_title), n.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals(s(R.string.callaudio_notice_body), text(n))
        val action = n.actions.single()
        assertEquals(CallAudioPairingNotice.KEY_CODE, action.remoteInputs.single().resultKey)
        val sent = shadowOf(action.actionIntent)
        assertTrue(sent.isBroadcast)
        assertEquals(ComponentName(app, CallAudioPairingReceiver::class.java), sent.savedIntent.component)
        assertTrue("mutable, so Android can add the typed code", sent.flags and android.app.PendingIntent.FLAG_MUTABLE != 0)
        assertEquals(Notification.VISIBILITY_PRIVATE, n.visibility)
    }

    @Test
    fun `the receiver is declared and not exported`() {
        val info = app.packageManager.getReceiverInfo(ComponentName(app, CallAudioPairingReceiver::class.java), 0)
        assertFalse(info.exported)
    }

    @Test
    fun `a reply that is not six digits is answered at once and the route is never built`() {
        val intent = Intent().setClass(app, CallAudioPairingReceiver::class.java)
        val input = RemoteInput.Builder(CallAudioPairingNotice.KEY_CODE).build()
        RemoteInput.addResultsToIntent(arrayOf(input), intent, Bundle().apply { putCharSequence(CallAudioPairingNotice.KEY_CODE, "12a456") })
        CallAudioPairingReceiver().onReceive(app, intent)
        val n = posted()
        assertEquals(s(R.string.callaudio_pair_bad_code), text(n))
        assertEquals("the reply box is offered again", 1, n.actions.size)
        assertNull("no route was built for it", FlavorCallAudioPorts.current())
    }

    @Test
    fun `a pairing that went through says to open the app, with no reply box, and goes when tapped`() {
        CallAudioPairingNotice.answer(app, SelfAdbClient.PairResult.Paired)
        val n = posted()
        assertEquals(s(R.string.callaudio_notice_paired_title), n.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals(s(R.string.callaudio_notice_paired_body), text(n))
        assertNull(n.actions)
        assertTrue(n.flags and Notification.FLAG_AUTO_CANCEL != 0)
    }

    @Test
    fun `a wrong code says so and offers the reply box again`() {
        CallAudioPairingNotice.answer(app, SelfAdbClient.PairResult.WrongCode)
        val n = posted()
        assertEquals(s(R.string.callaudio_pair_wrong_code), text(n))
        assertEquals(1, n.actions.size)
        assertEquals(NotificationCompat.CATEGORY_STATUS, n.category)
    }
}
