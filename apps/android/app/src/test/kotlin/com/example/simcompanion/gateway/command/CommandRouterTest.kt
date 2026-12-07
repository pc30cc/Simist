package com.example.simcompanion.gateway.command

import android.telecom.Call
import android.telecom.DisconnectCause as TelecomCause
import com.example.simcompanion.gateway.telephony.FakeAccess
import com.example.simcompanion.gateway.telephony.FakeCall
import com.example.simcompanion.gateway.telephony.FakeClock
import com.example.simcompanion.gateway.telephony.FakeSims
import com.example.simcompanion.gateway.telephony.ManualScheduler
import com.example.simcompanion.gateway.telephony.MemoryJournalStore
import com.example.simcompanion.gateway.telephony.MemoryKeyValueStore
import com.example.simcompanion.gateway.telephony.RecordingLog
import com.example.simcompanion.gateway.telephony.Synthetic
import com.example.simcompanion.gateway.telephony.calllog.CallLogEntry
import com.example.simcompanion.gateway.telephony.calllog.CallLogType
import com.example.simcompanion.gateway.telephony.calls.CallCommandExecutor
import com.example.simcompanion.gateway.telephony.calls.CallPlacer
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.CallTimeouts
import com.example.simcompanion.gateway.telephony.calls.MissedCallTracker
import com.example.simcompanion.gateway.telephony.common.LogField
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.contacts.ContactPhone
import com.example.simcompanion.gateway.telephony.contacts.ContactRecord
import com.example.simcompanion.gateway.telephony.contacts.PhoneKind
import com.example.simcompanion.gateway.telephony.device.BatteryBucket
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.device.ServiceBucket
import com.example.simcompanion.gateway.telephony.device.SignalBucket
import com.example.simcompanion.gateway.telephony.device.SimStatus
import com.example.simcompanion.gateway.telephony.fingerprinter
import com.example.simcompanion.gateway.telephony.journal.JournalPolicy
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.sms.SmsBox
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.sms.SmsSendExecutor
import com.example.simcompanion.gateway.telephony.sms.SmsTimeouts
import com.example.simcompanion.gateway.telephony.sms.SmsTransport
import com.example.simcompanion.gateway.telephony.ussd.UssdExecutor
import com.example.simcompanion.gateway.telephony.ussd.UssdTransport
import com.example.simcompanion.protocol.EnvelopeReceiver
import com.example.simcompanion.protocol.EnvelopeVerdict
import com.example.simcompanion.protocol.v1.PeerRole
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.v1.CallAction
import com.example.simcompanion.protocol.v1.CallCommand
import com.example.simcompanion.protocol.v1.CallDial
import com.example.simcompanion.protocol.v1.CallStatus
import com.example.simcompanion.protocol.v1.CatalogueFeature
import com.example.simcompanion.protocol.v1.Channel
import com.example.simcompanion.protocol.v1.Direction
import com.example.simcompanion.protocol.v1.Envelope
import com.example.simcompanion.protocol.v1.ErrorCode
import com.example.simcompanion.protocol.v1.IdRange
import com.example.simcompanion.protocol.v1.OperationKind
import com.example.simcompanion.protocol.v1.OperationState
import com.example.simcompanion.protocol.v1.ReconcileRequest
import com.example.simcompanion.protocol.v1.SmsModify
import com.example.simcompanion.protocol.v1.SmsModifyAction
import com.example.simcompanion.protocol.v1.SmsSend
import com.example.simcompanion.protocol.v1.StatusRequest
import com.example.simcompanion.protocol.v1.SyncDataset
import com.example.simcompanion.protocol.v1.SyncRequest
import com.example.simcompanion.protocol.v1.UssdEndReason
import com.example.simcompanion.protocol.v1.UssdRequest
import com.google.protobuf.ByteString
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import kotlin.random.Random

/**
 * The gateway command router over the WS-T executors with host fakes (no Android framework, no device, no SIM).
 * Synthetic data only: numbers in the fictional +1 000 000 000x range, made-up texts.
 */
class CommandRouterTest {
    private val clock = FakeClock()
    private val scheduler = ManualScheduler(clock)
    private val telLog = RecordingLog()
    private val cmdLog = RecordingCommandLog()
    private val journalStore = MemoryJournalStore()
    private val store = MemoryKeyValueStore()
    private val access = FakeAccess(roles = mutableSetOf(TelephonyRole.DIALER))
    private val sims = FakeSims()
    private val random = Random(42)
    private val bytes = { n: Int -> random.nextBytes(n) }

    private var ids = 0
    private val live = ArrayList<FakeCall>()
    private val registry = CallRegistry({ "call-${++ids}" }, telLog).also { r -> r.liveCalls = { live.toList() } }
    private val missed = MissedCallTracker().also { registry.addObserver(it) }
    private val journal = OperationJournal(journalStore, clock, telLog)

    private val placed = ArrayList<String>()
    private val placer = CallPlacer { n, _, _ -> placed += n }
    private val calls = CallCommandExecutor(registry, journal, fingerprinter(), access, sims, placer,
        { it == "112" || it == "911" }, scheduler, clock, telLog, CallTimeouts())

    private val smsSent = ArrayList<Triple<Int, String, List<String>>>()
    private var lastRequestCode = 0
    private val smsTransport = object : SmsTransport {
        override fun divide(subscriptionId: Int, body: String) = body.chunked(160)
        override fun send(subscriptionId: Int, destination: String, parts: List<String>, requestCode: Int) {
            smsSent += Triple(subscriptionId, destination, parts)
            lastRequestCode = requestCode
        }
    }
    private val sms = SmsSendExecutor(journal, fingerprinter(), access, sims, smsTransport, scheduler, clock, telLog, SmsTimeouts())

    private var consent = false
    private val ussdSent = ArrayList<String>()
    private var ussdAnswer: ((CharSequence) -> Unit)? = null
    private val ussd = UssdExecutor(journal, fingerprinter(), access, sims, object : UssdTransport {
        override fun send(subscriptionId: Int, code: String, onResponse: (CharSequence) -> Unit, onFailure: (Int) -> Unit) {
            ussdSent += code
            ussdAnswer = onResponse
        }
    }, scheduler, telLog, { consent })

    private val data = FakeData()
    private var auth: PairingAuthorization = PairingAuthorization.Authorized("peer-key-hash-1")
    private val epochs = AuthorizationEpochs(store, { bytes(16) }, cmdLog)

    private var authReads = 0
    /** An Unpair lands right after the authorization read with this number (between two of the router's steps). */
    private var unpairAfterRead: Int? = null

    /** The router's view of the pairing (read on the link thread). */
    private fun authorizationRead(): PairingAuthorization {
        val a = auth
        if (++authReads == unpairAfterRead) unpair()
        return a
    }

    /** GatewayPairing FORGET_PEER on the main thread: the pin goes, then CommandHost.forgetPairing revokes (its own instance). */
    private fun unpair() {
        auth = PairingAuthorization.None
        AuthorizationEpochs(store, { bytes(16) }, cmdLog).revoke()
    }

    private val router = CommandRouter(calls, registry, missed, sms, ussd, journal, access, data, { authorizationRead() },
        epochs, SimRefs(store, bytes), CallRefs(bytes), EventSequence(store), { clock.elapsed }, { clock.wall }, scheduler, cmdLog)

    /** A restarted process: a new router over the same stores, with nothing in memory. */
    private fun restartedRouter(d: FakeData) = CommandRouter(calls, registry, missed, sms, ussd, journal, access, d,
        { authorizationRead() }, AuthorizationEpochs(store, { bytes(16) }, cmdLog), SimRefs(store, bytes), CallRefs(bytes),
        EventSequence(store), { clock.elapsed }, { clock.wall }, scheduler, cmdLog).also { it.attach({ t -> t() }) { _, _ -> true } }

    private fun CommandRouter.readyNow() {
        onLinkState(LinkState.NEGOTIATING)
        onLinkState(LinkState.READY)
        onReady(1, 66_560, true)
    }

    private fun epochKeys() = (store.strings.keys + store.longs.keys).filter { it.startsWith("cmd_") }.sorted()

    private val out = ArrayList<Envelope>()
    private var linkUp = true
    private val session = ByteString.copyFrom(ByteArray(16) { 7 })
    /** The companion's EV1 + catalogue pipeline: everything the router sends must pass it. */
    private val companionReceiver = EnvelopeReceiver(PeerRole.PEER_ROLE_IOS_COMPANION, session.toByteArray())
    /** The gateway's pipeline, so every test command is one the router could really receive. */
    private val gatewayReceiver = EnvelopeReceiver(PeerRole.PEER_ROLE_ANDROID_GATEWAY, session.toByteArray())
    private var inSeq = 0L
    private var outSeq = 0L

    /** Tasks the router posted to its link thread, when [queuePosts] holds them back (a handler's queue). */
    private val queued = ArrayDeque<() -> Unit>()
    private var queuePosts = false

    private fun runQueued() {
        while (queued.isNotEmpty()) queued.removeFirst()()
    }

    init {
        router.attach({ if (queuePosts) queued += it else it() }) { ch, fill ->
            if (!linkUp) return@attach false
            val b = Envelope.newBuilder().setProtocolMajor(1).setProtocolMinor(1)
                .setMessageId(ByteString.copyFrom(bytes(16))).setSessionId(session)
                .setDirection(Direction.DIRECTION_GATEWAY_TO_COMPANION).setChannel(Channel.forNumber(ch.wire))
                .setSequence(++outSeq)
            fill(b)
            val e = b.build()
            val v = companionReceiver.accept(ch.wire, e.toByteArray())
            assertTrue("outbound ${e.bodyCase} rejected: $v", v is EnvelopeVerdict.Accepted)
            out += e
            true
        }
    }

    // ---- helpers ----

    private fun ready(authenticated: Boolean = true, minor: Int = 1, sendLimit: Long = 66_560) {
        router.onLinkState(LinkState.NEGOTIATING)
        router.onLinkState(LinkState.READY)
        router.onReady(minor, sendLimit, authenticated)
    }

    private fun op(n: Int) = ByteString.copyFrom(ByteArray(16) { (n * 31 + it).toByte() })

    private fun cmd(op: ByteString? = null, sentMs: Long? = null, ttl: Int = 10_000, fill: (Envelope.Builder) -> Unit): Envelope {
        val b = Envelope.newBuilder().setProtocolMajor(1).setProtocolMinor(1)
            .setMessageId(ByteString.copyFrom(bytes(16))).setSessionId(session)
            .setDirection(Direction.DIRECTION_COMPANION_TO_GATEWAY).setChannel(Channel.CHANNEL_CONTROL).setSequence(++inSeq)
            .setSentSessionMs(sentMs ?: 0).setTtlMs(ttl)
        op?.let { b.setOperationId(it) }
        fill(b)
        val e = b.build()
        val v = gatewayReceiver.accept(Channel.CHANNEL_CONTROL_VALUE, e.toByteArray())
        assertTrue("inbound ${e.bodyCase} must be valid: $v", v is EnvelopeVerdict.Accepted)
        return e
    }

    private fun simRef(): ByteString = out.last { it.hasDeviceStatus() }.deviceStatus.simsList.first().simRef

    private fun smsSend(op: ByteString, to: String = Synthetic.NUMBER_A, body: String = Synthetic.BODY, sim: ByteString = simRef(), sentMs: Long? = null) =
        cmd(op, sentMs) { it.setSmsSend(SmsSend.newBuilder().setSimRef(sim).setDestination(to).setBody(body).setRequestDeliveryReport(true)) }

    private fun updates() = out.filter { it.hasOperationUpdate() }.map { it.operationUpdate }
    private fun errors() = out.filter { it.hasError() }.map { it.error }

    private fun ringing(): Pair<FakeCall, ByteString> {
        val c = FakeCall(Call.STATE_RINGING, Call.Details.DIRECTION_INCOMING)
        live += c
        registry.onAdded(c)
        return c to out.last { it.hasCallState() }.callState.callRef
    }

    private fun FakeCall.becomes(state: Int, cause: Int? = null) {
        this.state = state
        this.disconnectCode = cause
        registry.onChanged(this)
    }

    private fun callCommand(op: ByteString, ref: ByteString, action: CallAction, digits: String = "") =
        cmd(op) { it.setCallCommand(CallCommand.newBuilder().setCallRef(ref).setAction(action).setDtmfDigits(digits)) }

    // ---- authorization ----

    @Test fun anUnauthenticatedSessionRunsNothingAndSendsNothing() {
        ready(authenticated = false)
        val e = cmd(op(1)) { it.setSmsSend(SmsSend.newBuilder().setSimRef(ByteString.copyFrom(ByteArray(12))).setDestination(Synthetic.NUMBER_A).setBody("x")) }
        assertTrue("consumed, never passed on", router.onEnvelope(e))
        assertTrue(smsSent.isEmpty())
        assertTrue(out.isEmpty())
        assertTrue(journal.all().isEmpty())
        assertTrue(cmdLog.all.contains("UNAUTHORIZED_BODY"))
    }

    @Test fun aMinorZeroSessionRunsNothing() {
        ready(minor = 0)
        assertTrue(router.onEnvelope(cmd { it.setStatusRequest(StatusRequest.getDefaultInstance()) }.toBuilder().setProtocolMinor(1).build()))
        assertTrue(out.isEmpty())
    }

    @Test fun withoutAPairingNothingRunsAndTheEpochIsRevoked() {
        ready()
        assertNotNull(store.strings[AuthorizationEpochs.KEY]?.singleOrNull())
        val e = smsSend(op(1))
        auth = PairingAuthorization.None // unpaired while the session lasted
        out.clear()
        router.onEnvelope(e)
        assertTrue(smsSent.isEmpty())
        assertTrue(out.isEmpty())
        assertTrue(store.strings[AuthorizationEpochs.KEY].isNullOrEmpty())
    }

    @Test fun aPendingPairingActivatesOnceCommitted() {
        auth = PairingAuthorization.Pending
        ready()
        assertTrue(out.isEmpty())
        auth = PairingAuthorization.Authorized("peer-key-hash-1")
        scheduler.advance(CommandRouter.ACTIVATION_RETRY_MS)
        assertTrue(out.any { it.hasDeviceStatus() })
        assertTrue(out.any { it.hasCallSnapshot() })
    }

    @Test fun nonCatalogueBodiesAreNotConsumed() {
        ready()
        assertFalse(router.onEnvelope(cmd { it.setPing(com.example.simcompanion.protocol.v1.Ping.newBuilder().setNonce(ByteString.copyFrom(ByteArray(8)))) }))
    }

    // ---- status ----

    @Test fun readyAndStatusRequestSendDeviceStatusAndCallSnapshot() {
        ready()
        val s = out.first { it.hasDeviceStatus() }.deviceStatus
        assertEquals(1, s.simsCount)
        assertEquals(60, s.batteryPercent)
        assertTrue(s.simsList[0].defaultForSms)
        assertTrue(s.featuresList.containsAll(listOf(CatalogueFeature.CATALOGUE_FEATURE_SMS_SEND, CatalogueFeature.CATALOGUE_FEATURE_CALL_CONTROL)))
        assertFalse("no USSD without consent", CatalogueFeature.CATALOGUE_FEATURE_USSD in s.featuresList)
        assertFalse("SMS_MODIFY never served", CatalogueFeature.CATALOGUE_FEATURE_SMS_MODIFY in s.featuresList)
        val req = cmd { it.setStatusRequest(StatusRequest.getDefaultInstance()) }
        out.clear()
        router.onEnvelope(req)
        assertEquals(listOf(true, true), listOf(out[0].hasDeviceStatus(), out[1].hasCallSnapshot()))
        assertTrue(out.all { it.correlationId == req.messageId })
        assertTrue(out[0].deviceStatus.revision > s.revision)
    }

    @Test fun simRefsAreStableAndOpaque() {
        ready()
        val a = simRef()
        out.clear()
        router.onEnvelope(cmd { it.setStatusRequest(StatusRequest.getDefaultInstance()) })
        assertEquals(a, simRef())
        assertFalse(a.toByteArray().contentEquals(Synthetic.SUB_A.toString().toByteArray()))
    }

    // ---- SMS ----

    @Test fun smsSendIsSubmittedOnceAndFollowedToDelivery() {
        ready()
        val e = smsSend(op(1))
        router.onEnvelope(e)
        assertEquals(1, smsSent.size)
        assertEquals(Synthetic.SUB_A, smsSent[0].first)
        val first = out.last()
        assertEquals(e.messageId, first.correlationId)
        assertEquals(OperationState.OPERATION_STATE_SUBMITTED, first.operationUpdate.state)
        assertEquals(OperationKind.OPERATION_KIND_SMS_SEND, first.operationUpdate.kind)
        sms.onSent(lastRequestCode, 0, 1, null)
        val sent = updates().last()
        assertEquals(OperationState.OPERATION_STATE_SENT_REPORTED, sent.state)
        assertTrue(sent.revision > first.operationUpdate.revision)
        assertEquals(1, sent.segmentsSent)
        sms.onDelivery(lastRequestCode, 0, 1, com.example.simcompanion.gateway.telephony.sms.DeliveryStatus.Delivered)
        val delivered = updates().last()
        assertEquals(OperationState.OPERATION_STATE_DELIVERY_REPORTED, delivered.state)
        assertTrue(delivered.revision > sent.revision)
        assertEquals(1, delivered.segmentsDelivered)
    }

    @Test fun aDuplicateOperationIdIsNotResentAndAnswersTheRecordedState() {
        ready()
        router.onEnvelope(smsSend(op(1)))
        router.onEnvelope(smsSend(op(1)))
        assertEquals("sent once", 1, smsSent.size)
        val u = updates().last()
        assertTrue(u.duplicate)
        assertEquals(OperationState.OPERATION_STATE_SUBMITTED, u.state)
    }

    @Test fun theSameIdWithAnotherIntentIsAConflict() {
        ready()
        router.onEnvelope(smsSend(op(1)))
        router.onEnvelope(smsSend(op(1), body = "another synthetic text"))
        assertEquals(1, smsSent.size)
        assertEquals(ErrorCode.ERROR_CODE_OPERATION_CONFLICT, errors().last().code)
        assertEquals(op(1), errors().last().operationId)
    }

    @Test fun theSameIdUnderAnotherKindIsAConflict() {
        ready()
        router.onEnvelope(smsSend(op(1)))
        router.onEnvelope(cmd(op(1)) { it.setCallDial(CallDial.newBuilder().setSimRef(simRef()).setNumber(Synthetic.NUMBER_B)) })
        assertTrue(placed.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_OPERATION_CONFLICT, errors().last().code)
    }

    @Test fun aStaleCommandIsRefusedAndNotExecuted() {
        ready()
        clock.advance(60_000) // the gateway's session clock is now at 60 s
        router.onEnvelope(smsSend(op(1), sentMs = 1_000))
        assertTrue(smsSent.isEmpty())
        val u = updates().last()
        assertEquals(OperationState.OPERATION_STATE_REFUSED, u.state)
        assertEquals(ErrorCode.ERROR_CODE_COMMAND_EXPIRED, u.errorCode)
        // The refusal is journaled: a later copy of the same id answers the same and still sends nothing.
        router.onEnvelope(smsSend(op(1), sentMs = 60_000))
        assertTrue(smsSent.isEmpty())
        assertTrue(updates().last().duplicate)
    }

    @Test fun aCommandFromTheFutureIsRefused() {
        ready()
        router.onEnvelope(smsSend(op(1), sentMs = 50_000))
        assertTrue(smsSent.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_COMMAND_EXPIRED, updates().last().errorCode)
    }

    @Test fun anUnknownSimRefIsRefusedWithoutSending() {
        ready()
        router.onEnvelope(smsSend(op(1), sim = ByteString.copyFrom(ByteArray(12) { 9 })))
        assertTrue(smsSent.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_SIM_UNAVAILABLE, updates().last().errorCode)
    }

    @Test fun smsModifyIsRefusedWithoutTheSmsRole() {
        ready()
        router.onEnvelope(cmd(op(2)) { it.setSmsModify(SmsModify.newBuilder().setAction(SmsModifyAction.SMS_MODIFY_ACTION_DELETE).addIds(5)) })
        val u = updates().last()
        assertEquals(OperationState.OPERATION_STATE_REFUSED, u.state)
        assertEquals(ErrorCode.ERROR_CODE_ROLE_REQUIRED, u.errorCode)
        assertEquals(OperationKind.OPERATION_KIND_SMS_DELETE, u.kind)
    }

    @Test fun aNewSmsIsAnEventWithAnIncreasingSequence() {
        ready()
        data.sink!!.onSms(sms(10))
        data.sink!!.onSms(sms(11))
        val ev = out.filter { it.hasSmsEvent() }.map { it.smsEvent }
        assertEquals(listOf(1L, 2L), ev.map { it.eventSeq })
        assertEquals(10L, ev[0].message.id)
    }

    @Test fun eventsAreNotSubscribedWhileNoSessionIsReady() {
        ready()
        assertNotNull(data.sink)
        router.onLinkState(LinkState.RECONNECTING)
        assertEquals(null, data.sink)
    }

    // ---- calls ----

    @Test fun incomingCallIsAnsweredFromTheCompanionAndCompletesWhenObserved() {
        ready()
        val (c, ref) = ringing()
        val st = out.last { it.hasCallState() }.callState
        assertEquals(CallStatus.CALL_STATUS_RINGING_IN, st.status)
        assertTrue(CallAction.CALL_ACTION_ANSWER in st.supportedActionsList)
        router.onEnvelope(callCommand(op(3), ref, CallAction.CALL_ACTION_ANSWER))
        assertEquals(listOf("answer"), c.actions)
        assertEquals(OperationState.OPERATION_STATE_SUBMITTED, updates().last().state)
        c.becomes(Call.STATE_ACTIVE)
        val done = updates().last()
        assertEquals(OperationState.OPERATION_STATE_COMPLETED, done.state)
        assertEquals(OperationKind.OPERATION_KIND_CALL_ANSWER, done.kind)
        assertEquals(ref, done.callRef)
    }

    @Test fun rejectEndHoldUnholdAndDtmfMapToTheExecutor() {
        ready()
        val (c, ref) = ringing()
        router.onEnvelope(callCommand(op(4), ref, CallAction.CALL_ACTION_REJECT))
        assertEquals(listOf("reject"), c.actions)
        c.becomes(Call.STATE_DISCONNECTED, TelecomCause.REJECTED)
        assertEquals(OperationState.OPERATION_STATE_COMPLETED, updates().last().state)

        val (d, ref2) = ringing()
        d.becomes(Call.STATE_ACTIVE)
        router.onEnvelope(callCommand(op(5), ref2, CallAction.CALL_ACTION_HOLD))
        d.becomes(Call.STATE_HOLDING)
        router.onEnvelope(callCommand(op(6), ref2, CallAction.CALL_ACTION_UNHOLD))
        d.becomes(Call.STATE_ACTIVE)
        router.onEnvelope(callCommand(op(7), ref2, CallAction.CALL_ACTION_DTMF, "5"))
        router.onEnvelope(callCommand(op(8), ref2, CallAction.CALL_ACTION_END))
        assertEquals(listOf("hold", "unhold", "dtmf-start", "disconnect"), d.actions)
        val kinds = updates().map { it.kind }.toSet()
        assertTrue(kinds.containsAll(listOf(OperationKind.OPERATION_KIND_CALL_HOLD, OperationKind.OPERATION_KIND_CALL_UNHOLD,
            OperationKind.OPERATION_KIND_CALL_DTMF, OperationKind.OPERATION_KIND_CALL_END)))
    }

    @Test fun aDtmfStringIsRefusedNotSplit() {
        ready()
        val (c, ref) = ringing()
        c.becomes(Call.STATE_ACTIVE)
        router.onEnvelope(callCommand(op(9), ref, CallAction.CALL_ACTION_DTMF, "123"))
        assertTrue(c.actions.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_INVALID_TARGET, updates().last().errorCode)
    }

    @Test fun anUnknownCallRefNeverReachesAnotherCall() {
        ready()
        val (c, _) = ringing()
        router.onEnvelope(callCommand(op(10), ByteString.copyFrom(ByteArray(12) { 3 }), CallAction.CALL_ACTION_ANSWER))
        assertTrue(c.actions.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_TARGET_NOT_FOUND, updates().last().errorCode)
    }

    @Test fun aCommandForAnEndedCallIsRefused() {
        ready()
        val (c, ref) = ringing()
        c.becomes(Call.STATE_DISCONNECTED, TelecomCause.REMOTE)
        router.onEnvelope(callCommand(op(11), ref, CallAction.CALL_ACTION_ANSWER))
        assertTrue(c.actions.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_TARGET_NOT_FOUND, updates().last().errorCode)
    }

    @Test fun dialPlacesOnceAndReportsTheCall() {
        ready()
        val e = cmd(op(12)) { it.setCallDial(CallDial.newBuilder().setSimRef(simRef()).setNumber(Synthetic.NUMBER_B)) }
        router.onEnvelope(e)
        router.onEnvelope(e)
        assertEquals(listOf(Synthetic.NUMBER_B), placed)
        val c = FakeCall(Call.STATE_DIALING, Call.Details.DIRECTION_OUTGOING, number = Synthetic.NUMBER_B,
            operationIdExtra = op(12).toByteArray().hex())
        live += c
        registry.onAdded(c)
        val u = updates().last()
        assertEquals(OperationKind.OPERATION_KIND_CALL_DIAL, u.kind)
        assertEquals(OperationState.OPERATION_STATE_COMPLETED, u.state)
        val st = out.last { it.hasCallState() }.callState
        assertEquals(op(12), st.operationId)
        assertEquals(st.callRef, u.callRef)
    }

    @Test fun anEmergencyNumberIsRefusedWithoutDialing() {
        ready()
        router.onEnvelope(cmd(op(13)) { it.setCallDial(CallDial.newBuilder().setSimRef(simRef()).setNumber("112")) })
        assertTrue(placed.isEmpty())
        val u = updates().last()
        assertEquals(OperationState.OPERATION_STATE_REFUSED, u.state)
        assertEquals(ErrorCode.ERROR_CODE_EMERGENCY_NUMBER_REFUSED, u.errorCode)
    }

    @Test fun aDialWithoutAnObservedCallEndsAsOutcomeUnknownAndIsNeverRedialed() {
        ready()
        val e = cmd(op(14)) { it.setCallDial(CallDial.newBuilder().setSimRef(simRef()).setNumber(Synthetic.NUMBER_B)) }
        router.onEnvelope(e)
        scheduler.advance(16_000) // the executor's place deadline expires the operation
        scheduler.advance(1_000) // the router's next poll of the journal sends it
        assertEquals(OperationState.OPERATION_STATE_OUTCOME_UNKNOWN, updates().last().state)
        router.onEnvelope(e)
        assertEquals(1, placed.size)
    }

    @Test fun aMissedCallIsReported() {
        ready()
        val (c, ref) = ringing()
        c.becomes(Call.STATE_DISCONNECTED, TelecomCause.MISSED)
        val m = out.last { it.hasMissedCall() }.missedCall
        assertEquals(ref, m.callRef)
        assertEquals(Synthetic.NUMBER_A, m.number)
    }

    @Test fun updatesWaitForTheNextSessionWhenTheLinkIsDown() {
        ready()
        val (c, ref) = ringing()
        router.onEnvelope(callCommand(op(15), ref, CallAction.CALL_ACTION_ANSWER))
        router.onLinkState(LinkState.RECONNECTING)
        c.becomes(Call.STATE_ACTIVE)
        assertEquals(OperationState.OPERATION_STATE_SUBMITTED, updates().last().state)
        ready()
        assertEquals(OperationState.OPERATION_STATE_COMPLETED, updates().last().state)
        assertEquals("never executed again", listOf("answer"), c.actions)
    }

    // ---- USSD ----

    @Test fun ussdWithoutConsentIsRefused() {
        ready()
        router.onEnvelope(cmd(op(16)) { it.setUssdRequest(UssdRequest.newBuilder().setSimRef(simRef()).setCode("*100#")) })
        assertTrue(ussdSent.isEmpty())
        assertEquals(ErrorCode.ERROR_CODE_CONSENT_REQUIRED, updates().last().errorCode)
    }

    @Test fun ussdWithConsentAnswersOnceWithTheText() {
        consent = true
        ready()
        router.onEnvelope(cmd(op(17)) { it.setUssdRequest(UssdRequest.newBuilder().setSimRef(simRef()).setCode("*100#")) })
        assertEquals(listOf("*100#"), ussdSent)
        assertEquals(OperationState.OPERATION_STATE_SUBMITTED, updates().last().state)
        ussdAnswer!!("synthetic balance text")
        assertEquals("synthetic balance text", out.last { it.hasUssdResponse() }.ussdResponse.text)
        assertEquals(UssdEndReason.USSD_END_REASON_COMPLETED, out.last { it.hasUssdSessionEnded() }.ussdSessionEnded.reason)
        assertEquals(OperationState.OPERATION_STATE_COMPLETED, updates().last().state)
    }

    // ---- sync ----

    @Test fun smsPagesFollowTheCursor() {
        data.sms += (1L..5L).map { sms(it) }
        ready()
        val first = cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(2)) }
        router.onEnvelope(first)
        val p1 = out.last().smsPage
        assertEquals(first.messageId, out.last().correlationId)
        assertEquals(listOf(1L, 2L), p1.messagesList.map { it.id })
        assertTrue(p1.hasMore)
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(10).setCursor(p1.nextCursor)) })
        val p2 = out.last().smsPage
        assertEquals(listOf(3L, 4L, 5L), p2.messagesList.map { it.id })
        assertFalse(p2.hasMore)
    }

    @Test fun aForeignCursorIsInvalid() {
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(2)
            .setCursor(ByteString.copyFrom(ByteArray(16) { 1 }))) })
        assertEquals(ErrorCode.ERROR_CODE_CURSOR_INVALID, errors().last().code)
    }

    @Test fun fetchIdsReturnsExactlyThoseIds() {
        data.sms += (1L..9L).map { sms(it) }
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(10)
            .addFetchIds(IdRange.newBuilder().setFirst(2).setLast(3)).addFetchIds(IdRange.newBuilder().setFirst(7).setLast(7))) })
        assertEquals(listOf(2L, 3L, 7L), out.last().smsPage.messagesList.map { it.id })
    }

    @Test fun contactsAndCallLogPage() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        data.contacts += ContactRecord(4, "Synthetic Contact", listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null)), false)
        data.callLog += CallLogEntry(8, Synthetic.NUMBER_B, null, 5_000, 30, CallLogType.MISSED, Synthetic.SUB_A)
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS).setPageSize(10)) })
        assertEquals(4L, out.last().contactsPage.contactsList.single().id)
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CALL_LOG).setPageSize(10)) })
        val e = out.last().callLogPage.entriesList.single()
        assertEquals(8L, e.id)
        assertEquals(Synthetic.NUMBER_B, e.number)
    }

    @Test fun contactsCarryTheirStableIdAndRevision() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        val phone = listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null))
        data.contacts += ContactRecord(4, "Synthetic Contact A", phone, false, stableId = "5c".repeat(16), revision = 77)
        data.contacts += ContactRecord(5, "Synthetic Contact B", phone, false, stableId = "", revision = 0)
        data.contacts += ContactRecord(6, "Synthetic Contact C", phone, false, stableId = "5c0d", revision = -3) // malformed
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS).setPageSize(10)) })
        val page = out.last().contactsPage.contactsList.associateBy { it.id }
        assertEquals(ByteString.copyFrom(ByteArray(16) { 0x5c }), page.getValue(4).stableId)
        assertEquals(77L, page.getValue(4).revision)
        assertTrue("no lookup key: no stable id", page.getValue(5).stableId.isEmpty)
        assertTrue("never a malformed id on the wire", page.getValue(6).stableId.isEmpty)
        assertEquals(0L, page.getValue(6).revision)
    }

    @Test fun aRefusedContactsReadIsAnsweredAsRefusedNeverAsEmpty() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        data.contacts += ContactRecord(4, "Synthetic Contact", listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null)), false)
        data.contactsReadable = false // granted, but the provider refuses (revoked meanwhile)
        ready()
        out.clear()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS).setPageSize(10)) })
        router.onEnvelope(cmd { it.setReconcileRequest(ReconcileRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS)
            .setWindow(IdRange.newBuilder().setFirst(1).setLast(100)).addHeld(IdRange.newBuilder().setFirst(4).setLast(4))) })
        assertTrue("no empty page", out.none { it.hasContactsPage() })
        assertTrue("no reconcile result that removes everything", out.none { it.hasReconcileResult() })
        assertEquals(listOf(ErrorCode.ERROR_CODE_PERMISSION_REVOKED, ErrorCode.ERROR_CODE_PERMISSION_REVOKED), errors().map { it.code })
    }

    /** Two aggregates sharing one lookup key (review M1): a repeated stable id would make the iPhone reject the page. */
    @Test fun aStableIdTwoAggregatesShareIsSentForTheLowestRowIdOnly() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        val phone = listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null))
        data.contacts += ContactRecord(7, "Synthetic Contact B", phone, false, stableId = "5c".repeat(16), revision = 2)
        data.contacts += ContactRecord(4, "Synthetic Contact A", phone, false, stableId = "5c".repeat(16), revision = 1)
        data.contacts += ContactRecord(9, "Synthetic Contact C", phone, false, stableId = "5C".repeat(16), revision = 3)
        data.contacts += ContactRecord(5, "Synthetic Contact D", phone, false, stableId = "5d".repeat(16), revision = 4)
        ready()
        // One page: the companion's validator (in attach) rejects a page that repeats a stable id.
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS).setPageSize(10)) })
        val page = out.last().contactsPage.contactsList.associateBy { it.id }
        assertEquals(ByteString.copyFrom(ByteArray(16) { 0x5c }), page.getValue(4).stableId)
        assertTrue("a later row repeating it is sent without one", page.getValue(7).stableId.isEmpty)
        assertTrue("compared as bytes, not as text", page.getValue(9).stableId.isEmpty)
        assertEquals(ByteString.copyFrom(ByteArray(16) { 0x5d }), page.getValue(5).stableId)
        assertEquals("the contact itself is still sent", 2L, page.getValue(7).revision)
        // Across pages of one read too: only the lowest row id ever carries it.
        val ids = HashMap<Long, ByteString>()
        var cursor = ByteString.EMPTY
        do {
            val p = syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 1, 0, cursor).contactsPage
            p.contactsList.forEach { ids[it.id] = it.stableId }
            cursor = p.nextCursor
        } while (p.hasMore)
        assertEquals(listOf(4L, 5L), ids.filterValues { !it.isEmpty }.keys.sorted())
    }

    /** One fetch series (pages of 50) reads the address book once per version (review m7). */
    @Test fun aFetchSeriesReadsTheAddressBookOncePerVersion() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        val phone = listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null))
        for (i in 1L..5L) data.contacts += ContactRecord(i, "Synthetic Contact $i", phone, false, stableId = "%032x".format(i), revision = i)
        ready()
        val epoch = epochs.id()!!
        val p1 = syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, ByteString.EMPTY).contactsPage
        val p2 = syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, p1.nextCursor).contactsPage
        assertEquals("the second page comes from the kept read", listOf(epoch), data.contactsReads)
        data.contactsVersion = "book-2" // an edit between pages: a new read
        val p3 = syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, p2.nextCursor).contactsPage
        assertFalse(p3.hasMore)
        assertEquals(2, data.contactsReads.size)
        // The series ended: the next one reads again.
        syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, ByteString.EMPTY)
        assertEquals(3, data.contactsReads.size)
        // Bounded in time ...
        clock.advance(CommandRouter.CONTACTS_READ_KEEP_MS)
        syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, ByteString.EMPTY)
        assertEquals(4, data.contactsReads.size)
        // ... dropped at the session's end ...
        router.onLinkState(LinkState.RECONNECTING)
        ready()
        syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, ByteString.EMPTY)
        assertEquals(5, data.contactsReads.size)
        // ... and never served to another pairing (Unpair, then a new pairing).
        unpair()
        auth = PairingAuthorization.Authorized("peer-key-hash-2")
        router.onLinkState(LinkState.RECONNECTING)
        ready()
        val next = epochs.id()!!
        assertTrue(next != epoch)
        syncRequest(SyncDataset.SYNC_DATASET_CONTACTS, 2, 0, ByteString.EMPTY)
        assertEquals("keyed for the new pairing's epoch", next, data.contactsReads.last())
        // A permission revoked mid-series: the version is unreadable too, so the kept read is not served.
        data.contactsReadable = false
        data.contactsVersion = ""
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CONTACTS).setPageSize(2)) })
        assertEquals(ErrorCode.ERROR_CODE_PERMISSION_REVOKED, errors().last().code)
    }

    private fun contactsChanges() = out.filter { it.hasDatasetChanged() && it.datasetChanged.dataset == SyncDataset.SYNC_DATASET_CONTACTS }

    @Test fun contactsDebounceBoundariesArePinned() {
        assertEquals(3_000L, CommandRouter.CONTACTS_QUIET_MS)
        assertEquals(30_000L, CommandRouter.CONTACTS_MAX_DELAY_MS)
        access.permissions += TelephonyPermission.READ_CONTACTS
        ready()
        data.contactsVersion = "book-2"
        // A change every second from t = 0 to t = 29 s: the check runs at exactly t = 30 s, not a millisecond earlier.
        for (i in 0 until 29) {
            data.sink!!.onContactsChanged()
            scheduler.advance(1_000)
        }
        data.sink!!.onContactsChanged()
        scheduler.advance(999)
        assertEquals(0, contactsChanges().size)
        scheduler.advance(1)
        assertEquals(1, contactsChanges().size)
        // A single change: checked at exactly 3 s.
        data.contactsVersion = "book-3"
        data.sink!!.onContactsChanged()
        scheduler.advance(2_999)
        assertEquals(1, contactsChanges().size)
        scheduler.advance(1)
        assertEquals(2, contactsChanges().size)
    }

    /** Events have no acknowledgement: a change whose event could not be handed to the link is sent again (review m1). */
    @Test fun aContactsChangeThatCouldNotBeSentIsSentAgainAtTheNextCheck() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        ready()
        val key = EventSequence.contactsKeyFor(epochs.id()!!)
        data.contactsVersion = "book-2"
        linkUp = false
        data.sink!!.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        assertEquals(0, contactsChanges().size)
        assertEquals("not recorded as seen", setOf("book-1"), store.strings[key])
        linkUp = true
        data.sink!!.onContactsChanged() // provider noise or the next edit: the version still differs
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        assertEquals(1, contactsChanges().size)
        assertEquals(setOf("book-2"), store.strings[key])
        // Also at the next activation when nothing else changes.
        data.contactsVersion = "book-3"
        linkUp = false
        data.sink!!.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        linkUp = true
        router.onLinkState(LinkState.RECONNECTING)
        ready()
        assertEquals(2, contactsChanges().size)
        assertEquals(setOf("book-3"), store.strings[key])
    }

    @Test fun contactsChangesAreDebouncedAndSentOnlyWhenTheBookMoved() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        ready()
        assertEquals("the pairing's first session only records the version", 0, contactsChanges().size)
        // Provider noise that changes no version (usage counters, sync state): nothing.
        data.sink!!.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        assertEquals(0, contactsChanges().size)
        // An edit reported as a burst: one event once the provider has been quiet for CONTACTS_QUIET_MS.
        data.contactsVersion = "book-2"
        data.sink!!.onContactsChanged()
        scheduler.advance(1_000)
        data.sink!!.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS - 1)
        assertEquals("still settling", 0, contactsChanges().size)
        scheduler.advance(1)
        assertEquals(1, contactsChanges().size)
        val first = contactsChanges().single().datasetChanged.eventSeq
        // A long account sync: changes every 2 s for 40 s still give a check at most CONTACTS_MAX_DELAY_MS after its start.
        data.contactsVersion = "book-3"
        for (i in 0 until 20) {
            data.sink!!.onContactsChanged()
            scheduler.advance(2_000)
        }
        assertEquals(2, contactsChanges().size)
        assertEquals(first + 1, contactsChanges().last().datasetChanged.eventSeq)
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        assertEquals("the same version is not reported twice", 2, contactsChanges().size)
        // An unreadable book (permission off) reports and records nothing.
        data.contactsVersion = ""
        data.sink!!.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_QUIET_MS)
        assertEquals(2, contactsChanges().size)
        assertTrue(cmdLog.all.contains("DATASET_CHANGED"))
        assertFalse("counts and enums only", cmdLog.all.contains("Synthetic") || cmdLog.all.contains("book-"))
    }

    @Test fun contactsEditedWhileNoSessionRanAreReportedAtTheNextActivation() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        ready()
        router.onLinkState(LinkState.RECONNECTING)
        data.contactsVersion = "book-2" // edited while the iPhone was away (no observer runs without a session)
        scheduler.advance(60_000)
        assertEquals(0, contactsChanges().size)
        ready()
        assertEquals(1, contactsChanges().size)
        // Kept per pairing on disk, so a restarted process compares with what the pairing saw.
        assertEquals(setOf("book-2"), store.strings[EventSequence.contactsKeyFor(epochs.id()!!)])
        assertTrue(epochKeys().any { it.startsWith(EventSequence.CONTACTS_KEY_PREFIX) })
        unpair()
        router.onLinkState(LinkState.RECONNECTING)
        assertEquals("removed with the pairing", emptyList<String>(), epochKeys())
    }

    @Test fun aChangeReportedAfterTheSessionEndedIsDropped() {
        access.permissions += TelephonyPermission.READ_CONTACTS
        ready()
        val sink = data.sink!!
        data.contactsVersion = "book-2"
        sink.onContactsChanged()
        router.onLinkState(LinkState.RECONNECTING)
        scheduler.advance(CommandRouter.CONTACTS_MAX_DELAY_MS)
        sink.onContactsChanged()
        scheduler.advance(CommandRouter.CONTACTS_MAX_DELAY_MS)
        assertEquals(0, contactsChanges().size)
    }

    // ---- sync window (min_timestamp_ms): applied in the provider query, before the page limit ----

    @Test fun aWindowedFirstSyncStartsAtTheFirstRowInsideTheWindow() {
        // The phone's oldest rows (ids 1-6) are older than the window: the first page must not come back empty and final.
        data.sms += (1L..6L).map { smsAt(it, inWindow = false) } + (7L..10L).map { smsAt(it, inWindow = true) }
        ready()
        val p1 = smsSync(2, windowStart)
        assertEquals(listOf(7L, 8L), p1.messagesList.map { it.id })
        assertTrue("more rows inside the window", p1.hasMore)
        assertEquals(8L, cursorId(p1.nextCursor, SyncDataset.SYNC_DATASET_SMS))
        val p2 = smsSync(2, windowStart, p1.nextCursor)
        assertEquals(listOf(9L, 10L), p2.messagesList.map { it.id })
        assertFalse(p2.hasMore)
        assertEquals(10L, cursorId(p2.nextCursor, SyncDataset.SYNC_DATASET_SMS))
    }

    @Test fun aPageWhoseRowsAreOnlyPartlyInsideTheWindowKeepsHasMore() {
        // Inside the window: 2, 3, 5, 7, 8; outside: 1, 4, 6 (dates interleaved with ids, as after a restore).
        val inside = setOf(2L, 3L, 5L, 7L, 8L)
        data.sms += (1L..8L).map { smsAt(it, it in inside) }
        ready()
        val pages = ArrayList<Pair<List<Long>, Boolean>>()
        var cursor = ByteString.EMPTY
        do {
            val p = smsSync(2, windowStart, cursor)
            pages += p.messagesList.map { it.id } to p.hasMore
            cursor = p.nextCursor
        } while (p.hasMore && pages.size < 10)
        assertEquals(listOf(listOf(2L, 3L) to true, listOf(5L, 7L) to true, listOf(8L) to false), pages)
        assertEquals(8L, cursorId(cursor, SyncDataset.SYNC_DATASET_SMS))
    }

    @Test fun anEmptyOrAllOldHistoryEndsWithoutMovingTheCursor() {
        ready()
        val empty = smsSync(2, windowStart)
        assertTrue(empty.messagesList.isEmpty())
        assertFalse(empty.hasMore)
        assertEquals(0L, cursorId(empty.nextCursor, SyncDataset.SYNC_DATASET_SMS))
        // Every row is older than the window: nothing to send, and the cursor stays where it was ...
        data.sms += (1L..5L).map { smsAt(it, inWindow = false) }
        val old = smsSync(2, windowStart, empty.nextCursor)
        assertTrue(old.messagesList.isEmpty())
        assertFalse(old.hasMore)
        assertEquals("not moved past rows outside the window", 0L, cursorId(old.nextCursor, SyncDataset.SYNC_DATASET_SMS))
        // ... so a later request without a window (min_timestamp_ms 0) still pages through those rows from that cursor.
        val later = smsSync(2, 0, old.nextCursor)
        assertEquals(listOf(1L, 2L), later.messagesList.map { it.id })
        assertTrue(later.hasMore)
    }

    @Test fun rowsOutsideTheWindowAboveTheCursorStayReachableWithoutAWindow() {
        data.sms += (1L..3L).map { smsAt(it, inWindow = true) } + (4L..6L).map { smsAt(it, inWindow = false) }
        ready()
        val p = smsSync(5, windowStart)
        assertEquals(listOf(1L, 2L, 3L), p.messagesList.map { it.id })
        assertFalse(p.hasMore)
        assertEquals("the cursor stops at the last row sent", 3L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_SMS))
        val q = smsSync(5, 0, p.nextCursor)
        assertEquals(listOf(4L, 5L, 6L), q.messagesList.map { it.id })
    }

    @Test fun aWindowPastLongMaxValueMatchesNoRow() {
        data.sms += (1L..3L).map { smsAt(it, inWindow = true) }
        ready()
        val p = smsSync(2, -1L) // uint64 max on the wire: a bound in the far future, not "no bound"
        assertTrue(p.messagesList.isEmpty())
        assertFalse(p.hasMore)
        assertEquals(0L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_SMS))
    }

    @Test fun smsFetchIdsIsNotWindowed() {
        data.sms += (1L..4L).map { smsAt(it, inWindow = it > 2) }
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(10)
            .setMinTimestampMs(windowStart).addFetchIds(IdRange.newBuilder().setFirst(1).setLast(3))) })
        assertEquals(listOf(1L, 2L, 3L), out.last().smsPage.messagesList.map { it.id })
    }

    @Test fun callLogPagesAfterACursorApplyTheWindowBeforeTheLimit() {
        val inside = setOf(3L, 5L, 7L, 8L, 9L)
        data.callLog += (2L..9L).map { callAt(it, it in inside) }
        ready()
        val pages = ArrayList<Pair<List<Long>, Boolean>>()
        var cursor = cursorAt(SyncDataset.SYNC_DATASET_CALL_LOG, 1)
        do {
            val p = callSync(2, windowStart, cursor)
            pages += p.entriesList.map { it.id } to p.hasMore
            cursor = p.nextCursor
        } while (p.hasMore && pages.size < 10)
        assertEquals(listOf(listOf(3L, 5L) to true, listOf(7L, 8L) to true, listOf(9L) to false), pages)
        assertEquals(9L, cursorId(cursor, SyncDataset.SYNC_DATASET_CALL_LOG))
    }

    @Test fun recentCallsAreTheNewestRowsInsideTheWindowAndStillOnePage() {
        // Ids 5 and 6 carry old dates (e.g. restored from a backup): the newest page must not shrink to the one row
        // of ids 4-6 that is inside the window.
        data.callLog += (1L..4L).map { callAt(it, inWindow = true) } + (5L..6L).map { callAt(it, inWindow = false) }
        ready()
        val p = callSync(3, windowStart)
        assertEquals(listOf(2L, 3L, 4L), p.entriesList.map { it.id })
        assertFalse("recent calls: the newest page only (spec §18)", p.hasMore)
        // The cursor is the highest id at the read: 5 and 6 are outside the window, so no call inside it is passed.
        assertEquals(6L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
    }

    @Test fun anAllOldCallLogGivesAnEmptyRecentPageAndKeepsTheCursor() {
        data.callLog += (1L..4L).map { callAt(it, inWindow = false) }
        ready()
        val p = callSync(3, windowStart)
        assertTrue(p.entriesList.isEmpty())
        assertFalse(p.hasMore)
        assertEquals(0L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
        val q = callSync(3, 0, p.nextCursor) // still the empty cursor: the newest page, now without a window
        assertEquals(listOf(2L, 3L, 4L), q.entriesList.map { it.id })
        assertFalse(q.hasMore)
    }

    @Test fun recentCallsMoveTheCursorPastOldDatedRowsWrittenAfterThem() {
        // Calls 1-4 are inside the window; 5-40 carry old dates but were written later (e.g. a backup restored after
        // the recent calls). Recent calls (spec §18) are one page: the companion's next sync from that cursor, which
        // carries no window, must not page through the 36 old-dated rows as if they were new calls.
        data.callLog += (1L..4L).map { callAt(it, inWindow = true) } + (5L..40L).map { callAt(it, inWindow = false) }
        ready()
        val p = callSync(3, windowStart)
        assertEquals(listOf(2L, 3L, 4L), p.entriesList.map { it.id })
        assertFalse(p.hasMore)
        assertEquals("the highest id when the page was read", 40L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
        val q = callSync(3, 0, p.nextCursor)
        assertTrue("no old-dated rows paged in as new calls", q.entriesList.isEmpty())
        assertFalse(q.hasMore)
        assertEquals(40L, cursorId(q.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
        // A call written afterwards comes with the next incremental sync.
        data.callLog += callAt(41, inWindow = true)
        assertEquals(listOf(41L), callSync(3, 0, q.nextCursor).entriesList.map { it.id })
    }

    @Test fun aCallWrittenWhileRecentCallsAreReadIsNotPassed() {
        data.callLog += (1L..3L).map { callAt(it, inWindow = true) }
        // Written after the newest rows were read and before the page is sent: the cursor must not pass it.
        data.afterNewestRead = { data.callLog += callAt(4, inWindow = true) }
        ready()
        val p = callSync(5, windowStart)
        assertEquals(listOf(1L, 2L, 3L), p.entriesList.map { it.id })
        assertEquals(3L, cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
        data.afterNewestRead = null
        assertEquals(listOf(4L), callSync(5, 0, p.nextCursor).entriesList.map { it.id })
    }

    @Test fun aRecentPageCutByTheByteBudgetStopsAtItsLastRow() {
        // Calls 1-30 are inside the window, 31-35 carry old dates. A small peer record limit cuts the page: the
        // cursor stops at the last row sent and does not jump past calls inside the window that were not sent.
        data.callLog += (1L..30L).map { callAt(it, inWindow = true) } + (31L..35L).map { callAt(it, inWindow = false) }
        ready(sendLimit = 3_072)
        val p = callSync(50, windowStart)
        val sent = p.entriesList.map { it.id }
        assertTrue("the byte budget cut the page (${sent.size} rows)", sent.size in 1..29)
        assertEquals((1L..sent.size.toLong()).toList(), sent)
        assertFalse("recent calls: one page", p.hasMore)
        assertEquals(sent.last(), cursorId(p.nextCursor, SyncDataset.SYNC_DATASET_CALL_LOG))
        assertEquals("the calls not sent come next", sent.last() + 1, callSync(50, windowStart, p.nextCursor).entriesList.first().id)
    }

    @Test fun callLogFetchIdsReturnsExactlyThoseIdsFromTheFirstIdAndUnwindowed() {
        data.callLog += (1L..6L).map { callAt(it, inWindow = it > 3) }
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_CALL_LOG).setPageSize(10)
            .setMinTimestampMs(windowStart).addFetchIds(IdRange.newBuilder().setFirst(1).setLast(2))
            .addFetchIds(IdRange.newBuilder().setFirst(5).setLast(5))) })
        assertEquals(listOf(1L, 2L, 5L), out.last().callLogPage.entriesList.map { it.id })
        assertFalse(out.last().callLogPage.hasMore)
    }

    @Test fun fetchIdsSendsEachRequestedIdOnceAcrossIdGaps() {
        data.sms += listOf(1L, 3L, 4L, 5L, 10L).map { sms(it) }
        data.callLog += listOf(1L, 3L, 4L, 5L, 10L).map { callAt(it, inWindow = true) }
        ready()
        fun fetch(d: SyncDataset, size: Int, vararg ranges: Pair<Long, Long>) = cmd {
            it.setSyncRequest(SyncRequest.newBuilder().setDataset(d).setPageSize(size)
                .addAllFetchIds(ranges.map { (a, b) -> IdRange.newBuilder().setFirst(a).setLast(b).build() }))
        }
        for (d in listOf(SyncDataset.SYNC_DATASET_SMS, SyncDataset.SYNC_DATASET_CALL_LOG)) {
            fun ids() = if (d == SyncDataset.SYNC_DATASET_SMS) out.last().smsPage.messagesList.map { it.id }
                else out.last().callLogPage.entriesList.map { it.id }
            fun more() = if (d == SyncDataset.SYNC_DATASET_SMS) out.last().smsPage.hasMore else out.last().callLogPage.hasMore
            // Id 2 is gone: reading two rows after id 0 also returns 3, which belongs to the next range (sent once).
            router.onEnvelope(fetch(d, 10, 1L to 2L, 3L to 3L))
            assertEquals("$d", listOf(1L, 3L), ids())
            // Rows read for one range but outside it (4, 5) do not use up the page: the next range is still read.
            router.onEnvelope(fetch(d, 2, 1L to 3L, 10L to 10L))
            assertEquals("$d", listOf(1L, 3L), ids())
            assertTrue("$d: id 10 is still to come", more())
            router.onEnvelope(fetch(d, 2, 1L to 2L, 10L to 10L))
            assertEquals("$d", listOf(1L, 10L), ids())
            assertFalse("$d", more())
        }
    }

    @Test fun syncWithoutPermissionIsRefused() {
        access.permissions -= TelephonyPermission.READ_SMS
        ready()
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(2)) })
        assertEquals(ErrorCode.ERROR_CODE_PERMISSION_REVOKED, errors().last().code)
    }

    @Test fun reconcileListsRemovedAndMissing() {
        data.sms += listOf(1L, 2L, 4L, 5L).map { sms(it) }
        ready()
        router.onEnvelope(cmd { it.setReconcileRequest(ReconcileRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS)
            .setWindow(IdRange.newBuilder().setFirst(1).setLast(5))
            .addHeld(IdRange.newBuilder().setFirst(1).setLast(3))) })
        val r = out.last().reconcileResult
        assertEquals(listOf(3L to 3L), r.removedList.map { it.first to it.last })
        assertEquals(listOf(4L to 5L), r.missingList.map { it.first to it.last })
    }

    // ---- epochs ----

    @Test fun anOldPairingsOperationNeverRunsOrReplaysInANewPairing() {
        ready()
        router.onEnvelope(smsSend(op(20)))
        assertEquals(1, smsSent.size)
        val epoch1 = store.strings[AuthorizationEpochs.KEY]!!.single()
        // Unpair (the router sees no pairing), then a new pairing of the same iPhone.
        auth = PairingAuthorization.None
        router.onEnvelope(smsSend(op(21)))
        router.onLinkState(LinkState.RECONNECTING)
        router.onPairingConfirmed()
        auth = PairingAuthorization.Authorized("peer-key-hash-1")
        out.clear()
        ready()
        assertFalse("a new epoch", store.strings[AuthorizationEpochs.KEY]!!.single() == epoch1)
        router.onEnvelope(smsSend(op(20)))
        assertEquals("not sent again", 1, smsSent.size)
        assertEquals(ErrorCode.ERROR_CODE_PEER_UNPAIRED, errors().last().code)
        assertTrue("not a replay of the old state", updates().isEmpty())
        router.onEnvelope(smsSend(op(22)))
        assertEquals("a new operation runs", 2, smsSent.size)
    }

    @Test fun aRepairingWithoutAnObservedUnpairStillStartsANewEpoch() {
        ready()
        router.onEnvelope(smsSend(op(40)))
        assertEquals(1, smsSent.size)
        // The same iPhone pairs again (a PAIRING session reached key confirmation); the router never saw "no pairing".
        router.onLinkState(LinkState.RECONNECTING)
        router.onLinkState(LinkState.NEGOTIATING)
        router.onPairingConfirmed()
        router.onLinkState(LinkState.READY)
        router.onReady(1, 66_560, true)
        router.onEnvelope(smsSend(op(40)))
        assertEquals("not sent again", 1, smsSent.size)
        assertEquals(ErrorCode.ERROR_CODE_PEER_UNPAIRED, errors().last().code)
    }

    @Test fun aNewPairingStartsANewEpochEvenForTheSameKey() {
        val e1 = epochs.current("k")
        assertEquals(e1, epochs.current("k"))
        val e2 = epochs.beginPairing("k")
        assertFalse(e1 == e2)
        assertFalse(e2 == epochs.current("other-key"))
    }

    // ---- pairing boundary, epoch data, SMS boxes (PRIVACY_DATA_MAP RG18, RG3, RG10) ----

    @Test fun aNewPairingsFirstAuthorizedSessionStartsSmsEventsFromNow() {
        ready()
        assertEquals("a new epoch: the boundary comes before the subscription's poll", listOf("boundary", "subscribe"), data.order)
        // The same pairing again: a reconnect ...
        router.onLinkState(LinkState.RECONNECTING)
        ready()
        assertEquals(1, data.boundaries)
        // ... and a restarted process (a new router over the same store): missed rows are still reported there.
        val data2 = FakeData()
        val restarted = CommandRouter(calls, registry, missed, sms, ussd, journal, access, data2, { auth },
            AuthorizationEpochs(store, { bytes(16) }, cmdLog), SimRefs(store, bytes), CallRefs(bytes), EventSequence(store),
            { clock.elapsed }, { clock.wall }, scheduler, cmdLog)
        restarted.attach({ it() }) { _, _ -> true }
        restarted.onLinkState(LinkState.NEGOTIATING)
        restarted.onLinkState(LinkState.READY)
        restarted.onReady(1, 66_560, true)
        assertEquals(listOf("subscribe"), data2.order)
        // A new pairing (a PAIRING session confirmed, also of the same iPhone), and a pairing of another iPhone.
        router.onLinkState(LinkState.RECONNECTING)
        router.onPairingConfirmed()
        ready()
        assertEquals(2, data.boundaries)
        router.onLinkState(LinkState.RECONNECTING)
        auth = PairingAuthorization.Authorized("peer-key-hash-2")
        ready()
        assertEquals(3, data.boundaries)
        // No pairing (unpaired): nothing runs, no boundary from the router (Unpair moves the cursor itself).
        router.onLinkState(LinkState.RECONNECTING)
        auth = PairingAuthorization.None
        ready()
        assertEquals(3, data.boundaries)
    }

    @Test fun aProcessEndingAtTheBoundaryRepeatsItAtTheNextStart() {
        // The boundary (prefs `telephony`) and the epoch (prefs `commands`) are two writes: the process ends between them.
        data.endProcessAtBoundary = true
        try {
            ready()
            fail("the process ended")
        } catch (e: ProcessEnded) {
            // expected
        }
        assertEquals("the new pairing's epoch is stored only after its boundary", null, epochs.id())
        val again = FakeData()
        restartedRouter(again).readyNow()
        assertEquals("so the restarted process runs the boundary again, before the poll", listOf("boundary", "subscribe"), again.order)
        assertNotNull(epochs.id())
    }

    @Test fun anUnpairLandingBeforeTheEpochLookupRunsNothingAndLeavesNothing() {
        ready()
        out.clear()
        unpairAfterRead = authReads + 1 // the router read "paired"; the Unpair's revoke runs before its epoch lookup
        data.sink!!.onSms(sms(10))
        assertTrue("no event for the unpaired iPhone", out.none { it.hasSmsEvent() })
        assertEquals("no epoch with the former iPhone key's hash, no epoch data", emptyList<String>(), epochKeys())
        router.onLinkState(LinkState.RECONNECTING) // CLOSE_SESSION
        assertEquals(emptyList<String>(), epochKeys())
    }

    @Test fun anUnpairLandingAfterTheRecheckIsCleanedUpWhenTheSessionCloses() {
        ready()
        unpairAfterRead = authReads + 2 // after the router's second look: its event sequence is written after the revoke
        data.sink!!.onSms(sms(10))
        router.onLinkState(LinkState.RECONNECTING) // CLOSE_SESSION, which follows every Unpair on this thread
        assertEquals(emptyList<String>(), epochKeys())
    }

    @Test fun aSessionChangeWithNoPairingRemovesALeftoverEpochSoTheSameIphonesNextPairingGetsItsBoundary() {
        ready()
        val first = epochs.id()!!
        // A restart finds the stored trust unreadable (REPAIR_REQUIRED): no pairing, and no Unpair cleanup ran.
        auth = PairingAuthorization.None
        restartedRouter(FakeData()).onLinkState(LinkState.DISCOVERING)
        assertEquals("the former iPhone key's hash is gone", null, epochs.id())
        assertEquals(emptyList<String>(), epochKeys())
        // The same iPhone pairs again; the process restarts before that pairing's first authorized session.
        auth = PairingAuthorization.Authorized("peer-key-hash-1")
        val again = FakeData()
        restartedRouter(again).readyNow()
        assertEquals("a new epoch, with its boundary", listOf("boundary", "subscribe"), again.order)
        assertFalse(epochs.id() == first)
    }

    @Test fun onlyInboxRowsAreReceivedEvents() {
        ready()
        for ((i, box) in listOf(SmsBox.SENT, SmsBox.OUTBOX, SmsBox.DRAFT, SmsBox.FAILED, SmsBox.QUEUED, SmsBox.OTHER).withIndex()) {
            data.sink!!.onSms(sms(20L + i).copy(box = box))
        }
        assertTrue("the gateway's own sends and other boxes are no received message", out.none { it.hasSmsEvent() })
        data.sink!!.onSms(sms(30))
        val ev = out.filter { it.hasSmsEvent() }.map { it.smsEvent }
        assertEquals(listOf(30L), ev.map { it.message.id })
        assertEquals("skipped rows take no sequence number (no gap)", listOf(1L), ev.map { it.eventSeq })
    }

    @Test fun theActivationsRowsLeaveBeforeTheAnswerToARequestHandledAfterTheReady() {
        // The link thread handles every record of a unit in one drain, and GATT writes are queued to it in order, so a
        // request the iPhone sent at READY can be handled right after the Ready, before anything posted meanwhile. The
        // rows of the subscription's first poll (reported inside subscribe, as AndroidGatewayData's poll does) must leave
        // before its answer: the iPhone's opening, which counts them as backlog, ends at its first answer (MESSAGES.md
        // §5.3, PRIVACY_DATA_MAP RG18).
        queuePosts = true
        data.sms += listOf(sms(10), sms(11))
        data.atSubscribe = listOf(sms(10), sms(11))
        ready() // the Ready record: activation, subscription, its poll
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(SyncDataset.SYNC_DATASET_SMS).setPageSize(10)) })
        runQueued()
        val kinds = out.map { it.bodyCase }
        val page = kinds.indexOf(Envelope.BodyCase.SMS_PAGE)
        val events = kinds.indices.filter { kinds[it] == Envelope.BodyCase.SMS_EVENT }
        assertEquals(kinds.toString(), 2, events.size)
        assertTrue(kinds.toString(), page >= 0 && events.all { it < page })
        // A row the observer reports later (from another thread) is still posted to the link thread.
        data.sink!!.onSms(sms(12))
        assertEquals(2, out.count { it.hasSmsEvent() })
        runQueued()
        assertEquals(listOf(10L, 11L, 12L), out.filter { it.hasSmsEvent() }.map { it.smsEvent.message.id })
        assertEquals(listOf(1L, 2L, 3L), out.filter { it.hasSmsEvent() }.map { it.smsEvent.eventSeq })
    }

    @Test fun aRowPolledForAnEarlierSessionIsNotSentInALaterOne() {
        ready()
        val earlier = data.sink!!
        router.onLinkState(LinkState.RECONNECTING)
        router.onPairingConfirmed()
        ready()
        earlier.onSms(sms(40)) // read by a poll of the earlier subscription, posted after the new session began
        assertTrue(out.none { it.hasSmsEvent() })
        data.sink!!.onSms(sms(41))
        assertEquals(listOf(41L), out.filter { it.hasSmsEvent() }.map { it.smsEvent.message.id })
    }

    @Test fun unpairRemovesTheEpochWithItsSimRefsAndEventSequences() {
        ready()
        simRef()
        data.sink!!.onSms(sms(10))
        val epoch = epochs.id()!!
        assertTrue(store.strings.containsKey(SimRefs.keyFor(epoch)))
        assertTrue(store.longs.containsKey(EventSequence.keyFor(epoch)))
        assertTrue("the contacts version the pairing saw", store.strings.containsKey(EventSequence.contactsKeyFor(epoch)))
        // Unpair (GatewayPairing FORGET_PEER: the pin goes, then CommandHost.forgetPairing revokes).
        auth = PairingAuthorization.None
        epochs.revoke()
        assertEquals(null, epochs.id())
        assertFalse(store.strings.containsKey(AuthorizationEpochs.KEY))
        assertTrue("no pairing-linked key is left", (store.strings.keys + store.longs.keys).none { it.startsWith("cmd_") })
        assertTrue(cmdLog.all.contains("EPOCH_REVOKED removed=3"))
        // A command of the closing session runs nothing and writes nothing back.
        out.clear()
        router.onEnvelope(cmd { it.setStatusRequest(StatusRequest.getDefaultInstance()) })
        assertTrue(out.isEmpty())
        assertTrue((store.strings.keys + store.longs.keys).none { it.startsWith("cmd_") })
        // A later pairing starts from nothing: a new epoch, new SIM references, the event sequence from 1.
        router.onLinkState(LinkState.RECONNECTING)
        router.onPairingConfirmed()
        auth = PairingAuthorization.Authorized("peer-key-hash-1")
        out.clear()
        ready()
        assertFalse(epochs.id() == epoch)
        data.sink!!.onSms(sms(11))
        assertEquals(1L, out.last { it.hasSmsEvent() }.smsEvent.eventSeq)
        router.onEnvelope(smsSend(op(50)))
        assertEquals(1, smsSent.size)
    }

    @Test fun aNewEpochRemovesWhatEarlierEpochsLeftAndAReconnectKeepsItsOwn() {
        // Left by a build before this rule, or by a write that raced an Unpair.
        val old = "00".repeat(16)
        store.strings[SimRefs.keyFor(old)] = setOf("1:abcd")
        store.longs[EventSequence.keyFor(old)] = 7
        ready()
        val epoch = epochs.id()!!
        assertEquals(setOf(SimRefs.keyFor(epoch)), store.strings.keys.filter { it.startsWith(SimRefs.KEY_PREFIX) }.toSet())
        assertFalse(store.longs.containsKey(EventSequence.keyFor(old)))
        val ref = simRef()
        data.sink!!.onSms(sms(12))
        router.onLinkState(LinkState.RECONNECTING)
        out.clear()
        ready()
        assertEquals(epoch, epochs.id())
        assertEquals("the same pairing keeps its SIM references", ref, simRef())
        data.sink!!.onSms(sms(13))
        assertEquals("and its event sequence", 2L, out.last { it.hasSmsEvent() }.smsEvent.eventSeq)
    }

    // ---- privacy ----

    @Test fun noNumberTextOrDigitReachesTheLogs() {
        consent = true
        ready()
        router.onEnvelope(smsSend(op(30), body = Synthetic.PERSIAN_LONG))
        router.onEnvelope(cmd(op(31)) { it.setCallDial(CallDial.newBuilder().setSimRef(simRef()).setNumber(Synthetic.NUMBER_B)) })
        val (c, ref) = ringing()
        c.becomes(Call.STATE_ACTIVE)
        router.onEnvelope(callCommand(op(32), ref, CallAction.CALL_ACTION_DTMF, "7"))
        router.onEnvelope(cmd(op(33)) { it.setUssdRequest(UssdRequest.newBuilder().setSimRef(simRef()).setCode("*100#")) })
        ussdAnswer!!("synthetic balance text")
        data.sink!!.onSms(sms(40))
        val logs = cmdLog.all + "\n" + telLog.all
        for (secret in listOf(Synthetic.NUMBER_A, Synthetic.NUMBER_B, "0000000001", "0000000002", Synthetic.BODY,
            Synthetic.PERSIAN_LONG.take(10), "*100#", "synthetic balance")) {
            assertFalse("log contains $secret", logs.contains(secret))
        }
        // The DTMF digit as a whole field value; a bare "=7" would also match hex ids that start with 7 (the Swift twin
        // of this test failed that way on random ids, CI run 47410312802).
        assertFalse("log contains the DTMF digit", Regex("=7(\\s|$)", RegexOption.MULTILINE).containsMatchIn(logs))
    }

    // ---- freshness policy ----

    @Test fun freshnessUsesTheSessionClockTtlAndHorizon() {
        val p = CommandPolicy()
        assertTrue(p.horizonMs < JournalPolicy().retentionMillis)
        assertTrue(p.isFresh(1_000, 5_000, 6_000))
        assertTrue(p.isFresh(1_000, 5_000, 8_000)) // within tolerance
        assertFalse(p.isFresh(1_000, 5_000, 8_001))
        assertTrue(p.isFresh(0, 0, 31_000)) // ttl 0 = horizon
        assertFalse(p.isFresh(0, 0, 32_001))
        assertFalse(p.isFresh(0, 600_000, 33_000)) // a ttl over the horizon is clamped
        assertFalse(p.isFresh(10_000, 5_000, 7_000)) // from the future beyond tolerance
    }

    @Test(expected = IllegalArgumentException::class)
    fun aHorizonAsLongAsTheRetentionIsRejected() {
        CommandPolicy(horizonMs = JournalPolicy().retentionMillis)
    }

    @Test fun cursorsAreBoundToEpochAndDataset() {
        val epoch = "0123456789abcdef0123456789abcdef"
        val c = SyncCursor.encode(1, epoch, 77)
        assertEquals(77L, SyncCursor.decode(c, 1, epoch))
        assertEquals(null, SyncCursor.decode(c, 2, epoch))
        assertEquals(null, SyncCursor.decode(c, 1, "f" + epoch.drop(1)))
        assertEquals(0L, SyncCursor.decode(ByteArray(0), 1, epoch))
    }

    private fun sms(id: Long) = SmsMessage(id, 1, Synthetic.NUMBER_A, Synthetic.BODY, 1_000 + id, SmsBox.INBOX, false, Synthetic.SUB_A)

    /** A request's `min_timestamp_ms` (gateway wall clock): rows dated before it are outside the window. */
    private val windowStart = 5_000_000L
    private fun dateFor(id: Long, inWindow: Boolean) = if (inWindow) windowStart + id else 1_000 + id
    private fun smsAt(id: Long, inWindow: Boolean) =
        SmsMessage(id, 1, Synthetic.NUMBER_A, Synthetic.BODY, dateFor(id, inWindow), SmsBox.INBOX, false, Synthetic.SUB_A)
    private fun callAt(id: Long, inWindow: Boolean) =
        CallLogEntry(id, Synthetic.NUMBER_B, null, dateFor(id, inWindow), 30, CallLogType.INCOMING, Synthetic.SUB_A)

    private fun syncRequest(d: SyncDataset, size: Int, minMs: Long, cursor: ByteString): Envelope {
        router.onEnvelope(cmd { it.setSyncRequest(SyncRequest.newBuilder().setDataset(d).setPageSize(size).setMinTimestampMs(minMs)
            .setCursor(cursor)) })
        return out.last()
    }
    private fun smsSync(size: Int, minMs: Long, cursor: ByteString = ByteString.EMPTY) =
        syncRequest(SyncDataset.SYNC_DATASET_SMS, size, minMs, cursor).smsPage
    private fun callSync(size: Int, minMs: Long, cursor: ByteString = ByteString.EMPTY) =
        syncRequest(SyncDataset.SYNC_DATASET_CALL_LOG, size, minMs, cursor).callLogPage

    /** The last id in a cursor the router minted (its own encoding; read here only to check where paging resumes). */
    private fun cursorId(c: ByteString, d: SyncDataset) = SyncCursor.decode(c.toByteArray(), d.number, epochs.current("peer-key-hash-1"))
    private fun cursorAt(d: SyncDataset, id: Long) =
        ByteString.copyFrom(SyncCursor.encode(d.number, epochs.current("peer-key-hash-1"), id))

    private inner class FakeData : GatewayData {
        val sms = ArrayList<SmsMessage>()
        val callLog = ArrayList<CallLogEntry>()
        val contacts = ArrayList<ContactRecord>()
        var sink: GatewayData.Sink? = null
        override fun deviceStatus() = DeviceStatus(
            sims = listOf(SimStatus(Synthetic.SUB_A, 0, "SIM 1", "Synthetic Carrier", "zz", false, SignalBucket.GOOD, "LTE",
                ServiceBucket.IN_SERVICE, false)),
            defaultVoiceSubscriptionId = Synthetic.SUB_A, defaultSmsSubscriptionId = Synthetic.SUB_A,
            battery = BatteryBucket.MEDIUM, charging = false, rolesHeld = access.roles.toSet(),
            permissionsGranted = access.permissions.toSet())
        // As the provider queries: the window is part of the read, before the limit (rows are kept in id order).
        private fun <T> List<T>.inWindow(minDateMs: Long, date: (T) -> Long) = if (minDateMs > 0) filter { date(it) >= minDateMs } else this
        override fun smsAfter(afterId: Long, limit: Int, minDateMs: Long) =
            sms.inWindow(minDateMs) { it.dateMillis }.filter { it.providerId > afterId }.take(limit)
        override fun smsIds() = sms.map { it.providerId }
        override fun callLogAfter(afterId: Long, limit: Int, minDateMs: Long) =
            callLog.inWindow(minDateMs) { it.dateMillis }.filter { it.providerId > afterId }.take(limit)
        /** Runs once the newest rows were read (a call written while recent calls are being answered). */
        var afterNewestRead: (() -> Unit)? = null
        override fun callLogNewest(limit: Int, minDateMs: Long, maxId: Long?) =
            callLog.inWindow(minDateMs) { it.dateMillis }.filter { maxId == null || it.providerId <= maxId }.takeLast(limit)
                .also { afterNewestRead?.invoke() }
        override fun callLogMaxId() = callLog.maxOfOrNull { it.providerId } ?: 0L
        override fun callLogIds() = callLog.map { it.providerId }
        /** False: the provider refuses the read (permission revoked): null, never an empty address book. */
        var contactsReadable = true
        /** Full address-book reads, and the pairing epoch each was keyed for. */
        val contactsReads = ArrayList<String>()
        override fun contacts(epoch: String): List<ContactRecord>? {
            contactsReads += epoch
            return if (contactsReadable) contacts.toList() else null
        }
        /** The address book's version (`ContactsReader.version`); empty = unreadable. */
        var contactsVersion = "book-1"
        override fun contactsVersion() = contactsVersion
        override fun ussdConsent() = consent
        var boundaries = 0
        /** The order of pairing boundaries and subscriptions. */
        val order = ArrayList<String>()
        /** The process ends while the boundary runs. */
        var endProcessAtBoundary = false
        override fun smsEventsFromNow() {
            boundaries++; order += "boundary"
            if (endProcessAtBoundary) throw ProcessEnded()
        }
        /** Rows the subscription's first poll reports, before subscribe returns (as AndroidGatewayData's poll). */
        var atSubscribe: List<SmsMessage> = emptyList()
        override fun subscribe(sink: GatewayData.Sink) {
            this.sink = sink; order += "subscribe"
            for (m in atSubscribe) sink.onSms(m)
        }
        override fun unsubscribe() { sink = null }
    }
}

private class ProcessEnded : RuntimeException()

class RecordingCommandLog : CommandLog {
    val lines = ArrayList<String>()
    override fun event(event: CommandEvent, vararg fields: LogField) {
        lines += event.name + " " + fields.joinToString(" ")
    }
    val all: String get() = lines.joinToString("\n")
}
