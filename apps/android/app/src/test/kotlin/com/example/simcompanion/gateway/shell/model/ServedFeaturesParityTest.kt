package com.example.simcompanion.gateway.shell.model

import com.example.simcompanion.gateway.command.AuthorizationEpochs
import com.example.simcompanion.gateway.command.CallRefs
import com.example.simcompanion.gateway.command.CommandRouter
import com.example.simcompanion.gateway.command.EventSequence
import com.example.simcompanion.gateway.command.GatewayData
import com.example.simcompanion.gateway.command.PairingAuthorization
import com.example.simcompanion.gateway.command.RecordingCommandLog
import com.example.simcompanion.gateway.command.SimRefs
import com.example.simcompanion.gateway.shell.model.ServedFeatures.Feature
import com.example.simcompanion.gateway.shell.model.ServedFeatures.State
import com.example.simcompanion.gateway.telephony.FakeAccess
import com.example.simcompanion.gateway.telephony.FakeClock
import com.example.simcompanion.gateway.telephony.FakeSims
import com.example.simcompanion.gateway.telephony.ManualScheduler
import com.example.simcompanion.gateway.telephony.MemoryJournalStore
import com.example.simcompanion.gateway.telephony.MemoryKeyValueStore
import com.example.simcompanion.gateway.telephony.RecordingLog
import com.example.simcompanion.gateway.telephony.calllog.CallLogEntry
import com.example.simcompanion.gateway.telephony.calls.CallCommandExecutor
import com.example.simcompanion.gateway.telephony.calls.CallPlacer
import com.example.simcompanion.gateway.telephony.calls.CallRegistry
import com.example.simcompanion.gateway.telephony.calls.CallTimeouts
import com.example.simcompanion.gateway.telephony.calls.MissedCallTracker
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.contacts.ContactRecord
import com.example.simcompanion.gateway.telephony.device.DeviceStatus
import com.example.simcompanion.gateway.telephony.fingerprinter
import com.example.simcompanion.gateway.telephony.journal.OperationJournal
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.sms.SmsSendExecutor
import com.example.simcompanion.gateway.telephony.sms.SmsTimeouts
import com.example.simcompanion.gateway.telephony.sms.SmsTransport
import com.example.simcompanion.gateway.telephony.ussd.UssdExecutor
import com.example.simcompanion.gateway.telephony.ussd.UssdTransport
import com.example.simcompanion.protocol.v1.CatalogueFeature
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.random.Random

/**
 * The shell's "What your iPhone can use" card against the real command router (D17 preview, D21): for every
 * combination of the telephony permissions, the default phone app (DIALER) role and the USSD consent, [ServedFeatures.from]
 * equals `CommandRouter.features()`. The router is built as CommandRouterTest builds it, over the same host fakes
 * (no Android framework, no device, no SIM).
 */
class ServedFeaturesParityTest {
    private val clock = FakeClock()
    private val scheduler = ManualScheduler(clock)
    private val telLog = RecordingLog()
    private val cmdLog = RecordingCommandLog()
    private val store = MemoryKeyValueStore()
    private val access = FakeAccess(roles = mutableSetOf(), permissions = mutableSetOf())
    private val sims = FakeSims()
    private val random = Random(5)
    private val bytes = { n: Int -> random.nextBytes(n) }
    private var consent = false

    private val registry = CallRegistry({ "call-1" }, telLog).also { r -> r.liveCalls = { emptyList() } }
    private val missed = MissedCallTracker().also { registry.addObserver(it) }
    private val journal = OperationJournal(MemoryJournalStore(), clock, telLog)
    private val calls = CallCommandExecutor(registry, journal, fingerprinter(), access, sims, CallPlacer { _, _, _ -> },
        { it == "112" }, scheduler, clock, telLog, CallTimeouts())
    private val sms = SmsSendExecutor(journal, fingerprinter(), access, sims, object : SmsTransport {
        override fun divide(subscriptionId: Int, body: String) = listOf(body)
        override fun send(subscriptionId: Int, destination: String, parts: List<String>, requestCode: Int) = Unit
    }, scheduler, clock, telLog, SmsTimeouts())
    private val ussd = UssdExecutor(journal, fingerprinter(), access, sims, object : UssdTransport {
        override fun send(subscriptionId: Int, code: String, onResponse: (CharSequence) -> Unit, onFailure: (Int) -> Unit) = Unit
    }, scheduler, telLog, { consent })

    /** Only the consent matters to `features()`; nothing else is read. */
    private val data = object : GatewayData {
        override fun deviceStatus(): DeviceStatus? = null
        override fun smsAfter(afterId: Long, limit: Int, minDateMs: Long) = emptyList<SmsMessage>()
        override fun smsIds() = emptyList<Long>()
        override fun callLogAfter(afterId: Long, limit: Int, minDateMs: Long) = emptyList<CallLogEntry>()
        override fun callLogNewest(limit: Int, minDateMs: Long, maxId: Long?) = emptyList<CallLogEntry>()
        override fun callLogMaxId() = 0L
        override fun callLogIds() = emptyList<Long>()
        override fun contacts(epoch: String): List<ContactRecord>? = emptyList()
        override fun contactsVersion() = ""
        override fun ussdConsent() = consent
        override fun smsEventsFromNow() = Unit
        override fun subscribe(sink: GatewayData.Sink) = Unit
        override fun unsubscribe() = Unit
    }

    private val router = CommandRouter(calls, registry, missed, sms, ussd, journal, access, data,
        { PairingAuthorization.Authorized("peer-key-hash-1") }, AuthorizationEpochs(store, { bytes(16) }, cmdLog),
        SimRefs(store, bytes), CallRefs(bytes), EventSequence(store), { clock.elapsed }, { clock.wall }, scheduler, cmdLog)

    private val permissions = TelephonyPermission.entries

    private fun subsets(): Sequence<Set<TelephonyPermission>> = (0 until (1 shl permissions.size)).asSequence().map { mask ->
        permissions.filterIndexed { i, _ -> mask and (1 shl i) != 0 }.toSet()
    }

    private fun set(granted: Set<TelephonyPermission>, dialer: Boolean, ussdConsent: Boolean) {
        access.permissions.clear(); access.permissions += granted
        access.roles.clear(); if (dialer) access.roles += TelephonyRole.DIALER
        consent = ussdConsent
    }

    @Test fun theCardListsExactlyWhatTheRouterServes() {
        var combos = 0
        for (granted in subsets()) for (dialer in listOf(false, true)) for (c in listOf(false, true)) {
            set(granted, dialer, c)
            assertEquals("granted=$granted dialer=$dialer consent=$c", router.features(), ServedFeatures.from(granted, dialer, c))
            combos++
        }
        assertEquals(1 shl (permissions.size + 2), combos)
    }

    @Test fun aRowIsSharedExactlyWhenTheRouterListsAllOfItsFeatures() {
        for (granted in subsets()) for (dialer in listOf(false, true)) for (c in listOf(false, true)) {
            set(granted, dialer, c)
            val served = router.features().toSet()
            for (row in ServedFeatures.rows(granted, dialer, c)) {
                assertEquals("$row", served.containsAll(row.feature.catalogue), row.state == State.SHARED)
                if (row.state == State.NEEDS_PERMISSION) {
                    assertTrue("$row names what is missing", row.missing.isNotEmpty())
                    assertEquals(row.feature.permissions - granted, row.missing)
                } else {
                    assertTrue("$row", row.missing.isEmpty())
                }
            }
        }
    }

    @Test fun answeringAndEndingCallsNeedsTheDefaultPhoneAppNotAPermission() {
        val all = permissions.toSet()
        assertEquals(State.NEEDS_DEFAULT_PHONE_APP, ServedFeatures.rows(all, false, false).single { it.feature == Feature.ANSWER_AND_END_CALLS }.state)
        assertEquals(State.SHARED, ServedFeatures.rows(emptySet(), true, false).single { it.feature == Feature.ANSWER_AND_END_CALLS }.state)
    }

    @Test fun ussdIsNotOfferedWithoutItsConsent() {
        val all = permissions.toSet()
        assertEquals(State.NOT_OFFERED_YET, ServedFeatures.rows(all, true, false).single { it.feature == Feature.USSD }.state)
        assertEquals(State.SHARED, ServedFeatures.rows(all, true, true).single { it.feature == Feature.USSD }.state)
        assertEquals(State.NEEDS_PERMISSION, ServedFeatures.rows(emptySet(), true, true).single { it.feature == Feature.USSD }.state)
    }

    @Test fun smsModifyIsNeverListed() {
        set(permissions.toSet(), true, true)
        assertFalse(CatalogueFeature.CATALOGUE_FEATURE_SMS_MODIFY in ServedFeatures.from(permissions.toSet(), true, true))
        assertFalse(CatalogueFeature.CATALOGUE_FEATURE_SMS_MODIFY in router.features())
    }

    @Test fun everyRouterFeatureHasARow() {
        set(permissions.toSet(), true, true)
        val rows = Feature.entries.flatMap { it.catalogue }
        assertEquals("no feature on two rows", rows.size, rows.toSet().size)
        assertEquals(router.features().toSet(), rows.toSet())
    }
}
