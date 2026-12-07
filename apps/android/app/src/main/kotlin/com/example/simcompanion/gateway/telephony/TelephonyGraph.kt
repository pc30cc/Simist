package com.example.simcompanion.gateway.telephony

import android.app.Application
import android.content.Context
import com.example.simcompanion.gateway.telephony.calllog.CallLogReader
import com.example.simcompanion.gateway.telephony.calls.AndroidCallPlacer
import com.example.simcompanion.gateway.telephony.calls.AndroidEmergencyNumbers
import com.example.simcompanion.gateway.telephony.calls.AndroidSystemBlockedNumbers
import com.example.simcompanion.gateway.telephony.calls.BlockList
import com.example.simcompanion.gateway.telephony.calls.CallCommandExecutor
import com.example.simcompanion.gateway.telephony.calls.CallNotifications
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.MissedCallTracker
import com.example.simcompanion.gateway.telephony.common.AndroidAccessStatus
import com.example.simcompanion.gateway.telephony.common.AndroidTelephonyClock
import com.example.simcompanion.gateway.telephony.common.AndroidTelephonyLog
import com.example.simcompanion.gateway.telephony.common.HandlerScheduler
import com.example.simcompanion.gateway.telephony.common.PrefsKeyValueStore
import com.example.simcompanion.gateway.telephony.contacts.ContactIdSalt
import com.example.simcompanion.gateway.telephony.contacts.ContactIds
import com.example.simcompanion.gateway.telephony.contacts.ContactsReader
import com.example.simcompanion.gateway.telephony.device.AndroidDeviceStatus
import com.example.simcompanion.gateway.telephony.device.AndroidSimDirectory
import com.example.simcompanion.gateway.telephony.journal.FileJournalStore
import com.example.simcompanion.gateway.telephony.journal.IntentFingerprinter
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.sms.AndroidSmsTransport
import com.example.simcompanion.gateway.telephony.sms.SmsObserver
import com.example.simcompanion.gateway.telephony.sms.SmsProviderReader
import com.example.simcompanion.gateway.telephony.sms.SmsSendExecutor
import com.example.simcompanion.gateway.telephony.sms.SmsWriter
import com.example.simcompanion.gateway.telephony.ussd.AndroidUssdTransport
import com.example.simcompanion.gateway.telephony.ussd.UssdExecutor
import java.io.File
import java.util.UUID

/**
 * The telephony layer's composition root: every adapter gets its dependencies here, through its constructor (the
 * original used process-wide `object`s). One graph per process, owned by the [Application]; Android components
 * reach it with [telephonyGraph]. Building it starts nothing that needs a permission: watchers start in [start].
 *
 * Not wired to the link yet: WS-P's message catalogue maps its wire messages onto [callCommands], [smsSender],
 * [ussd], [smsObserver], [callRegistry] observers, [contacts], [callLog] and [deviceStatus].
 */
class TelephonyGraph(context: Context) {
    private val app = context.applicationContext
    private val dir = File(app.noBackupFilesDir, "telephony")
    private val prefs = PrefsKeyValueStore(app.getSharedPreferences("telephony", Context.MODE_PRIVATE))

    val log = AndroidTelephonyLog()
    val clock = AndroidTelephonyClock(app)
    val scheduler = HandlerScheduler()
    val access = AndroidAccessStatus(app)
    val sims = AndroidSimDirectory(app)

    /** An unreadable or unwritable journal marks itself unavailable; commands are then refused, the app keeps running. */
    val journal = OperationJournal(FileJournalStore(File(dir, "journal.tj1")), clock, log).also {
        runCatching { it.recover(); it.prune() }
    }

    /** A key that cannot be stored is replaced by an in-memory one: earlier ids then mismatch and are refused (safe). */
    private val fingerprints = runCatching { IntentFingerprinter.fromFile(File(dir, "fingerprint.key")) }
        .getOrElse { IntentFingerprinter(ByteArray(32).also(java.security.SecureRandom()::nextBytes)) }

    val callRegistry = CallRegistry({ UUID.randomUUID().toString() }, log)
    val callCommands = CallCommandExecutor(callRegistry, journal, fingerprints, access, sims,
        AndroidCallPlacer(app, sims), AndroidEmergencyNumbers(app), scheduler, clock, log)
    val callNotifications = CallNotifications(app, log)
    val missedCalls = MissedCallTracker().also { callRegistry.addObserver(it) }
    val blockList = BlockList(AndroidSystemBlockedNumbers(app), prefs, log)

    val smsReader = SmsProviderReader(app.contentResolver, log)
    val smsObserver = SmsObserver(smsReader, app.contentResolver, prefs, log)
    val smsWriter = SmsWriter(app.contentResolver, smsReader, access, log)
    val smsSender = SmsSendExecutor(journal, fingerprints, access, sims, AndroidSmsTransport(app), scheduler, clock, log)

    /** The salt of the contacts' opaque wire ids (no backup; Unpair deletes it: CommandHost.forgetPairing). */
    val contactIdSalt = ContactIdSalt(File(dir, ContactIdSalt.FILE_NAME))
    val contacts = ContactsReader(app.contentResolver, log, ContactIds(contactIdSalt::get))
    val callLog = CallLogReader(app.contentResolver, sims::subForCallLogAccountId, log)
    val deviceStatus = AndroidDeviceStatus(app, sims, access, log)

    /** USSD needs its own consent (spec §16); there is no consent screen yet, so it stays refused (CONSENT_REQUIRED). */
    @Volatile
    var ussdConsent: Boolean = false
    val ussd = UssdExecutor(journal, fingerprints, access, sims, AndroidUssdTransport(app), scheduler, log, { ussdConsent })

    /** Re-arms deadlines left by a previous process and starts the observers that have their permission. */
    fun start() {
        callCommands.resume()
        smsSender.resume()
        callNotifications.ensureChannels()
        deviceStatus.watch()
    }

    /** Implemented by the Application. */
    interface Provider {
        val telephonyGraph: TelephonyGraph
    }
}

/** The process's telephony graph. */
fun Context.telephonyGraph(): TelephonyGraph = (applicationContext as TelephonyGraph.Provider).telephonyGraph

/**
 * The gateway's Application: holds the telephony graph, built on first use (so a process started for the BLE link
 * or the diagnostics screen does not touch telephony until something asks for it).
 */
class TelephonyApplication : Application(), TelephonyGraph.Provider {
    override val telephonyGraph: TelephonyGraph by lazy { TelephonyGraph(this).also { it.start() } }
}
