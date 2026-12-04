// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/data/SmsRepo.kt
package com.example.simcompanion.gateway.telephony.sms

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import androidx.core.net.toUri
import android.telephony.SmsManager
import android.telephony.SmsMessage as PlatformSmsMessage
import com.example.simcompanion.gateway.telephony.telephonyGraph

/**
 * SmsManager for one subscription (`createForSubscriptionId`, API 31+; the original's pre-31 branches are gone).
 * Each segment gets its own sent and delivery PendingIntent; a distinct data URI keeps them from replacing each other.
 */
class AndroidSmsTransport(private val context: Context) : SmsTransport {
    private fun manager(sub: Int): SmsManager =
        (context.getSystemService(SmsManager::class.java) ?: throw IllegalStateException("no SmsManager"))
            .createForSubscriptionId(sub)

    override fun divide(subscriptionId: Int, body: String): List<String> = manager(subscriptionId).divideMessage(body)

    override fun send(subscriptionId: Int, destination: String, parts: List<String>, requestCode: Int) {
        val sent = ArrayList<PendingIntent>()
        val delivered = ArrayList<PendingIntent>()
        for (i in parts.indices) {
            sent += intent(requestCode, i, parts.size, SmsStatusReceiver.ACTION_SENT, PendingIntent.FLAG_IMMUTABLE)
            // Mutable (explicit component): the platform fills in the status report PDU, which an immutable intent drops.
            delivered += intent(requestCode, i, parts.size, SmsStatusReceiver.ACTION_DELIVERED, PendingIntent.FLAG_MUTABLE)
        }
        manager(subscriptionId).sendMultipartTextMessage(destination, null, ArrayList(parts), sent, delivered)
    }

    private fun intent(rc: Int, part: Int, count: Int, action: String, mutability: Int): PendingIntent {
        val i = Intent(context, SmsStatusReceiver::class.java).setAction(action)
            .setData("sc-sms://$rc/$part/$action".toUri())
            .putExtra(SmsStatusReceiver.EXTRA_RC, rc).putExtra(SmsStatusReceiver.EXTRA_PART, part)
            .putExtra(SmsStatusReceiver.EXTRA_COUNT, count)
        return PendingIntent.getBroadcast(context, rc, i, mutability or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}

/** Sent and delivery callbacks of this app's own sends (not exported). */
class SmsStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val rc = intent.getIntExtra(EXTRA_RC, -1)
        val part = intent.getIntExtra(EXTRA_PART, -1)
        val count = intent.getIntExtra(EXTRA_COUNT, 0)
        if (rc < 0 || part !in 0 until count) return
        val sender = context.applicationContext.telephonyGraph().smsSender
        when (intent.action) {
            ACTION_SENT -> sender.onSent(rc, part, count, resultCode.takeUnless { it == Activity.RESULT_OK })
            ACTION_DELIVERED -> {
                val status = runCatching {
                    val pdu = intent.getByteArrayExtra("pdu") ?: return@runCatching null
                    PlatformSmsMessage.createFromPdu(pdu, intent.getStringExtra("format"))?.status
                }.getOrNull()
                sender.onDelivery(rc, part, count, DeliveryStatus.classify(status))
            }
        }
    }

    companion object {
        const val ACTION_SENT = "com.example.simcompanion.gateway.telephony.SMS_SENT"
        const val ACTION_DELIVERED = "com.example.simcompanion.gateway.telephony.SMS_DELIVERED"
        const val EXTRA_RC = "rc"
        const val EXTRA_PART = "part"
        const val EXTRA_COUNT = "count"
    }
}

/**
 * SMS_RECEIVED (RECEIVE_SMS): wakes the process for a new message and polls the provider shortly after, because the
 * default SMS app stores the message after the broadcast. The message is read from the provider, never from the
 * broadcast's PDUs, and nothing is aborted or consumed.
 */
class SmsReceivedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        val observer = context.applicationContext.telephonyGraph().smsObserver
        val pending = goAsync()
        Thread {
            try {
                Thread.sleep(PROVIDER_LAG_MILLIS)
                runCatching { observer.poll() }
            } finally {
                pending.finish()
            }
        }.start()
    }

    companion object {
        const val PROVIDER_LAG_MILLIS = 1500L
    }
}
