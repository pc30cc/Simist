package com.example.simcompanion.gateway.command

import android.content.Context
import android.os.SystemClock
import com.example.simcompanion.gateway.pairing.GatewayPairing
import com.example.simcompanion.gateway.telephony.TelephonyGraph
import com.example.simcompanion.gateway.telephony.calllog.CallLogEntry
import com.example.simcompanion.gateway.telephony.common.PrefsKeyValueStore
import com.example.simcompanion.gateway.telephony.contacts.ContactIdSalt
import com.example.simcompanion.gateway.telephony.contacts.ContactRecord
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.telephonyGraph
import com.example.simcompanion.protocol.PairingState
import java.security.SecureRandom

/**
 * Builds the one [CommandRouter] of the process over the telephony graph (WS-T) and the gateway's pairing. Only the
 * stored pairing's sessions get it (LinkTestController passes it only when the session authenticates with the
 * pairing's keyring); debug fixture keys and unauthenticated sessions never do.
 *
 * Local data (spec §18): SharedPreferences `commands` (epoch id + the pinned key's SHA-256, SIM references, event
 * sequence) — no number, text or key. Backup and device transfer are excluded by `data_extraction_rules.xml`. Unpair
 * removes it ([forgetPairing]).
 */
object CommandHost {
    private const val PREFS = "commands"

    @Volatile
    private var router: CommandRouter? = null

    fun router(context: Context, pairing: () -> GatewayPairing?): CommandRouter =
        router ?: synchronized(this) { router ?: build(context.applicationContext, pairing).also { router = it } }

    /**
     * Unpair (GatewayPairing, action FORGET_PEER; main thread), after the pinned key is dropped, so the router already
     * finds no pairing (PRIVACY_DATA_MAP RG3, RG18):
     * - the authorization epoch (with the former iPhone key's SHA-256) and every epoch's SIM references and event
     *   sequence are removed now, not at the next pairing;
     * - the SMS observer's cursor moves to the provider's newest row ([SmsObserver.rebase]), so SMS received while no
     *   pairing exists never reach a later pairing as live events. A row a session still open reports meanwhile is
     *   dropped by the router (no pairing);
     * - the salt of the contacts' opaque ids is deleted ([ContactIdSalt.forget]), so a later pairing gets ids that cannot
     *   be linked to this one's (D22, MESSAGES.md §5.3 "Contact identity").
     * Each step runs even if the others fail; a failure is logged by its class name only.
     */
    fun forgetPairing(context: Context) {
        val app = context.applicationContext
        runCatching { AuthorizationEpochs(store(app), { bytes(16) }, AndroidCommandLog()).revoke() }
            .onFailure { failed("epoch not revoked", it) }
        runCatching { app.telephonyGraph().smsObserver.rebase() }
            .onFailure { failed("SMS cursor not moved", it) }
        runCatching { app.telephonyGraph().contactIdSalt.forget() }
            .onFailure { failed("contact id salt not deleted", it) }
    }

    private fun failed(what: String, t: Throwable) =
        android.util.Log.i(AndroidCommandLog.TAG, "unpair: $what: ${t.javaClass.simpleName}")

    private fun store(app: Context) = PrefsKeyValueStore(app.getSharedPreferences(PREFS, Context.MODE_PRIVATE))
    private val rng = SecureRandom()
    private val bytes = { n: Int -> ByteArray(n).also(rng::nextBytes) }

    /** What the pairing says about the current session's authority (read on the link thread). */
    fun authorization(p: GatewayPairing?): PairingAuthorization {
        if (p == null) return PairingAuthorization.None
        val peer = p.keyring.pinnedPeer
        return when (p.ui.value.state) {
            PairingState.PAIRED -> if (peer != null) PairingAuthorization.Authorized(sha256Hex(peer)) else PairingAuthorization.None
            PairingState.PENDING_LOCAL_CONSENT -> if (peer != null) PairingAuthorization.Pending else PairingAuthorization.None
            else -> PairingAuthorization.None
        }
    }

    private fun build(app: Context, pairing: () -> GatewayPairing?): CommandRouter {
        val g = app.telephonyGraph()
        val store = store(app)
        val log = AndroidCommandLog()
        return CommandRouter(
            calls = g.callCommands, registry = g.callRegistry, missed = g.missedCalls, sms = g.smsSender, ussd = g.ussd,
            journal = g.journal, access = g.access, data = AndroidGatewayData(g),
            authorization = { authorization(pairing()) },
            epochs = AuthorizationEpochs(store, { bytes(16) }, log),
            simRefs = SimRefs(store, bytes), callRefs = CallRefs(bytes), events = EventSequence(store),
            monotonicMs = SystemClock::elapsedRealtime, wallMs = System::currentTimeMillis,
            scheduler = g.scheduler, log = log,
        )
    }
}

/** [GatewayData] over the WS-T readers and observers. */
class AndroidGatewayData(private val g: TelephonyGraph) : GatewayData {
    override fun deviceStatus(): DeviceStatus? = runCatching { g.deviceStatus.snapshot() }.getOrNull()
    override fun smsAfter(afterId: Long, limit: Int, minDateMs: Long): List<SmsMessage> =
        g.smsReader.after(afterId.coerceAtLeast(0), limit, minDateMs)
    override fun smsIds(): List<Long>? = g.smsReader.allIds()
    override fun callLogAfter(afterId: Long, limit: Int, minDateMs: Long): List<CallLogEntry> =
        g.callLog.after(afterId.coerceAtLeast(0), limit, minDateMs)
    override fun callLogNewest(limit: Int, minDateMs: Long, maxId: Long?): List<CallLogEntry> =
        g.callLog.since(0, limit, minDateMs, upToId = maxId)
    override fun callLogMaxId(): Long? = g.callLog.maxId()
    override fun callLogIds(): List<Long>? = g.callLog.allIds()
    override fun contacts(epoch: String): List<ContactRecord>? = g.contacts.all(epoch).also { observeLater() }
    override fun contactsVersion(): String = g.contacts.version()
    override fun ussdConsent(): Boolean = g.ussdConsent
    override fun smsEventsFromNow() = g.smsObserver.rebase()

    @Volatile private var sink: GatewayData.Sink? = null

    override fun subscribe(sink: GatewayData.Sink) {
        this.sink = sink
        g.smsObserver.onNew = sink::onSms
        runCatching { g.smsObserver.start() }
        runCatching { g.smsObserver.poll() } // what arrived while no session was up (the cursor did not move)
        observeLater()
        g.deviceStatus.onChange = {
            observeLater() // a permission granted since the subscription (the status lists the grants)
            sink.onDeviceStatusChanged()
        }
    }

    /**
     * Registers the call-log and contacts observers that are not registered yet: a registration refused without the
     * permission is tried again when the device status changes and at each contacts read.
     */
    private fun observeLater() {
        val s = sink ?: return
        runCatching { g.callLog.observe({ s.onCallLogChanged() }) } // a no-op once registered
        runCatching { g.contacts.observe({ s.onContactsChanged() }) }
    }

    override fun unsubscribe() {
        sink = null
        g.smsObserver.onNew = null
        runCatching { g.smsObserver.stop() }
        runCatching { g.callLog.stop() }
        runCatching { g.contacts.stop() }
        g.deviceStatus.onChange = null
    }
}
