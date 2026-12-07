package com.example.simcompanion.gateway.command

import com.example.simcompanion.gateway.telephony.calllog.CallLogEntry
import com.example.simcompanion.gateway.telephony.calls.CallCommand
import com.example.simcompanion.gateway.telephony.calls.CallCommandExecutor
import com.example.simcompanion.gateway.telephony.calls.CallObserver
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.MissedCall
import com.example.simcompanion.gateway.telephony.calls.MissedCallTracker
import com.example.simcompanion.gateway.telephony.common.AccessStatus
import com.example.simcompanion.gateway.telephony.common.Cancellable
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.common.TelephonyScheduler
import com.example.simcompanion.gateway.telephony.contacts.ContactRecord
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.journal.CommandContext
import com.example.simcompanion.gateway.telephony.journal.CommandResult
import com.example.simcompanion.gateway.telephony.journal.JournalEntry
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.journal.OperationKey
import com.example.simcompanion.gateway.telephony.journal.OperationKind
import com.example.simcompanion.gateway.telephony.journal.OperationState
import com.example.simcompanion.gateway.telephony.sms.SmsBox
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.sms.SmsSendCommand
import com.example.simcompanion.gateway.telephony.sms.SmsSendExecutor
import com.example.simcompanion.gateway.telephony.ussd.UssdExecutor
import com.example.simcompanion.gateway.telephony.ussd.UssdResult
import com.example.simcompanion.protocol.LinkFraming
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.v1.CallAction as WireCallAction
import com.example.simcompanion.protocol.v1.CallLogPage
import com.example.simcompanion.protocol.v1.CallSnapshot as WireCallSnapshot
import com.example.simcompanion.protocol.v1.CatalogueFeature
import com.example.simcompanion.protocol.v1.ContactsPage
import com.example.simcompanion.protocol.v1.DatasetChanged
import com.example.simcompanion.protocol.v1.DeviceStatus as WireDeviceStatus
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.ErrorCategory
import com.example.simcompanion.protocol.v1.ErrorCode
import com.example.simcompanion.protocol.v1.ErrorReport
import com.example.simcompanion.protocol.v1.IdRange
import com.example.simcompanion.protocol.v1.MissedCall as WireMissedCall
import com.example.simcompanion.protocol.v1.OperationKind as WireKind
import com.example.simcompanion.protocol.v1.OperationState as WireState
import com.example.simcompanion.protocol.v1.OperationUpdate
import com.example.simcompanion.protocol.v1.ReconcileResult
import com.example.simcompanion.protocol.v1.SimStatus as WireSimStatus
import com.example.simcompanion.protocol.v1.SmsEvent
import com.example.simcompanion.protocol.v1.SmsEventKind
import com.example.simcompanion.protocol.v1.SmsModifyAction
import com.example.simcompanion.protocol.v1.SmsPage
import com.example.simcompanion.protocol.v1.SyncDataset
import com.example.simcompanion.protocol.v1.UssdEndReason
import com.example.simcompanion.protocol.v1.UssdResponse
import com.example.simcompanion.protocol.v1.UssdSessionEnded
import com.google.protobuf.ByteString

/** Sends one envelope body on the session (`LinkDriver.send`); false when not sent. */
typealias EnvelopeSender = (LinkFraming.Channel, (Envelope.Builder) -> Unit) -> Boolean

/** What the gateway's LK1 session hands to the command layer (GatewayLinkSession). Calls come on the link thread. */
interface SessionCommands {
    /** [post] runs a task on the link thread; [send] is `LinkDriver.send`. Called once per session object. */
    fun attach(post: (() -> Unit) -> Unit, send: EnvelopeSender)
    fun onLinkState(state: LinkState)
    fun onReady(minor: Int, sendLimit: Long, authenticated: Boolean)

    /** A PAIRING session reached key confirmation: a new pairing, so a new authorization epoch. */
    fun onPairingConfirmed()

    /** True when the envelope is a catalogue body this layer consumed (executed, answered or refused). */
    fun onEnvelope(envelope: Envelope): Boolean
}

/** Reads and live changes of the gateway's data, for pages and events (Android: the WS-T readers). */
interface GatewayData {
    fun deviceStatus(): DeviceStatus?
    /**
     * SMS rows with id > [afterId] dated at or after [minDateMs] (0: no window), oldest first, at most [limit]. The
     * window is part of the read, before the limit (MESSAGES.md §5.3): rows outside it never take a place in the result.
     */
    fun smsAfter(afterId: Long, limit: Int, minDateMs: Long): List<SmsMessage>
    fun smsIds(): List<Long>?
    /**
     * Call-log rows with id > [afterId] dated at or after [minDateMs] (0: no window), oldest first, at most [limit]
     * (also for [afterId] 0: from the first row). The window is part of the read, before the limit, as for SMS.
     */
    fun callLogAfter(afterId: Long, limit: Int, minDateMs: Long): List<CallLogEntry>
    /**
     * The newest [limit] call-log rows dated at or after [minDateMs], oldest first (recent calls); window as above. With
     * [maxId] only rows with id ≤ it (null: no bound).
     */
    fun callLogNewest(limit: Int, minDateMs: Long, maxId: Long?): List<CallLogEntry>
    /** The highest call-log id, whatever its date; 0 when the call log is empty, null when unreadable. */
    fun callLogMaxId(): Long?
    fun callLogIds(): List<Long>?
    /**
     * Contacts with at least one phone number, their ids and revisions keyed for the pairing's [epoch]; null when the
     * provider refuses the read (never an empty book).
     */
    fun contacts(epoch: String): List<ContactRecord>?
    /** A version of the whole address book (ContactsReader.version); empty when it cannot be read. */
    fun contactsVersion(): String
    fun ussdConsent(): Boolean

    /**
     * A new pairing's first authorized session (PRIVACY_DATA_MAP RG18): the SMS on the phone now are its history, never
     * live events (the cursor sync lists them without notifying). Called before [subscribe], whose poll then reports
     * only what arrives after this point. The boundary is stored on disk when this returns (before the new epoch).
     */
    fun smsEventsFromNow()

    /**
     * Starts reporting to [sink]. What arrived while no session was subscribed may be reported before this returns, on
     * the calling thread (the router's link thread: those rows are sent at once); later rows come on other threads.
     */
    fun subscribe(sink: Sink)
    fun unsubscribe()

    interface Sink {
        fun onSms(message: SmsMessage)
        fun onCallLogChanged()
        /** The contacts provider reported a change (not debounced, not checked: the router does both). */
        fun onContactsChanged()
        fun onDeviceStatusChanged()
    }
}

/**
 * The gateway's command router (WS-C): maps catalogue envelopes accepted by `EnvelopeReceiver` (already validated by
 * `CatalogueValidator`) onto the WS-T executors and readers, and sends results and events back on the session.
 *
 * Authorization: nothing runs unless the session is authenticated, its negotiated minor is >= 1 and
 * [authorization] says it belongs to the stored pairing; the journal's peer is the pairing's current epoch
 * ([AuthorizationEpochs]). Freshness: [CommandPolicy.isFresh] on the session clock; a stale command reaches the
 * executor with `fresh = false` and is journaled as REFUSED (STALE_COMMAND), so a later copy of the same id answers the
 * same. The router never resends anything and never resubmits: every journaled outcome comes from the executors.
 *
 * Threading: every public method runs on the link thread. Listener callbacks from the telephony layer come on other
 * threads and are moved to the link thread with the attached `post`; the SMS rows of the subscription's first poll,
 * which runs on the link thread at activation, are sent there at once (`activating`).
 */
class CommandRouter(
    private val calls: CallCommandExecutor,
    private val registry: CallRegistry,
    missed: MissedCallTracker,
    private val sms: SmsSendExecutor,
    private val ussd: UssdExecutor,
    private val journal: OperationJournal,
    private val access: AccessStatus,
    private val data: GatewayData,
    private val authorization: () -> PairingAuthorization,
    private val epochs: AuthorizationEpochs,
    private val simRefs: SimRefs,
    private val callRefs: CallRefs,
    private val events: EventSequence,
    /** Monotonic milliseconds (the link clock). */
    private val monotonicMs: () -> Long,
    private val wallMs: () -> Long,
    private val scheduler: TelephonyScheduler,
    private val log: CommandLog,
    private val policy: CommandPolicy = CommandPolicy(),
) : SessionCommands {
    private var post: (() -> Unit) -> Unit = { }
    private var send: EnvelopeSender = { _, _ -> false }

    private var sessionStartMs: Long? = null
    private var ready = false
    private var authenticated = false
    private var minor = 0
    private var sendLimit = 0L
    private var active = false
    private var activationTries = 0
    private var subscribed = false
    /** Counts subscriptions: a row a poll read for an earlier one (posted late) is never sent in a later session. */
    private var subscription = 0
    private var statusRevision = 0L

    private class Watch(var lastRevision: Int, val since: Long)

    private val watched = LinkedHashMap<OperationKey, Watch>()
    private var tickArmed = false

    /** The pending debounce of contacts changes, and when its burst began (monotonic ms). */
    private var contactsSettle: Cancellable? = null
    private var contactsBurstMs: Long? = null

    /**
     * One contacts read kept for the pages of a fetch series (the iPhone's re-read asks for 50 at a time): the read, the
     * pairing epoch and address-book version it was made for, and when (monotonic ms). Used only while the version is
     * the same and for at most [CONTACTS_READ_KEEP_MS]; dropped after a last page, at the session's end and with the
     * epoch (Unpair). Names and numbers: memory only, never logged.
     */
    private class ContactsRead(val epoch: String, val version: String, val atMs: Long, val all: List<ContactRecord>)
    private var contactsRead: ContactsRead? = null

    init {
        registry.addObserver(CallObserver { s -> post { onCall(s) } })
        missed.addListener(object : MissedCallTracker.Listener {
            override fun onMissed(call: MissedCall) { post { reportMissed(call) } }
        })
        sms.addResultListener { post { flushWatched() } }
    }

    // ---- session lifecycle ----

    override fun attach(post: (() -> Unit) -> Unit, send: EnvelopeSender) {
        this.post = post
        this.send = send
    }

    override fun onLinkState(state: LinkState) {
        when (state) {
            LinkState.NEGOTIATING -> {
                end()
                sessionStartMs = monotonicMs()
            }
            LinkState.READY, LinkState.DEGRADED -> Unit
            else -> {
                end()
                sessionStartMs = null
            }
        }
    }

    override fun onReady(minor: Int, sendLimit: Long, authenticated: Boolean) {
        if (sessionStartMs == null) sessionStartMs = monotonicMs()
        this.ready = true
        this.authenticated = authenticated
        this.minor = minor
        this.sendLimit = sendLimit
        activationTries = 0
        tryActivate()
    }

    override fun onPairingConfirmed() {
        // The next Authorized answer binds a NEW epoch to the pinned key, even when the same iPhone paired again
        // (PAIRED is published on the main thread just after this, so it is not asked here).
        pairingConfirmedPending = true
    }

    private var pairingConfirmedPending = false

    /** The epoch when this session may run commands now, else null (and the epoch is revoked when no pairing exists). */
    private fun authorizedEpoch(): String? {
        if (!ready || !authenticated || minor < CATALOGUE_MINOR) return null
        val a = authorization()
        if (a !is PairingAuthorization.Authorized) {
            if (a == PairingAuthorization.None) epochs.revoke()
            return null
        }
        val epoch = (if (pairingConfirmedPending) null else epochs.matching(a.peerKeyHash)) ?: newEpoch(a.peerKeyHash)
        // Unpair runs on the main thread (CommandHost.forgetPairing revokes there): one that landed since the read above
        // finds no epoch, or this one was written after its revoke. Nothing runs, and the epoch goes again (RG3).
        if (authorization() != a) {
            epochs.revoke()
            return null
        }
        return epoch
    }

    /**
     * A new pairing's first authorized session: the SMS on the phone now are its history (RG18). The boundary comes
     * before the new epoch is stored, and it is on disk when [GatewayData.smsEventsFromNow] returns (its one write is
     * committed: KeyValueStore.putLongs), while the epoch is applied later. So a process that ends between the two, or
     * before the epoch reaches the disk, repeats the boundary at its next start (no epoch of this pairing found yet)
     * instead of skipping it, whatever other writes of either prefs file are queued.
     */
    private fun newEpoch(peerKeyHash: String): String {
        data.smsEventsFromNow()
        pairingConfirmedPending = false
        return epochs.beginPairing(peerKeyHash)
    }

    private fun tryActivate() {
        if (active || !ready) return
        val epoch = authorizedEpoch()
        if (epoch == null) {
            if (authenticated && minor >= CATALOGUE_MINOR && authorization() == PairingAuthorization.Pending &&
                activationTries++ < MAX_ACTIVATION_TRIES) {
                log.event(CommandEvent.AUTHORIZATION_PENDING)
                scheduler.schedule(ACTIVATION_RETRY_MS) { post { tryActivate() } }
            }
            return
        }
        active = true
        log.event(CommandEvent.SESSION_ACTIVE, LogField.num("minor", minor.toLong()))
        if (!subscribed) {
            subscribed = true
            activating = Thread.currentThread()
            try {
                data.subscribe(sinkFor(++subscription))
            } finally {
                activating = null
            }
        }
        sendDeviceStatus(null)
        sendCallSnapshot(null)
        checkContactsVersion() // contacts edited while no session ran (the observer needs one): told once, now
        flushWatched()
    }

    private fun end() {
        if (active) log.event(CommandEvent.SESSION_INACTIVE)
        active = false
        ready = false
        contactsSettle?.cancel()
        contactsSettle = null
        contactsBurstMs = null
        contactsRead = null
        if (subscribed) {
            subscribed = false
            data.unsubscribe()
        }
        // Every session change with no pairing, so also the session close that follows every Unpair (CLOSE_SESSION, on
        // this thread after the Unpair): an epoch or its data written by a command that raced the Unpair goes now (RG3).
        if (authorization() == PairingAuthorization.None) epochs.revoke()
    }

    /**
     * The link thread while [tryActivate] subscribes. The subscription's first poll runs there, inside
     * [GatewayData.subscribe]: its rows (what arrived while no session was active) are sent at once, so they leave before
     * the answer to any request the link handles after the Ready, also one in the Ready's own unit or queued behind it
     * (the iPhone sends its first requests at READY). Posted, they went out after those answers, where the iPhone's
     * opening rule (MESSAGES.md §5.3) no longer counts them as backlog. Rows from the observer's other threads are posted.
     */
    @Volatile
    private var activating: Thread? = null

    private fun sinkFor(s: Int) = object : GatewayData.Sink {
        override fun onSms(message: SmsMessage) {
            if (Thread.currentThread() === activating) {
                if (s == subscription) onNewSms(message)
            } else {
                post { if (s == subscription) onNewSms(message) }
            }
        }
        override fun onCallLogChanged() = post { sendDatasetChanged(SyncDataset.SYNC_DATASET_CALL_LOG) }
        override fun onContactsChanged() = post { if (s == subscription) contactsChanged() }
        override fun onDeviceStatusChanged() = post { if (active) sendDeviceStatus(null) }
    }

    // ---- inbound ----

    override fun onEnvelope(envelope: Envelope): Boolean {
        val case = envelope.bodyCase
        if (case !in HANDLED) return false
        // Re-checked for every command: the pairing may have been removed while the session lasted.
        val epoch = if (active) authorizedEpoch() else null
        if (epoch == null) {
            log.event(CommandEvent.UNAUTHORIZED_BODY, LogField.enum("body", case), LogField.flag("authenticated", authenticated))
            return true
        }
        when (case) {
            Envelope.BodyCase.STATUS_REQUEST -> {
                sendDeviceStatus(envelope.messageId)
                sendCallSnapshot(envelope.messageId)
            }
            Envelope.BodyCase.SMS_SEND -> onSmsSend(envelope, epoch)
            Envelope.BodyCase.SMS_MODIFY -> onSmsModify(envelope)
            Envelope.BodyCase.CALL_DIAL -> onCallDial(envelope, epoch)
            Envelope.BodyCase.CALL_COMMAND -> onCallCommand(envelope, epoch)
            Envelope.BodyCase.USSD_REQUEST -> onUssd(envelope, epoch)
            Envelope.BodyCase.SYNC_REQUEST -> onSync(envelope, epoch)
            Envelope.BodyCase.RECONCILE_REQUEST -> onReconcile(envelope, epoch)
            else -> return false
        }
        return true
    }

    private fun isFresh(e: Envelope): Boolean {
        val start = sessionStartMs ?: return false
        return policy.isFresh(e.sentSessionMs, e.ttlMs.toLong() and 0xffffffffL, monotonicMs() - start)
    }

    private fun context(e: Envelope, epoch: String) =
        CommandContext(AuthorizationEpochs.peerId(epoch), e.operationId.toByteArray().hex(), fresh = isFresh(e))

    /**
     * An operation id the journal already holds under another epoch (an earlier pairing) or another kind (another body
     * or call action) is refused before any executor sees it: an old pairing's operation never runs or replays in a new
     * one (PEER_UNPAIRED), and another intent under one id never runs (OPERATION_CONFLICT). Ids are 16 random bytes,
     * so a legitimate new operation never collides.
     */
    private fun foreignId(e: Envelope, ctx: CommandContext, kind: OperationKind): Boolean {
        val other = journal.all().firstOrNull {
            it.key.operationId == ctx.operationId && (it.key.peerId != ctx.peerId || it.key.kind != kind)
        } ?: return false
        val code = if (other.key.peerId != ctx.peerId) ErrorCode.ERROR_CODE_PEER_UNPAIRED else ErrorCode.ERROR_CODE_OPERATION_CONFLICT
        log.event(CommandEvent.CONFLICT, LogField.id("op", ctx.operationId), LogField.enum("kind", kind), LogField.enum("error", code))
        sendError(e, code, ErrorCategory.ERROR_CATEGORY_COMMAND)
        return true
    }

    private fun onSmsSend(e: Envelope, epoch: String) {
        val ctx = context(e, epoch)
        if (foreignId(e, ctx, OperationKind.SMS_SEND)) return
        val b = e.smsSend
        val sub = simRefs.subscriptionFor(epoch, b.simRef.toByteArray()) ?: UNKNOWN_SUBSCRIPTION
        answer(e, ctx, sms.execute(ctx, SmsSendCommand(b.destination, b.body, sub)))
    }

    private fun onCallDial(e: Envelope, epoch: String) {
        val ctx = context(e, epoch)
        if (foreignId(e, ctx, OperationKind.CALL_PLACE)) return
        val b = e.callDial
        val sub = simRefs.subscriptionFor(epoch, b.simRef.toByteArray()) ?: UNKNOWN_SUBSCRIPTION
        answer(e, ctx, calls.execute(ctx, CallCommand.Place(b.number, sub)))
    }

    private fun onCallCommand(e: Envelope, epoch: String) {
        val ctx = context(e, epoch)
        val b = e.callCommand
        // An unknown reference names no call: the executor refuses it (UNKNOWN_CALL), never "the only call".
        val callId = callRefs.callFor(b.callRef.toByteArray()) ?: ("unknown-ref:" + b.callRef.toByteArray().hex())
        val cmd = when (b.action) {
            WireCallAction.CALL_ACTION_ANSWER -> CallCommand.Answer(callId)
            WireCallAction.CALL_ACTION_REJECT -> CallCommand.Reject(callId)
            WireCallAction.CALL_ACTION_END -> CallCommand.End(callId)
            WireCallAction.CALL_ACTION_HOLD -> CallCommand.Hold(callId)
            WireCallAction.CALL_ACTION_UNHOLD -> CallCommand.Unhold(callId)
            WireCallAction.CALL_ACTION_DTMF -> {
                // One keypad digit per command (the executor plays one bounded tone); a string is refused, not split.
                if (b.dtmfDigits.length != 1) {
                    return refuseUnjournaled(e, WireKind.OPERATION_KIND_CALL_DTMF, ErrorCode.ERROR_CODE_INVALID_TARGET)
                }
                CallCommand.Dtmf(callId, b.dtmfDigits[0])
            }
            else -> return // binding enum: the validator already rejected unknown actions
        }
        val kind = CallCommandExecutor.kindOf(cmd)
        if (foreignId(e, ctx, kind)) return
        answer(e, ctx, calls.execute(ctx, cmd))
    }

    private fun onUssd(e: Envelope, epoch: String) {
        val ctx = context(e, epoch)
        if (foreignId(e, ctx, OperationKind.USSD)) return
        val b = e.ussdRequest
        val sub = simRefs.subscriptionFor(epoch, b.simRef.toByteArray()) ?: UNKNOWN_SUBSCRIPTION
        val caller = Thread.currentThread()
        var answered = false
        ussd.execute(ctx, b.code, sub) { r: UssdResult ->
            if (!answered && Thread.currentThread() === caller) {
                // Answered inside execute (refusal, replay, platform error): the command's own correlated update.
                answered = true
                answer(e, ctx, r.command)
                ussdFinished(r)
            } else {
                post { ussdFinished(r) }
            }
        }
        if (!answered) {
            answered = true
            val key = OperationKey(ctx.peerId, OperationKind.USSD, ctx.operationId)
            val entry = journal.get(key)
            if (entry == null) {
                sendError(e, ErrorCode.ERROR_CODE_STORE_UNAVAILABLE, ErrorCategory.ERROR_CATEGORY_PLATFORM)
            } else {
                log.event(CommandEvent.COMMAND, LogField.id("op", ctx.operationId), LogField.enum("kind", OperationKind.USSD),
                    LogField.enum("state", entry.state), LogField.flag("fresh", ctx.fresh))
                watch(key, if (sendUpdate(entry, e.messageId, duplicate = false)) revisionOf(entry) else 0)
            }
        }
    }

    /** USSD result text and end, once (the text is handed over and never stored or logged). */
    private fun ussdFinished(r: UssdResult) {
        flushWatched()
        val c = r.command
        if (c.replayed || c.state == OperationState.SUBMITTED || c.state == OperationState.ACCEPTED) return
        val op = c.operationId.unhex()?.let { ByteString.copyFrom(it) } ?: return
        if (c.state == OperationState.REFUSED) return
        r.responseText?.let { text ->
            send(LinkFraming.Channel.CONTROL) {
                it.setUssdResponse(UssdResponse.newBuilder().setOperationId(op)
                    .setText(WireMapping.body(text.toString(), WireMapping.MAX_USSD_TEXT)))
            }
        }
        val reason = when (c.state) {
            OperationState.COMPLETED -> UssdEndReason.USSD_END_REASON_COMPLETED
            OperationState.FAILED -> UssdEndReason.USSD_END_REASON_NETWORK_FAILED
            else -> UssdEndReason.USSD_END_REASON_TIMEOUT
        }
        send(LinkFraming.Channel.CONTROL) {
            it.setUssdSessionEnded(UssdSessionEnded.newBuilder().setOperationId(op).setReason(reason))
        }
    }

    /**
     * MARK_READ / DELETE need the default SMS role, which this build does not take (WS-T Q2), and WS-T's writer is not
     * journaled: refused, not executed, without a journal entry (the answer is the same for every copy).
     */
    private fun onSmsModify(e: Envelope) {
        val kind = if (e.smsModify.action == SmsModifyAction.SMS_MODIFY_ACTION_DELETE) WireKind.OPERATION_KIND_SMS_DELETE
        else WireKind.OPERATION_KIND_SMS_MARK_READ
        val code = if (!access.holds(TelephonyRole.SMS)) ErrorCode.ERROR_CODE_ROLE_REQUIRED else ErrorCode.ERROR_CODE_UNSUPPORTED_CAPABILITY
        refuseUnjournaled(e, kind, code)
    }

    private fun refuseUnjournaled(e: Envelope, kind: WireKind, code: ErrorCode) {
        log.event(CommandEvent.COMMAND, LogField.id("op", e.operationId.toByteArray().hex()), LogField.enum("wire", kind),
            LogField.enum("error", code))
        send(LinkFraming.Channel.CONTROL) {
            it.setCorrelationId(e.messageId).setOperationId(e.operationId).setOperationUpdate(
                OperationUpdate.newBuilder().setOperationId(e.operationId).setKind(kind)
                    .setState(WireState.OPERATION_STATE_REFUSED).setErrorCode(code)
                    .setRevision(WireMapping.rank(OperationState.REFUSED) * 64),
            )
        }
    }

    /** The executor's answer to a command: its correlated first update, then followed until terminal. */
    private fun answer(e: Envelope, ctx: CommandContext, r: CommandResult) {
        log.event(CommandEvent.COMMAND, LogField.id("op", ctx.operationId), LogField.enum("kind", r.kind),
            LogField.enum("state", r.state), LogField.enum("refusal", r.refusal), LogField.flag("replayed", r.replayed),
            LogField.flag("fresh", ctx.fresh))
        // Not journaled: the stored entry (if any) is not this command's and must not be overwritten by a REFUSED.
        if (r.refusal == Refusal.INTENT_MISMATCH) {
            return sendError(e, ErrorCode.ERROR_CODE_OPERATION_CONFLICT, ErrorCategory.ERROR_CATEGORY_COMMAND)
        }
        val key = OperationKey(ctx.peerId, r.kind, ctx.operationId)
        val entry = journal.get(key)
        if (r.refusal == Refusal.JOURNAL_UNAVAILABLE || entry == null) {
            return sendError(e, ErrorCode.ERROR_CODE_STORE_UNAVAILABLE, ErrorCategory.ERROR_CATEGORY_PLATFORM)
        }
        if (sendUpdate(entry, e.messageId, r.replayed)) watch(key, revisionOf(entry)) else watch(key, 0)
    }

    // ---- operation updates ----

    private fun revisionOf(e: JournalEntry) = WireMapping.revision(e)

    private fun watch(key: OperationKey, sentRevision: Int) {
        val w = watched[key]
        if (w == null) watched[key] = Watch(sentRevision, monotonicMs()) else w.lastRevision = maxOf(w.lastRevision, sentRevision)
        while (watched.size > MAX_WATCHED) watched.remove(watched.keys.first())
        armTick()
    }

    private fun armTick() {
        if (tickArmed || watched.isEmpty()) return
        tickArmed = true
        scheduler.schedule(policy.tickMs) {
            post {
                tickArmed = false
                flushWatched()
            }
        }
    }

    /** Sends every followed operation whose journal revision is newer than the last one sent (uncorrelated). */
    private fun flushWatched() {
        val now = monotonicMs()
        for ((key, w) in watched.entries.toList()) {
            val e = journal.get(key)
            if (e == null) {
                watched.remove(key)
                continue
            }
            val rev = revisionOf(e)
            if (active && rev > w.lastRevision && sendUpdate(e, null, duplicate = false)) w.lastRevision = rev
            val done = WireMapping.terminal(e.state) && w.lastRevision >= rev
            if (done || now - w.since > policy.watchMs) watched.remove(key)
        }
        armTick()
    }

    private fun sendUpdate(e: JournalEntry, correlation: ByteString?, duplicate: Boolean): Boolean {
        if (!active) return false
        val op = e.key.operationId.unhex() ?: return false
        val u = OperationUpdate.newBuilder()
            .setOperationId(ByteString.copyFrom(op))
            .setKind(WireMapping.wireKind(e.key.kind))
            .setState(WireMapping.wireState(e.state))
            .setRevision(revisionOf(e))
            .setErrorCode(WireMapping.errorFor(e))
            .setDuplicate(duplicate)
        e.callId?.let { u.setCallRef(ByteString.copyFrom(callRefs.refFor(it))) }
        WireMapping.segments(e)?.let { s ->
            u.setSegmentCount(s.count)
                .setSegmentsSent(s.sent.values.count { it == null })
                .setSegmentsFailed(s.sent.values.count { it != null })
                .setSegmentsDelivered(if (e.state == OperationState.DELIVERY_REPORTED) s.count else 0)
        }
        return sendOrLog { b ->
            if (correlation != null) b.setCorrelationId(correlation)
            b.setOperationUpdate(u)
        }.also { ok ->
            if (ok) log.event(CommandEvent.UPDATE, LogField.id("op", e.key.operationId.take(8)), LogField.enum("kind", u.kind),
                LogField.enum("state", u.state), LogField.num("rev", u.revision.toLong()), LogField.flag("dup", duplicate),
                LogField.enum("error", u.errorCode))
        }
    }

    private fun sendError(e: Envelope, code: ErrorCode, category: ErrorCategory) {
        sendOrLog {
            it.setCorrelationId(e.messageId).setError(
                ErrorReport.newBuilder().setCode(code).setCategory(category).setRetryable(false)
                    .setOperationId(e.operationId).setSafeUserMessageKey(WireMapping.messageKey(code))
                    .setRecoveryAction(WireMapping.recoveryFor(code)),
            )
        }
    }

    private fun sendOrLog(channel: LinkFraming.Channel = LinkFraming.Channel.CONTROL, fill: (Envelope.Builder) -> Unit): Boolean {
        val ok = send(channel, fill)
        if (!ok) log.event(CommandEvent.SEND_FAILED)
        return ok
    }

    // ---- status and calls ----

    private fun sendDeviceStatus(correlation: ByteString?) {
        val epoch = authorizedEpoch() ?: return
        val s = data.deviceStatus()
        statusRevision = maxOf(statusRevision + 1, wallMs())
        val b = WireDeviceStatus.newBuilder().setRevision(statusRevision)
        if (s != null) {
            s.battery?.let { b.setBatteryPercent(WireMapping.batteryPercent(it)) }
            s.charging?.let { b.setCharging(it) }
            s.sims.sortedBy { it.slotIndex }.take(MAX_SIMS).forEach { sim ->
                val w = WireSimStatus.newBuilder()
                    .setSimRef(ByteString.copyFrom(simRefs.refFor(epoch, sim.subscriptionId)))
                    .setUserLabel(WireMapping.plain(sim.displayName, WireMapping.MAX_SIM_LABEL))
                    .setServiceStateValue(WireMapping.serviceValue(sim.service))
                    .setCarrierName(WireMapping.plain(sim.carrierName, WireMapping.MAX_CARRIER))
                    .setRoaming(sim.roaming == true)
                    .setDefaultForCalls(sim.subscriptionId == s.defaultVoiceSubscriptionId)
                    .setDefaultForSms(sim.subscriptionId == s.defaultSmsSubscriptionId)
                if (sim.slotIndex in 0..3) w.setSlotIndex(sim.slotIndex)
                sim.signal?.let { w.setSignalLevel(it.ordinal) }
                b.addSims(w)
            }
            s.rolesHeld.sortedBy { it.ordinal }.forEach { b.addRolesHeld(WireMapping.role(it)) }
        }
        features().forEach { b.addFeatures(it) }
        log.event(CommandEvent.STATUS, LogField.num("sims", b.simsCount.toLong()), LogField.num("features", b.featuresCount.toLong()),
            LogField.num("roles", b.rolesHeldCount.toLong()))
        sendOrLog { if (correlation != null) it.setCorrelationId(correlation); it.setDeviceStatus(b) }
    }

    /** The catalogue families served now (MESSAGES.md §5.1): permission, role and consent checks included. */
    fun features(): List<CatalogueFeature> = buildList {
        val p = { x: TelephonyPermission -> access.granted(x) }
        if (p(TelephonyPermission.READ_SMS)) {
            add(CatalogueFeature.CATALOGUE_FEATURE_SMS_SYNC)
            add(CatalogueFeature.CATALOGUE_FEATURE_SMS_EVENTS)
        }
        if (p(TelephonyPermission.SEND_SMS)) add(CatalogueFeature.CATALOGUE_FEATURE_SMS_SEND)
        // SMS_MODIFY is never listed: not journaled and the default SMS role is not taken (WS-T Q2).
        if (access.holds(TelephonyRole.DIALER)) {
            add(CatalogueFeature.CATALOGUE_FEATURE_CALL_EVENTS)
            add(CatalogueFeature.CATALOGUE_FEATURE_CALL_CONTROL)
        }
        if (p(TelephonyPermission.CALL_PHONE)) add(CatalogueFeature.CATALOGUE_FEATURE_CALL_DIAL)
        if (p(TelephonyPermission.READ_CONTACTS)) add(CatalogueFeature.CATALOGUE_FEATURE_CONTACTS_SYNC)
        if (p(TelephonyPermission.READ_CALL_LOG)) add(CatalogueFeature.CATALOGUE_FEATURE_CALL_LOG_SYNC)
        if (data.ussdConsent() && p(TelephonyPermission.CALL_PHONE)) add(CatalogueFeature.CATALOGUE_FEATURE_USSD)
    }

    private fun wireCall(s: CallSnapshot, epoch: String) = WireMapping.callState(
        s, callRefs.refFor(s.callId), s.subscriptionId?.let { simRefs.refFor(epoch, it) },
        s.originatingOperationId?.unhex()?.takeIf { it.size == OPERATION_ID_BYTES },
    )

    private fun sendCallSnapshot(correlation: ByteString?) {
        val epoch = authorizedEpoch() ?: return
        val live = registry.list().filter { !it.state.ended }.take(MAX_CALLS)
        sendOrLog {
            if (correlation != null) it.setCorrelationId(correlation)
            it.setCallSnapshot(WireCallSnapshot.newBuilder().addAllCalls(live.map { s -> wireCall(s, epoch) }))
        }
    }

    private fun onCall(s: CallSnapshot) {
        if (active) authorizedEpoch()?.let { epoch ->
            val w = wireCall(s, epoch)
            log.event(CommandEvent.CALL, LogField.id("ref", w.callRef.toByteArray().hex().take(8)), LogField.enum("status", w.status),
                LogField.num("rev", w.revision), LogField.num("actions", w.supportedActionsCount.toLong()))
            sendOrLog { it.setCallState(w) }
        }
        flushWatched()
    }

    private fun reportMissed(m: MissedCall) {
        if (!active) return
        val epoch = authorizedEpoch() ?: return
        val number = WireMapping.observedNumber(m.number)
        val b = WireMissedCall.newBuilder()
            .setCallRef(ByteString.copyFrom(callRefs.refFor(m.callId)))
            .setNumber(number)
            .setPresentation(WireMapping.presentation(number))
            // The tracker has no start time: the time the miss was observed (>= 1).
            .setStartedMs(wallMs().coerceAtLeast(1))
        m.subscriptionId?.let { b.setSimRef(ByteString.copyFrom(simRefs.refFor(epoch, it))) }
        log.event(CommandEvent.MISSED, LogField.id("ref", b.callRef.toByteArray().hex().take(8)))
        sendOrLog { it.setMissedCall(b) }
    }

    // ---- SMS and dataset events ----

    /**
     * `sms_event` RECEIVED for a new inbox row only (PRIVACY_DATA_MAP RG10). Sent, outbox, draft, failed and queued rows,
     * the gateway's own sends among them, are no received message: they reach the iPhone with the cursor sync, and the
     * observer's cursor still moves past them.
     */
    private fun onNewSms(m: SmsMessage) {
        if (m.box != SmsBox.INBOX) return
        if (!active) return
        val epoch = authorizedEpoch() ?: return
        // The sequence moves even if the send fails: the companion then sees a gap and syncs (MESSAGES.md §5.3).
        val seq = events.next(epoch)
        log.event(CommandEvent.EVENT, LogField.num("seq", seq))
        sendOrLog {
            it.setSmsEvent(SmsEvent.newBuilder().setKind(SmsEventKind.SMS_EVENT_KIND_RECEIVED).setEventSeq(seq)
                .setMessage(WireMapping.sms(m, m.subscriptionId?.let { s -> simRefs.refFor(epoch, s) })))
        }
    }

    /** True when the event was handed to the link (events have no acknowledgement). */
    private fun sendDatasetChanged(dataset: SyncDataset): Boolean {
        if (!active) return false
        val epoch = authorizedEpoch() ?: return false
        val seq = events.next(epoch)
        log.event(CommandEvent.DATASET_CHANGED, LogField.enum("dataset", dataset), LogField.num("seq", seq))
        return sendOrLog { it.setDatasetChanged(DatasetChanged.newBuilder().setDataset(dataset).setEventSeq(seq)) }
    }

    /**
     * A contacts provider change (D22, ADR-0010 B): debounced, since one edit or an account sync reports many changes.
     * The check runs once no change came for [CONTACTS_QUIET_MS], and at the latest [CONTACTS_MAX_DELAY_MS] after the
     * first change of a burst (a long sync still gets one check per window).
     */
    private fun contactsChanged() {
        if (!active) return
        val now = monotonicMs()
        val first = contactsBurstMs ?: now.also { contactsBurstMs = it }
        contactsSettle?.cancel()
        val delay = minOf(CONTACTS_QUIET_MS, (first + CONTACTS_MAX_DELAY_MS - now).coerceAtLeast(0))
        val s = subscription
        contactsSettle = scheduler.schedule(delay) {
            post {
                if (s != subscription) return@post
                contactsSettle = null
                contactsBurstMs = null
                checkContactsVersion()
            }
        }
    }

    /**
     * `dataset_changed(CONTACTS)` when the address book's version differs from the one this pairing last saw (stored
     * per epoch, removed with it). The provider reports much that is no contact edit (usage statistics, sync state):
     * those keep the version and send nothing. The first session of a pairing only records the version (its sync reads
     * the contacts anyway); an unreadable book (permission off) sends nothing and records nothing. A change is recorded
     * only once its event was handed to the link: one that could not be sent is sent again at the next check (the next
     * change or session activation).
     */
    private fun checkContactsVersion() {
        if (!active) return
        val epoch = authorizedEpoch() ?: return
        val version = data.contactsVersion()
        if (version.isEmpty()) return
        val seen = events.contactsVersion(epoch)
        if (seen == version) return
        if (seen != null && !sendDatasetChanged(SyncDataset.SYNC_DATASET_CONTACTS)) return
        events.setContactsVersion(epoch, version)
    }

    /**
     * The address book for a sync page: the kept read while the book's version is the same (pages of one fetch series),
     * else a new read, sorted by row id. A stable id two aggregates share (one lookup key) is sent for the lowest row id
     * only, so a page never repeats one (MESSAGES.md §4 rejects that page). Null when the provider refuses the read.
     */
    private fun contactsFor(epoch: String): List<ContactRecord>? {
        val version = data.contactsVersion()
        val now = monotonicMs()
        contactsRead?.let { r ->
            if (version.isNotEmpty() && r.epoch == epoch && r.version == version && now - r.atMs < CONTACTS_READ_KEEP_MS) {
                return r.all
            }
        }
        contactsRead = null
        val all = data.contacts(epoch)?.sortedBy { it.contactId } ?: return null
        val seen = HashSet<String>()
        val unique = all.map { c ->
            val id = c.stableId.lowercase()
            if (id.isEmpty() || seen.add(id)) c else c.copy(stableId = "")
        }
        if (version.isNotEmpty()) contactsRead = ContactsRead(epoch, version, now, unique)
        return unique
    }

    // ---- sync ----

    private fun permissionFor(d: SyncDataset): TelephonyPermission? = when (d) {
        SyncDataset.SYNC_DATASET_SMS -> TelephonyPermission.READ_SMS
        SyncDataset.SYNC_DATASET_CALL_LOG -> TelephonyPermission.READ_CALL_LOG
        SyncDataset.SYNC_DATASET_CONTACTS -> TelephonyPermission.READ_CONTACTS
        else -> null
    }

    private fun budget(): Int = minOf(policy.pageBudgetBytes.toLong(), (sendLimit - 2048).coerceAtLeast(1024)).toInt()

    /** Adds items while they fit [budget] and [limit]; returns the taken items and whether any were left. */
    private fun <T, W : com.google.protobuf.MessageLite> fill(items: List<T>, limit: Int, wire: (T) -> W): Pair<List<Pair<T, W>>, Boolean> {
        val out = ArrayList<Pair<T, W>>()
        var bytes = 0
        for (t in items) {
            if (out.size >= limit) return out to true
            val w = wire(t)
            val size = w.serializedSize + 6
            if (bytes + size > budget() && out.isNotEmpty()) return out to true
            out += t to w
            bytes += size
        }
        return out to false
    }

    private fun onSync(e: Envelope, epoch: String) {
        val r = e.syncRequest
        val d = r.dataset
        permissionFor(d)?.let { if (!access.granted(it)) return sendError(e, ErrorCode.ERROR_CODE_PERMISSION_REVOKED, ErrorCategory.ERROR_CATEGORY_PERMISSION) }
        val last = SyncCursor.decode(r.cursor.toByteArray(), d.number, epoch)
        if (last == null) {
            log.event(CommandEvent.CURSOR_INVALID, LogField.enum("dataset", d))
            return sendError(e, ErrorCode.ERROR_CODE_CURSOR_INVALID, ErrorCategory.ERROR_CATEGORY_COMMAND)
        }
        val size = r.pageSize
        val fetch = r.fetchIdsList.map { it.first to it.last }
        // The window (`min_timestamp_ms`, a uint64; 0 = none) is part of the provider read, before the page limit, so
        // has_more and next_cursor count only rows inside it. next_cursor is the last row sent (SMS, call log after a
        // cursor; recent calls below): it never passes an in-window row that was not sent, and a page with no row
        // inside the window leaves the cursor where it was (a later request without a window still pages through the
        // older rows from there). Rows outside the window with
        // ids below a moved cursor are not sent again from that cursor; `fetch_ids` (exactly those ids, not windowed,
        // MESSAGES.md §5.3) reads them, and for SMS also an empty cursor without a window.
        val minDate = if (r.minTimestampMs < 0) Long.MAX_VALUE else r.minTimestampMs // past Long.MAX_VALUE: no row
        val ok = when (d) {
            SyncDataset.SYNC_DATASET_SMS -> {
                val rows = if (fetch.isNotEmpty()) fetchRanges(fetch, size, { it.providerId }) { a, n -> data.smsAfter(a, n, minDateMs = 0) }
                else data.smsAfter(last, size + 1, minDateMs = minDate)
                val (page, more) = fill(rows, size) { m -> WireMapping.sms(m, m.subscriptionId?.let { simRefs.refFor(epoch, it) }) }
                val next = if (fetch.isNotEmpty()) last else page.lastOrNull()?.first?.providerId ?: last
                sendOrLog(LinkFraming.Channel.CONTROL) {
                    it.setCorrelationId(e.messageId).setSmsPage(SmsPage.newBuilder().addAllMessages(page.map { p -> p.second })
                        .setNextCursor(ByteString.copyFrom(SyncCursor.encode(d.number, epoch, next))).setHasMore(more))
                }.also { log.event(CommandEvent.SYNC, LogField.enum("dataset", d), LogField.num("count", page.size.toLong())) }
            }
            SyncDataset.SYNC_DATASET_CALL_LOG -> {
                // Recent calls (spec §18): an empty cursor gets one page, the newest rows inside the window, read up to
                // the highest id seen just before ([top]), so the page and the cursor below describe one moment.
                val recent = last == 0L && fetch.isEmpty()
                val top = if (recent) data.callLogMaxId() else null
                val rows = if (fetch.isNotEmpty()) fetchRanges(fetch, size, { it.providerId }) { a, n -> data.callLogAfter(a, n, minDateMs = 0) }
                else if (recent) data.callLogNewest(size, minDateMs = minDate, maxId = top)
                else data.callLogAfter(last, size + 1, minDateMs = minDate)
                val (page, more0) = fill(rows, size) { c -> WireMapping.callLogEntry(c, c.subscriptionId?.let { simRefs.refFor(epoch, it) }) }
                val more = more0 && !recent
                val pageTop = page.maxOfOrNull { it.first.providerId }
                // A recent page sent whole moves the cursor to [top]: every row between its last row and top is outside
                // the window (the page holds the newest rows inside it up to top), so the next sync brings the calls
                // written after this read, not old-dated rows written later (e.g. a restored backup) paged as new ones.
                // A page cut by the byte budget stops at its last row (calls inside the window after it were not sent);
                // an empty page leaves the cursor where it was (§5.3).
                val next = when {
                    fetch.isNotEmpty() -> last
                    recent && top != null && pageTop != null && !more0 -> maxOf(pageTop, top)
                    else -> maxOf(last, pageTop ?: last)
                }
                sendOrLog {
                    it.setCorrelationId(e.messageId).setCallLogPage(CallLogPage.newBuilder().addAllEntries(page.map { p -> p.second })
                        .setNextCursor(ByteString.copyFrom(SyncCursor.encode(d.number, epoch, next))).setHasMore(more))
                }.also { log.event(CommandEvent.SYNC, LogField.enum("dataset", d), LogField.num("count", page.size.toLong())) }
            }
            SyncDataset.SYNC_DATASET_CONTACTS -> {
                // A refused read is answered as refused, never as an empty page (the iPhone must not delete on it).
                val all = contactsFor(epoch)
                    ?: return sendError(e, ErrorCode.ERROR_CODE_PERMISSION_REVOKED, ErrorCategory.ERROR_CATEGORY_PERMISSION)
                val rows = if (fetch.isNotEmpty()) all.filter { c -> fetch.any { c.contactId in it.first..it.second } }
                else all.filter { it.contactId > last }
                val (page, more) = fill(rows, size) { WireMapping.contact(it) }
                if (!more) contactsRead = null // the series ended: its read is not kept
                val next = if (fetch.isNotEmpty()) last else page.lastOrNull()?.first?.contactId ?: last
                sendOrLog {
                    it.setCorrelationId(e.messageId).setContactsPage(ContactsPage.newBuilder().addAllContacts(page.map { p -> p.second })
                        .setNextCursor(ByteString.copyFrom(SyncCursor.encode(d.number, epoch, next))).setHasMore(more))
                }.also { log.event(CommandEvent.SYNC, LogField.enum("dataset", d), LogField.num("count", page.size.toLong())) }
            }
            else -> false
        }
        if (!ok) log.event(CommandEvent.SEND_FAILED, LogField.enum("dataset", d))
    }

    /**
     * Rows of each requested id range, at most [limit] + 1 in all (one more tells "has more"). Each range is read on its
     * own and cut to itself: across a gap in the ids a read also returns rows of the next range, which must neither be
     * sent twice nor use up the page before the next range is read.
     */
    private fun <T> fetchRanges(ranges: List<Pair<Long, Long>>, limit: Int, id: (T) -> Long, after: (Long, Int) -> List<T>): List<T> {
        val out = ArrayList<T>()
        for ((first, last) in ranges) {
            val want = (limit + 1 - out.size).coerceAtLeast(0)
            if (want == 0) break
            val span = (last - first + 1).coerceAtMost(want.toLong()).toInt()
            out += after(first - 1, span).filter { id(it) in first..last }
        }
        return out
    }

    private fun onReconcile(e: Envelope, epoch: String) {
        val r = e.reconcileRequest
        val d = r.dataset
        permissionFor(d)?.let { if (!access.granted(it)) return sendError(e, ErrorCode.ERROR_CODE_PERMISSION_REVOKED, ErrorCategory.ERROR_CATEGORY_PERMISSION) }
        val w = r.window.first..r.window.last
        val existing = when (d) {
            SyncDataset.SYNC_DATASET_SMS -> data.smsIds()
            SyncDataset.SYNC_DATASET_CALL_LOG -> data.callLogIds()
            SyncDataset.SYNC_DATASET_CONTACTS -> data.contacts(epoch)?.map { it.contactId }
            else -> null
        } ?: return sendError(e, ErrorCode.ERROR_CODE_PERMISSION_REVOKED, ErrorCategory.ERROR_CATEGORY_PERMISSION)
        val there = existing.filter { it in w }.toSortedSet()
        val held = r.heldList.map { it.first..it.last }
        fun isHeld(id: Long) = held.any { id in it }
        val removed = ranges(held.asSequence().flatMap { it.asSequence() }.filter { it !in there })
        val missing = ranges(there.asSequence().filter { !isHeld(it) })
        sendOrLog {
            it.setCorrelationId(e.messageId).setReconcileResult(ReconcileResult.newBuilder().setDataset(d).setWindow(r.window)
                .addAllRemoved(removed).addAllMissing(missing))
        }
    }

    private fun ranges(ids: Sequence<Long>): List<IdRange> {
        val out = ArrayList<IdRange>()
        var start = -1L
        var prev = -1L
        for (id in ids) {
            if (start >= 0 && id == prev + 1) { prev = id; continue }
            if (start >= 0) out += IdRange.newBuilder().setFirst(start).setLast(prev).build()
            if (out.size >= MAX_ID_RANGES) return out
            start = id; prev = id
        }
        if (start >= 0 && out.size < MAX_ID_RANGES) out += IdRange.newBuilder().setFirst(start).setLast(prev).build()
        return out
    }

    companion object {
        const val CATALOGUE_MINOR = 1
        const val OPERATION_ID_BYTES = 16
        const val MAX_SIMS = 4
        const val MAX_CALLS = 4
        const val MAX_ID_RANGES = 256
        const val MAX_WATCHED = 256
        const val MAX_ACTIVATION_TRIES = 20
        const val ACTIVATION_RETRY_MS = 250L
        /** Contacts changes: checked once none came for this long ... */
        const val CONTACTS_QUIET_MS = 3_000L
        /** ... and at the latest this long after the first change of a burst. */
        const val CONTACTS_MAX_DELAY_MS = 30_000L
        /** How long one contacts read serves the pages of a fetch series at most (the version is checked as well). */
        const val CONTACTS_READ_KEEP_MS = 60_000L

        /** A subscription id no SIM has: the executors refuse it as SIM_UNAVAILABLE (journaled). */
        const val UNKNOWN_SUBSCRIPTION = Int.MIN_VALUE

        val HANDLED = setOf(
            Envelope.BodyCase.STATUS_REQUEST, Envelope.BodyCase.SMS_SEND, Envelope.BodyCase.SMS_MODIFY,
            Envelope.BodyCase.CALL_DIAL, Envelope.BodyCase.CALL_COMMAND, Envelope.BodyCase.USSD_REQUEST,
            Envelope.BodyCase.SYNC_REQUEST, Envelope.BodyCase.RECONCILE_REQUEST,
        )
    }
}
