// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/test/java/app/twotell/data/SmsRepoTest.kt,
// android/app/src/test/java/app/twotell/data/DeviceRepoTest.kt and android/app/src/test/java/app/twotell/data/ContactsRepoTest.kt
package com.example.simcompanion.gateway.telephony

import android.content.ContentProvider
import android.content.ContentResolver
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.database.sqlite.SQLiteDatabase
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.provider.CallLog
import android.os.Looper
import android.provider.ContactsContract
import android.provider.ContactsContract.CommonDataKinds.Phone
import android.provider.Telephony
import com.example.simcompanion.gateway.telephony.calllog.CallLogReader
import com.example.simcompanion.gateway.telephony.calllog.CallLogType
import com.example.simcompanion.gateway.telephony.common.PrefsKeyValueStore
import com.example.simcompanion.gateway.telephony.common.ProviderSelection
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.TelEvent
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.contacts.ContactIdSalt
import com.example.simcompanion.gateway.telephony.contacts.ContactIds
import com.example.simcompanion.gateway.telephony.contacts.ContactPhone
import com.example.simcompanion.gateway.telephony.contacts.ContactsReader
import com.example.simcompanion.gateway.telephony.contacts.PhoneKind
import com.example.simcompanion.gateway.telephony.sms.SmsBox
import com.example.simcompanion.gateway.telephony.sms.SmsMessage
import com.example.simcompanion.gateway.telephony.sms.SmsObserver
import com.example.simcompanion.gateway.telephony.sms.SmsProviderReader
import com.example.simcompanion.gateway.telephony.sms.SmsWriteResult
import com.example.simcompanion.gateway.telephony.sms.SmsWriter
import com.example.simcompanion.gateway.BuildConfig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import java.io.File

/**
 * An in-memory SQLite table behind a fake provider; [denyReads] emulates a revoked permission, [failReads] a provider
 * error that is not a permission refusal.
 */
abstract class FakeTableProvider(private val table: String, private val schema: String) : ContentProvider() {
    lateinit var db: SQLiteDatabase
    var denyReads = false
    var failReads = false
    /**
     * A soft denial: the permission is granted but its app op is ignored, so the platform's provider transport answers
     * every read with an empty cursor and no exception (`ContentProvider.Transport.query`).
     */
    var softDenyReads = false
    /** The real SMS provider silently ignores writes from an app that is not the default SMS app. */
    var ignoreWrites = false
    /** The last read's selection and its arguments, as the provider received them. */
    var lastSelection: String? = null
    var lastArgs: List<String>? = null

    override fun onCreate(): Boolean {
        db = SQLiteDatabase.create(null)
        db.execSQL("CREATE TABLE $table ($schema)")
        return true
    }

    override fun query(uri: Uri, p: Array<String>?, sel: String?, args: Array<String>?, sort: String?): Cursor {
        if (denyReads) throw SecurityException("permission denied (test)")
        if (failReads) throw IllegalStateException("provider error (test)")
        if (softDenyReads) return MatrixCursor(p ?: arrayOf("_id"), 0)
        lastSelection = sel; lastArgs = args?.toList()
        return db.query(table, p, sel, args, null, null, sort)
    }

    override fun query(uri: Uri, p: Array<String>?, q: Bundle?, c: CancellationSignal?): Cursor {
        if (q == null) return query(uri, p, null, null, null)
        if (denyReads) throw SecurityException("permission denied (test)")
        if (failReads) throw IllegalStateException("provider error (test)")
        if (softDenyReads) return MatrixCursor(p ?: arrayOf("_id"), 0)
        val limit = if (q.containsKey(ContentResolver.QUERY_ARG_LIMIT)) q.getInt(ContentResolver.QUERY_ARG_LIMIT).toString() else null
        lastSelection = q.getString(ContentResolver.QUERY_ARG_SQL_SELECTION)
        lastArgs = q.getStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS)?.toList()
        return db.query(table, p, q.getString(ContentResolver.QUERY_ARG_SQL_SELECTION),
            q.getStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS), null, null,
            q.getString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER), limit)
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri = Uri.withAppendedPath(uri, db.insert(table, null, values).toString())
    override fun update(uri: Uri, v: ContentValues?, sel: String?, args: Array<String>?): Int =
        if (ignoreWrites) 0 else db.update(table, v, sel, args)
    override fun delete(uri: Uri, sel: String?, args: Array<String>?): Int = if (ignoreWrites) 0 else db.delete(table, sel, args)
    override fun getType(uri: Uri): String? = null
}

class FakeSmsProvider : FakeTableProvider("sms",
    "_id INTEGER PRIMARY KEY AUTOINCREMENT, thread_id INTEGER, address TEXT, body TEXT, date INTEGER, type INTEGER, read INTEGER, seen INTEGER, sub_id INTEGER")

class FakeCallLogProvider : FakeTableProvider("calls",
    "_id INTEGER PRIMARY KEY AUTOINCREMENT, number TEXT, name TEXT, date INTEGER, duration INTEGER, type INTEGER, subscription_id TEXT")

/** `content://mms-sms/conversations/<thread>`: deletes the thread's rows in the SMS table, as the real provider does. */
class FakeMmsSmsProvider : ContentProvider() {
    var sms: FakeSmsProvider? = null
    override fun onCreate() = true
    override fun query(uri: Uri, p: Array<String>?, s: String?, a: Array<String>?, o: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<String>?) = 0
    override fun delete(uri: Uri, s: String?, a: Array<String>?): Int {
        val p = sms ?: return 0
        if (p.ignoreWrites) return 0
        return p.db.delete("sms", "thread_id = ?", arrayOf(uri.lastPathSegment!!))
    }
    override fun getType(uri: Uri): String? = null
}

@RunWith(RobolectricTestRunner::class)
class SmsProviderTest {
    private lateinit var sms: FakeSmsProvider
    private lateinit var reader: SmsProviderReader
    private val log = RecordingLog()
    private val resolver get() = RuntimeEnvironment.getApplication().contentResolver

    @Before fun setUp() {
        sms = Robolectric.setupContentProvider(FakeSmsProvider::class.java, "sms")
        Robolectric.setupContentProvider(FakeMmsSmsProvider::class.java, "mms-sms").sms = sms
        reader = SmsProviderReader(resolver, log)
    }

    private fun row(addr: String, body: String, thread: Long, type: Int = Telephony.Sms.MESSAGE_TYPE_INBOX, read: Boolean = false,
                    date: Long = 100, sub: Int? = Synthetic.SUB_A): Long = sms.db.insert("sms", null, ContentValues().apply {
        put("thread_id", thread); put("address", addr); put("body", body); put("date", date); put("type", type)
        put("read", if (read) 1 else 0); put("seen", 0); put("sub_id", sub)
    })

    @Test fun sinceReturnsNewestCappedChronologicallyAndIncrementalAscending() {
        val a = row(Synthetic.NUMBER_A, "first", 1, date = 100)
        val b = row(Synthetic.NUMBER_A, "second", 1, date = 200)
        val c = row(Synthetic.NUMBER_B, "third", 2, date = 300, sub = Synthetic.SUB_B)
        val full = reader.since(0, cap = 2)
        assertEquals(listOf(b, c), full.map { it.providerId })
        assertEquals(Synthetic.SUB_B, full[1].subscriptionId)
        assertEquals(SmsBox.INBOX, full[1].box)
        assertEquals(listOf(b, c), reader.since(a).map { it.providerId })
        assertEquals(c, reader.maxId())
        assertEquals(listOf(a, b, c), reader.allIds())
    }

    @Test fun afterAppliesTheDateWindowInTheQueryBeforeTheLimit() {
        val o1 = row(Synthetic.NUMBER_A, "old 1", 1, date = 100)
        val o2 = row(Synthetic.NUMBER_A, "old 2", 1, date = 200)
        val n1 = row(Synthetic.NUMBER_B, "new 1", 2, date = 5_000) // at the window's start: inside
        val o3 = row(Synthetic.NUMBER_A, "old 3", 1, date = 300)
        val n2 = row(Synthetic.NUMBER_B, "new 2", 2, date = 6_000)
        val n3 = row(Synthetic.NUMBER_B, "new 3", 2, date = 5_500)
        assertEquals("the oldest rows, outside the window, take no place", listOf(n1, n2),
            reader.after(0, cap = 2, minDateMs = 5_000).map { it.providerId })
        assertEquals("_id > ? AND date >= ?", sms.lastSelection)
        assertEquals(listOf("0", "5000"), sms.lastArgs)
        assertEquals(listOf(n2, n3), reader.after(n1, cap = 5, minDateMs = 5_000).map { it.providerId })
        assertTrue(reader.after(n3, cap = 5, minDateMs = 5_000).isEmpty())
        // Without a window the query and the result are what they were before windows existed.
        assertEquals(listOf(o1, o2), reader.after(0, cap = 2).map { it.providerId })
        assertEquals("_id > ?", sms.lastSelection)
        assertEquals(listOf("0"), sms.lastArgs)
        assertEquals(listOf(o3, n2, n3), reader.after(n1, cap = 5, minDateMs = 0).map { it.providerId })
    }

    @Test fun aRevokedPermissionReadsAsEmptyOrUnknown() {
        row(Synthetic.NUMBER_A, "x", 1)
        sms.denyReads = true
        assertTrue(reader.since(0).isEmpty())
        assertNull("null, not empty: an empty list would mark everything read", reader.unreadIds())
        assertNull(reader.allIds())
        assertTrue(log.all.contains("PROVIDER_REFUSED"))
    }

    // ---- the observer: rows dated when they arrive, as the provider dates a received SMS ----

    /** The observer's wall clock (ms). */
    private var wall = 1_000_000L

    /** A row that arrives now: dated by the clock, which then moves on. */
    private fun arrive(addr: String, body: String, thread: Long): Long =
        row(addr, body, thread, date = wall).also { wall += 1_000 }

    private fun observer(store: MemoryKeyValueStore, got: MutableList<Long>) =
        SmsObserver(reader, resolver, store, log, { wall }).also { it.onNew = { m -> got += m.providerId } }

    @Test fun theObserverReportsEachNewRowOnceAndOnlyToAConsumer() {
        val store = MemoryKeyValueStore()
        val old = arrive(Synthetic.NUMBER_A, "history", 1)
        val observer = SmsObserver(reader, resolver, store, log, { wall })
        val got = ArrayList<SmsMessage>()
        assertEquals("no consumer: the cursor does not move", 0, observer.poll())
        observer.onNew = { got += it }
        observer.poll()
        assertTrue("history at first start is not reported as new", got.isEmpty())
        val n1 = arrive(Synthetic.NUMBER_B, "new one", 2)
        observer.poll(); observer.poll()
        assertEquals(listOf(n1), got.map { it.providerId })
        // A restarted process continues from the stored cursor.
        val n2 = arrive(Synthetic.NUMBER_B, "new two", 2)
        val again = SmsObserver(reader, resolver, store, log, { wall }).also { it.onNew = { m -> got += m } }
        again.poll()
        assertEquals(listOf(n1, n2), got.map { it.providerId })
        assertTrue(old < n1)
        assertFalse(log.all.contains("new one"))
    }

    @Test fun theObserverDoesNotSkipTheFirstRowOfAnEmptyProvider() {
        val got = ArrayList<Long>()
        val observer = observer(MemoryKeyValueStore(), got)
        observer.poll() // an empty provider
        val first = arrive(Synthetic.NUMBER_A, "first ever", 1)
        observer.poll()
        assertEquals(listOf(first), got)
    }

    // ---- pairing boundary (PRIVACY_DATA_MAP RG18) ----

    @Test fun aPairingBoundaryMakesEverySmsAlreadyThereHistory() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        arrive(Synthetic.NUMBER_A, "history", 1)
        val o = observer(store, got)
        o.poll()
        val reported = arrive(Synthetic.NUMBER_A, "while paired", 1)
        o.poll()
        assertEquals(listOf(reported), got)
        // Unpaired (no consumer): rows pile up above the cursor ...
        o.onNew = null
        val unpaired1 = arrive(Synthetic.NUMBER_B, "while unpaired 1", 2)
        val unpaired2 = arrive(Synthetic.NUMBER_B, "while unpaired 2", 2)
        assertEquals(0, o.poll())
        // ... until the boundary (Unpair, or the new pairing's first authorized session) passes them.
        o.rebase()
        assertEquals(unpaired2, store.longs[SmsObserver.KEY_CURSOR])
        assertEquals("the boundary's time", wall, store.longs[SmsObserver.KEY_FLOOR])
        o.onNew = { m -> got += m.providerId }
        assertEquals("nothing received before the boundary is reported", 0, o.poll())
        val after = arrive(Synthetic.NUMBER_B, "after the boundary", 2)
        o.poll()
        assertEquals(listOf(reported, after), got)
        // A restarted process keeps the moved cursor.
        val n = arrive(Synthetic.NUMBER_A, "after a restart", 1)
        val again = ArrayList<Long>()
        observer(store, again).poll()
        assertEquals(listOf(n), again)
        assertTrue(unpaired1 < unpaired2 && !log.all.contains("while unpaired"))
        assertTrue(log.all.contains("SMS_CURSOR rebased=true unknown=false"))
    }

    @Test fun withoutABoundaryRowsMissedInOnePairingAreStillReported() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        val o = observer(store, got)
        o.poll()
        // Out of range or a link drop: no consumer, the cursor stays.
        o.onNew = null
        val m1 = arrive(Synthetic.NUMBER_A, "missed 1", 1)
        val m2 = arrive(Synthetic.NUMBER_A, "missed 2", 1)
        o.poll()
        // The same pairing's next session: the missed rows come as before (the iPhone bounds their notices).
        o.onNew = { m -> got += m.providerId }
        o.poll()
        assertEquals(listOf(m1, m2), got)
    }

    @Test fun aBoundaryOnAnUnreadableProviderReportsOnlyWhatArrivedAfterIt() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        val o = observer(store, got)
        o.poll()
        o.onNew = null
        arrive(Synthetic.NUMBER_A, "while unpaired", 1)
        sms.denyReads = true // READ_SMS revoked at the boundary
        o.rebase()
        assertEquals("unknown, never the old cursor", -1L, store.longs[SmsObserver.KEY_CURSOR])
        o.onNew = { m -> got += m.providerId }
        assertEquals(0, o.poll())
        val meanwhile = arrive(Synthetic.NUMBER_A, "arrived while unreadable", 1)
        sms.denyReads = false
        assertEquals("once readable: what arrived after the boundary, nothing older", 1, o.poll())
        val n = arrive(Synthetic.NUMBER_B, "new", 2)
        o.poll()
        assertEquals(listOf(meanwhile, n), got)
        assertTrue(log.all.contains("SMS_CURSOR rebased=true unknown=true"))
        assertFalse(log.all.contains("while un"))
    }

    @Test fun aLiveSmsAfterAnUnreadableBoundaryIsReportedOnce() {
        arrive(Synthetic.NUMBER_A, "history 1", 1)
        arrive(Synthetic.NUMBER_A, "history 2", 1)
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        val o = observer(store, got)
        // SMS permissions granted only after the pairing: unreadable at its first session's boundary and subscription.
        sms.denyReads = true
        o.rebase()
        o.start(android.os.Handler(android.os.Looper.getMainLooper()))
        assertEquals(0, o.poll())
        sms.denyReads = false // granted while the session runs
        val live = arrive(Synthetic.NUMBER_B, "live", 2)
        o.poll(); o.poll()
        assertEquals("the SMS that woke the poll is reported, once; the history is not", listOf(live), got)
        o.stop()
    }

    @Test fun aBoundaryOnASoftDeniedReadNeverReplaysTheHistory() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        arrive(Synthetic.NUMBER_A, "history 1", 1)
        val o = observer(store, got)
        o.poll() // a paired session
        o.onNew = null
        o.rebase() // Unpair, the provider readable
        arrive(Synthetic.NUMBER_A, "history while unpaired 1", 1)
        arrive(Synthetic.NUMBER_B, "history while unpaired 2", 2)
        // The new pairing's first session: READ_SMS granted but its app op ignored, so every read is an empty cursor
        // and no exception. Read as an empty provider ...
        sms.softDenyReads = true
        o.rebase()
        assertEquals(0L, store.longs[SmsObserver.KEY_CURSOR])
        o.onNew = { m -> got += m.providerId }
        assertEquals(0, o.poll())
        // ... yet once reads are allowed again only what arrived after this boundary is reported.
        sms.softDenyReads = false
        val n = arrive(Synthetic.NUMBER_B, "new", 2)
        o.poll(); o.poll()
        assertEquals(listOf(n), got)
        assertFalse(log.all.contains("history"))
    }

    @Test fun aSoftDeniedFirstStartNeverReplaysTheHistoryEither() {
        arrive(Synthetic.NUMBER_A, "history 1", 1)
        arrive(Synthetic.NUMBER_A, "history 2", 1)
        val got = ArrayList<Long>()
        sms.softDenyReads = true
        val o = observer(MemoryKeyValueStore(), got)
        o.start(android.os.Handler(android.os.Looper.getMainLooper()))
        assertEquals(0, o.poll())
        sms.softDenyReads = false
        val n = arrive(Synthetic.NUMBER_B, "new", 2)
        o.poll()
        assertEquals(listOf(n), got)
        o.stop()
    }

    @Test fun aFailingMaxIdReadIsFailSafeToo() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        val o = observer(store, got)
        o.poll()
        o.onNew = null
        arrive(Synthetic.NUMBER_A, "while unpaired", 1)
        sms.failReads = true // not a permission refusal: the provider failed
        o.rebase()
        assertEquals(-1L, store.longs[SmsObserver.KEY_CURSOR])
        sms.failReads = false
        o.onNew = { m -> got += m.providerId }
        o.poll()
        assertTrue(got.isEmpty())
        val n = arrive(Synthetic.NUMBER_B, "new", 2)
        o.poll()
        assertEquals(listOf(n), got)
    }

    @Test fun aFirstStartOnAnUnreadableProviderNeverReportsTheHistoryLater() {
        arrive(Synthetic.NUMBER_A, "history 1", 1)
        arrive(Synthetic.NUMBER_A, "history 2", 1)
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        sms.denyReads = true // READ_SMS not granted yet
        val o = observer(store, got)
        o.start(android.os.Handler(android.os.Looper.getMainLooper()))
        assertEquals(0, o.poll())
        assertNull("not taken for an empty provider", store.longs[SmsObserver.KEY_CURSOR]?.takeIf { it >= 0 })
        sms.denyReads = false // granted later
        assertEquals(0, o.poll())
        assertTrue("the history is not reported as new", got.isEmpty())
        val n = arrive(Synthetic.NUMBER_B, "new", 2)
        o.poll()
        assertEquals(listOf(n), got)
        o.stop()
    }

    // History dated after the boundary although received before it: the wall clock ran fast while it arrived (then NITZ,
    // NTP or the user set it back), or an SMS app stored a network timestamp that was ahead. Synthetic dates only.

    @Test fun historyDatedAheadIsNotReportedAfterASoftDeniedBoundary() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        val h1 = row(Synthetic.NUMBER_A, "history dated ahead 1", 1, date = wall + 3_600_000)
        val h2 = row(Synthetic.NUMBER_A, "history dated ahead 2", 1, date = wall + 3_600_500)
        val o = observer(store, got)
        o.onNew = null
        // A new pairing's first authorized session with READ_SMS's app op ignored: an empty cursor, no exception.
        sms.softDenyReads = true
        o.rebase()
        assertEquals(0L, store.longs[SmsObserver.KEY_CURSOR])
        o.onNew = { m -> got += m.providerId }
        assertEquals(0, o.poll())
        sms.softDenyReads = false
        val live = arrive(Synthetic.NUMBER_B, "live after the boundary", 2)
        o.poll(); o.poll()
        assertEquals("only the SMS that arrived after the boundary", listOf(live), got)
        assertTrue(h1 < h2 && h2 < live)
        assertFalse(log.all.contains("history"))
    }

    @Test fun historyDatedAheadIsDecidedOnceAndNotReportedWhenTheClockReachesItsDate() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        row(Synthetic.NUMBER_A, "history dated ahead", 1, date = wall + 3_600_000)
        val o = observer(store, got)
        o.onNew = null
        sms.failReads = true // the boundary's read failed: cursor unknown
        o.rebase()
        sms.failReads = false
        o.onNew = { m -> got += m.providerId }
        assertEquals(0, o.poll()) // the first read that works: the row is history by its date
        wall += 2 * 3_600_000 // later the clock passes the row's date
        assertEquals(0, o.poll())
        val live = arrive(Synthetic.NUMBER_B, "live", 2)
        o.poll()
        assertEquals(listOf(live), got)
    }

    @Test fun aHistoryRowInsertedAfterOneDatedAheadIsNotReportedEither() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        row(Synthetic.NUMBER_A, "history dated ahead", 1, date = wall + 3_600_000)
        arrive(Synthetic.NUMBER_A, "history dated right, after it", 1) // inserted later, dated before the boundary
        val o = observer(store, got)
        o.onNew = null
        sms.softDenyReads = true
        o.rebase()
        sms.softDenyReads = false
        o.onNew = { m -> got += m.providerId }
        assertEquals(0, o.poll())
        val live = arrive(Synthetic.NUMBER_B, "live", 2)
        o.poll(); o.poll()
        assertEquals(listOf(live), got)
        assertFalse(log.all.contains("history"))
    }

    @Test fun moreSmsThanOnePollAfterAnUntrustedBoundaryAreAllReported() {
        val store = MemoryKeyValueStore()
        val got = ArrayList<Long>()
        arrive(Synthetic.NUMBER_A, "history", 1)
        val o = observer(store, got)
        o.onNew = null
        sms.softDenyReads = true
        o.rebase()
        // 205 SMS arrive while the reads are still soft-denied (more than one poll's 200 rows).
        val live = (1..205).map { arrive(Synthetic.NUMBER_B, "live", 2) }
        sms.softDenyReads = false
        o.onNew = { m -> got += m.providerId }
        assertEquals(200, o.poll())
        assertEquals("the rest by id at the next poll", 5, o.poll())
        assertEquals(live, got)
    }

    @Test fun theBoundaryIsOnDiskWhenItReturns() {
        // A new pairing's boundary (prefs `telephony`) must reach the disk before the new epoch (prefs `commands`), also
        // when another edit of `telephony` is waiting: an apply()'s write is skipped for a newer edit of the same file,
        // whose write is queued behind the epoch's (RG18; the router's newEpoch). So the one write is committed.
        val app = RuntimeEnvironment.getApplication()
        val writes = ArrayList<String>()
        val store = PrefsKeyValueStore(RecordingPrefs(app.getSharedPreferences("telephony_boundary_test", Context.MODE_PRIVATE), writes))
        val newest = arrive(Synthetic.NUMBER_A, "history", 1)
        SmsObserver(reader, resolver, store, log, { wall }).rebase()
        assertEquals("one edit, committed", listOf("commit"), writes)
        assertEquals(newest, store.getLong(SmsObserver.KEY_CURSOR, 0))
        assertEquals(wall, store.getLong(SmsObserver.KEY_FLOOR, 0))
        val file = File(app.dataDir, "shared_prefs/telephony_boundary_test.xml")
        assertTrue("written when rebase returns", file.readText().contains(SmsObserver.KEY_FLOOR))
    }

    /** SharedPreferences whose editors record how each edit is written. */
    private class RecordingPrefs(private val inner: SharedPreferences, private val writes: MutableList<String>) :
        SharedPreferences by inner {
        override fun edit(): SharedPreferences.Editor = RecordingEditor(inner.edit(), writes)
    }

    private class RecordingEditor(private val inner: SharedPreferences.Editor, private val writes: MutableList<String>) :
        SharedPreferences.Editor by inner {
        override fun commit(): Boolean = inner.commit().also { writes += "commit" }
        override fun apply() = inner.apply().also { writes += "apply" }
    }

    @Test fun newestIdTellsAnEmptyProviderFromAnUnreadableOne() {
        assertEquals(0L, reader.newestId())
        val a = row(Synthetic.NUMBER_A, "x", 1)
        assertEquals(a, reader.newestId())
        sms.denyReads = true
        assertNull(reader.newestId())
        sms.denyReads = false
        sms.failReads = true
        assertNull(reader.newestId())
    }

    @Test fun writesWithoutTheSmsRoleAreRefusedAndTouchNothing() {
        val u = row(Synthetic.NUMBER_A, "unread", 1)
        val writer = SmsWriter(resolver, reader, FakeAccess(roles = mutableSetOf()), log)
        assertEquals(SmsWriteResult.Refused(Refusal.ROLE_NOT_HELD), writer.markRead(1, u))
        assertEquals(SmsWriteResult.Refused(Refusal.ROLE_NOT_HELD), writer.delete(listOf(u), null))
        assertEquals(listOf(u), reader.unreadIds())
        assertEquals(listOf(u), reader.allIds())
    }

    @Test fun writesWithTheSmsRoleMarkReadAndDelete() {
        val u1 = row(Synthetic.NUMBER_A, "in 1", 1)
        val u2 = row(Synthetic.NUMBER_A, "in 2", 1)
        row(Synthetic.NUMBER_A, "out", 1, type = Telephony.Sms.MESSAGE_TYPE_SENT)
        val u3 = row(Synthetic.NUMBER_B, "other", 2)
        val writer = SmsWriter(resolver, reader, FakeAccess(roles = mutableSetOf(TelephonyRole.SMS)), log)
        assertEquals(SmsWriteResult.Done(listOf(u1)), writer.markRead(1, u1))
        assertEquals(listOf(u3, u2), reader.unreadIds())
        assertEquals(SmsWriteResult.Done(listOf(u3)), writer.delete(emptyList(), threadId = 2))
        assertEquals(SmsWriteResult.Done(listOf(u1)), writer.delete(listOf(u1), null))
        sms.ignoreWrites = true
        assertEquals("the provider ignored the write", SmsWriteResult.ProviderRefused, writer.delete(listOf(u2), null))
    }
}

@RunWith(RobolectricTestRunner::class)
class CallLogReaderTest {
    @Test fun sinceAndIdsWithSimMapping() {
        val p = Robolectric.setupContentProvider(FakeCallLogProvider::class.java, CallLog.AUTHORITY)
        fun row(num: String, type: Int, date: Long, account: String?) = p.db.insert("calls", null, ContentValues().apply {
            put("number", num); put("name", null as String?); put("date", date); put("duration", 12); put("type", type)
            put("subscription_id", account)
        })
        val c1 = row(Synthetic.NUMBER_A, CallLog.Calls.INCOMING_TYPE, 100, "acct-a")
        val c2 = row(Synthetic.NUMBER_B, CallLog.Calls.MISSED_TYPE, 200, null)
        val c3 = row(Synthetic.NUMBER_B, CallLog.Calls.REJECTED_TYPE, 300, "acct-b")
        val log = RecordingLog()
        val reader = CallLogReader(RuntimeEnvironment.getApplication().contentResolver,
            { id -> when (id) { "acct-a" -> Synthetic.SUB_A; "acct-b" -> Synthetic.SUB_B; else -> null } }, log)
        val newest = reader.since(0, cap = 2)
        assertEquals(listOf(c2, c3), newest.map { it.providerId })
        assertEquals(listOf(CallLogType.MISSED, CallLogType.REJECTED), newest.map { it.type })
        assertEquals(Synthetic.SUB_B, newest[1].subscriptionId)
        assertEquals(listOf(c2, c3), reader.since(c1).map { it.providerId })
        assertEquals(Synthetic.SUB_A, reader.since(0).first().subscriptionId)
        assertEquals(listOf(c1, c2, c3), reader.allIds())
        p.denyReads = true
        assertTrue(reader.since(0).isEmpty())
        assertNull(reader.allIds())
        assertFalse(log.all.contains("0000000"))
    }

    @Test fun theDateWindowIsPartOfTheQueryForNewestAndIncrementalReads() {
        val p = Robolectric.setupContentProvider(FakeCallLogProvider::class.java, CallLog.AUTHORITY)
        fun row(date: Long) = p.db.insert("calls", null, ContentValues().apply {
            put("number", Synthetic.NUMBER_A); put("name", null as String?); put("date", date); put("duration", 5)
            put("type", CallLog.Calls.INCOMING_TYPE); put("subscription_id", null as String?)
        })
        val c1 = row(100)
        val c2 = row(5_000) // at the window's start: inside
        val c3 = row(5_100)
        val c4 = row(200) // old dates with the highest ids (e.g. restored from a backup)
        val c5 = row(300)
        val reader = CallLogReader(RuntimeEnvironment.getApplication().contentResolver, { null }, RecordingLog())
        assertEquals("the newest rows inside the window, not the newest rows", listOf(c2, c3),
            reader.since(0, cap = 2, minDateMs = 5_000).map { it.providerId })
        assertEquals("date >= ?", p.lastSelection)
        assertEquals(listOf("5000"), p.lastArgs)
        assertEquals(listOf(c2), reader.since(c1, cap = 1, minDateMs = 5_000).map { it.providerId })
        assertEquals("_id > ? AND date >= ?", p.lastSelection)
        assertEquals(listOf(c1.toString(), "5000"), p.lastArgs)
        assertEquals(listOf(c3), reader.since(c2, cap = 5, minDateMs = 5_000).map { it.providerId })
        // Without a window the query and the result are what they were before windows existed.
        assertEquals(listOf(c4, c5), reader.since(0, cap = 2).map { it.providerId })
        assertNull(p.lastSelection)
        assertEquals(listOf(c3, c4, c5), reader.since(c2, cap = 5).map { it.providerId })
        assertEquals("_id > ?", p.lastSelection)
    }

    @Test fun theNewestReadStopsAtAnIdAndMaxIdIsTheHighestIdOfAnyDate() {
        val p = Robolectric.setupContentProvider(FakeCallLogProvider::class.java, CallLog.AUTHORITY)
        fun row(date: Long) = p.db.insert("calls", null, ContentValues().apply {
            put("number", Synthetic.NUMBER_A); put("name", null as String?); put("date", date); put("duration", 5)
            put("type", CallLog.Calls.OUTGOING_TYPE); put("subscription_id", null as String?)
        })
        val reader = CallLogReader(RuntimeEnvironment.getApplication().contentResolver, { null }, RecordingLog())
        assertEquals("an empty call log", 0L, reader.maxId())
        val c1 = row(100)
        val c2 = row(5_000)
        val c3 = row(5_100)
        val c4 = row(200) // an old date with the highest id (e.g. restored from a backup)
        assertEquals(c4, reader.maxId())
        assertEquals("the newest rows inside the window with id <= the bound", listOf(c2, c3),
            reader.since(0, cap = 5, minDateMs = 5_000, upToId = c4).map { it.providerId })
        assertEquals("_id <= ? AND date >= ?", p.lastSelection)
        assertEquals(listOf(c4.toString(), "5000"), p.lastArgs)
        assertEquals(listOf(c1, c2), reader.since(0, cap = 2, upToId = c2).map { it.providerId })
        assertEquals("_id <= ?", p.lastSelection)
        assertEquals(listOf(c2.toString()), p.lastArgs)
        p.denyReads = true
        assertNull("unreadable", reader.maxId())
    }

    @Test fun afterReadsOldestFirstAlsoFromIdZero() {
        val p = Robolectric.setupContentProvider(FakeCallLogProvider::class.java, CallLog.AUTHORITY)
        fun row(date: Long) = p.db.insert("calls", null, ContentValues().apply {
            put("number", Synthetic.NUMBER_B); put("name", null as String?); put("date", date); put("duration", 5)
            put("type", CallLog.Calls.MISSED_TYPE); put("subscription_id", null as String?)
        })
        val c1 = row(100)
        val c2 = row(5_000)
        val c3 = row(5_100)
        val reader = CallLogReader(RuntimeEnvironment.getApplication().contentResolver, { null }, RecordingLog())
        assertEquals("from the first row, not the newest", listOf(c1, c2), reader.after(0, cap = 2).map { it.providerId })
        assertEquals("_id > ?", p.lastSelection)
        assertEquals(listOf("0"), p.lastArgs)
        assertEquals(listOf(c2, c3), reader.after(0, cap = 2, minDateMs = 5_000).map { it.providerId })
        assertEquals(listOf("0", "5000"), p.lastArgs)
        assertEquals(listOf(c3), reader.after(c2, cap = 2).map { it.providerId })
        p.denyReads = true
        assertTrue(reader.after(0, cap = 2).isEmpty())
    }
}

/** The selection builder the readers share (no provider involved). */
class ProviderSelectionTest {
    @Test fun theWindowIsASelectionArgumentAndOnlyWhenSet() {
        assertEquals(ProviderSelection("_id > ? AND date >= ?", listOf("7", "5000")), ProviderSelection.afterIdInWindow(7, 5_000))
        assertEquals(ProviderSelection("_id > ?", listOf("7")), ProviderSelection.afterIdInWindow(7, 0))
        assertEquals("a negative bound is no window", ProviderSelection("_id > ?", listOf("7")), ProviderSelection.afterIdInWindow(7, -1))
        assertEquals(ProviderSelection("date >= ?", listOf("5000")), ProviderSelection.afterIdInWindow(null, 5_000))
        assertEquals(ProviderSelection(null, emptyList()), ProviderSelection.afterIdInWindow(null, 0))
        assertNull(ProviderSelection.afterIdInWindow(null, 0).argsOrNull())
        assertEquals(ProviderSelection("number > ? AND started >= ?", listOf("0", Long.MAX_VALUE.toString())),
            ProviderSelection.afterIdInWindow(0, Long.MAX_VALUE, "number", "started"))
        assertEquals(ProviderSelection("_id <= ? AND date >= ?", listOf("9", "5000")),
            ProviderSelection.afterIdInWindow(null, 5_000, atMostId = 9))
        assertEquals(ProviderSelection("_id > ? AND _id <= ?", listOf("3", "9")), ProviderSelection.afterIdInWindow(3, 0, atMostId = 9))
    }
}

/** ContactsContract's data rows, raw contacts and phone lookup over one in-memory database. */
class FakeContactsProvider : ContentProvider() {
    lateinit var db: SQLiteDatabase
    var denyReads = false

    override fun onCreate(): Boolean {
        db = SQLiteDatabase.create(null)
        db.execSQL("CREATE TABLE data (_id INTEGER PRIMARY KEY AUTOINCREMENT, contact_id INTEGER, mimetype TEXT, display_name TEXT, data1 TEXT, data2 INTEGER, data3 TEXT, starred INTEGER, lookup TEXT)")
        db.execSQL("CREATE TABLE raw_contacts (_id INTEGER PRIMARY KEY, contact_id INTEGER, version INTEGER, deleted INTEGER)")
        return true
    }

    override fun query(uri: Uri, p: Array<String>?, sel: String?, args: Array<String>?, sort: String?): Cursor? {
        if (denyReads) throw SecurityException("permission denied (test)")
        return when (uri.pathSegments.firstOrNull()) {
            "data" -> db.query("data", p?.map { if (it == "display_name") "display_name" else it }?.toTypedArray(), sel, args,
                null, null, sort?.replace(" COLLATE LOCALIZED", ""))
            "raw_contacts" -> db.query("raw_contacts", p, sel, args, null, null, sort)
            "phone_lookup" -> db.rawQuery("SELECT display_name FROM data WHERE data1 = ? LIMIT 1", arrayOf(uri.lastPathSegment))
            else -> null
        }
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun update(uri: Uri, v: ContentValues?, s: String?, a: Array<String>?) = 0
    override fun delete(uri: Uri, s: String?, a: Array<String>?) = 0
    override fun getType(uri: Uri): String? = null
}

@RunWith(RobolectricTestRunner::class)
class ContactsReaderTest {
    private val epoch = "epoch-1"
    private val salt = ByteArray(ContactIdSalt.BYTES) { (it * 7).toByte() }
    private fun provider() = Robolectric.setupContentProvider(FakeContactsProvider::class.java, "com.android.contacts")
    private fun reader(log: RecordingLog = RecordingLog(), s: ByteArray = salt) =
        ContactsReader(RuntimeEnvironment.getApplication().contentResolver, log, ContactIds { s })

    private fun FakeContactsProvider.phone(contact: Long, name: String, number: String, type: Int, label: String? = null,
                                           starred: Int = 0, lookup: String? = "lk-$contact") =
        db.insert("data", null, ContentValues().apply {
            put("contact_id", contact); put("mimetype", Phone.CONTENT_ITEM_TYPE); put("display_name", name)
            put("data1", number); put("data2", type); put("data3", label); put("starred", starred); put("lookup", lookup)
        })

    private fun FakeContactsProvider.raw(id: Long, contact: Long, version: Long = 1) =
        db.insert("raw_contacts", null, ContentValues().apply {
            put("_id", id); put("contact_id", contact); put("version", version); put("deleted", 0)
        })

    @Test fun readsPhonesOncePerNumberAndAVersionThatChanges() {
        val p = provider()
        p.phone(1, "Test Person B", Synthetic.NUMBER_B, Phone.TYPE_WORK)
        p.phone(2, "Test Person A", Synthetic.NUMBER_A, Phone.TYPE_MOBILE, starred = 1)
        p.phone(2, "Test Person A", "+1 000 000 0001", Phone.TYPE_HOME) // the same number written differently
        p.phone(2, "Test Person A", "7000", Phone.TYPE_CUSTOM, "Studio")
        p.raw(1, contact = 1)
        p.raw(2, contact = 2)
        val log = RecordingLog()
        val reader = reader(log)

        val all = reader.all(epoch)!!
        assertEquals(listOf("Test Person A", "Test Person B"), all.map { it.displayName })
        assertEquals(listOf(ContactPhone(Synthetic.NUMBER_A, PhoneKind.MOBILE, null), ContactPhone("7000", PhoneKind.OTHER, "Studio")),
            all[0].phones)
        assertTrue(all[0].starred)
        assertEquals("Test Person B", reader.nameFor(Synthetic.NUMBER_B))
        assertNull(reader.nameFor("+10000000009"))

        val v1 = reader.version()
        p.db.execSQL("UPDATE raw_contacts SET version = 2 WHERE _id = 1")
        val v2 = reader.version()
        assertTrue(v1.isNotEmpty() && v1 != v2)
        p.db.execSQL("UPDATE raw_contacts SET contact_id = 2 WHERE _id = 1") // a join moves the raw contact
        assertTrue(reader.version() != v2)
        p.denyReads = true
        assertEquals("", reader.version())
        assertNull("a refused read is not an empty address book", reader.all(epoch))
        assertNull(reader.nameFor(Synthetic.NUMBER_A))
        assertTrue(log.all.contains(TelEvent.PROVIDER_REFUSED.name))
        assertFalse("no name or number in the log", log.all.contains("Test Person") || log.all.contains(Synthetic.NUMBER_A))
    }

    @Test fun stableIdsAreSaltedLookupKeysThatSurviveReaggregation() {
        val p = provider()
        p.phone(10, "Test Person A", Synthetic.NUMBER_A, Phone.TYPE_MOBILE, lookup = "0r10-SYNTHETICLOOKUP")
        p.phone(11, "Test Person B", Synthetic.NUMBER_B, Phone.TYPE_MOBILE, lookup = null)
        p.raw(1, contact = 10)
        p.raw(2, contact = 11)
        val first = reader().all(epoch)!!.associateBy { it.displayName }
        val a = first.getValue("Test Person A").stableId
        assertTrue(a.matches(Regex("[0-9a-f]{32}")))
        assertFalse("the raw lookup key is never sent", a.contains("synthetic", ignoreCase = true))
        assertEquals("no lookup key, no stable id", "", first.getValue("Test Person B").stableId)
        assertEquals(a, ContactIds { salt }.of("0r10-SYNTHETICLOOKUP", epoch))

        // Android re-aggregates: a new aggregate row id, the same lookup key.
        p.db.execSQL("UPDATE data SET contact_id = 20 WHERE contact_id = 10")
        p.db.execSQL("UPDATE raw_contacts SET contact_id = 20 WHERE contact_id = 10")
        val moved = reader().all(epoch)!!.single { it.displayName == "Test Person A" }
        assertEquals(20L, moved.contactId)
        assertEquals("stable across re-aggregation", a, moved.stableId)

        // Another salt (a new pairing) gives unlinkable ids.
        val other = reader(s = ByteArray(ContactIdSalt.BYTES) { 1 }).all(epoch)!!.single { it.displayName == "Test Person A" }
        assertTrue(other.stableId.length == 32 && other.stableId != a)
        // Another pairing epoch with the same salt (a salt regenerated after Unpair by a late read) is unlinkable too.
        val later = reader().all("epoch-2")!!.single { it.displayName == "Test Person A" }
        assertTrue(later.stableId.length == 32 && later.stableId != a && later.revision != moved.revision)
    }

    /**
     * Fixed outputs of both formulas (computed independently, outside the app): dropping the domain tag, a 0x00 byte,
     * the salt or the epoch, or reordering them, changes these values.
     */
    @Test fun idAndRevisionFormulasHaveFixedOutputs() {
        val ids = ContactIds { salt }
        assertEquals("47107838b85930ed11a3160bad21b7ba", ids.of("0r10-SYNTHETICLOOKUP", "epoch-1"))
        assertEquals("576d2c369361b9bb186678ce356ad9bc", ids.of("0r10-SYNTHETICLOOKUP", "epoch-2"))
        assertEquals("", ids.of(null, "epoch-1"))
        assertEquals("", ids.of("", "epoch-1"))
        assertEquals(3840182520079305171L, ids.revision(listOf(1L to 2L, 3L to 4L), "epoch-1"))
        assertEquals("the raw contacts' order does not matter", 3840182520079305171L,
            ids.revision(listOf(3L to 4L, 1L to 2L), "epoch-1"))
        assertEquals(0L, ids.revision(emptyList(), "epoch-1"))
    }

    @Test fun revisionChangesWithTheContactOnly() {
        val p = provider()
        p.phone(1, "Test Person A", Synthetic.NUMBER_A, Phone.TYPE_MOBILE)
        p.phone(2, "Test Person B", Synthetic.NUMBER_B, Phone.TYPE_MOBILE)
        p.raw(1, contact = 1)
        p.raw(2, contact = 2, version = 4)
        fun revs() = reader().all(epoch)!!.associate { it.contactId to it.revision }
        val r1 = revs()
        assertTrue(r1.values.all { it > 0 })
        p.db.execSQL("UPDATE raw_contacts SET version = 5 WHERE _id = 2")
        val r2 = revs()
        assertEquals("an edit of B leaves A's revision", r1[1L], r2[1L])
        assertTrue(r1[2L] != r2[2L])
        p.raw(3, contact = 1) // a second raw contact joined into A
        assertTrue(revs()[1L] != r2[1L])
        val otherSalt = reader(s = ByteArray(ContactIdSalt.BYTES) { 1 }).all(epoch)!!.associate { it.contactId to it.revision }
        assertTrue("the revision is salted: another gateway's differs", otherSalt[2L] != revs()[2L])
    }

    @Test fun observerReportsProviderChangesUntilStopped() {
        provider()
        val reader = reader()
        var changes = 0
        assertTrue(reader.observe({ changes++ }))
        assertTrue(reader.observing)
        val resolver = RuntimeEnvironment.getApplication().contentResolver
        resolver.notifyChange(ContactsContract.Contacts.CONTENT_URI, null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, changes)
        reader.stop()
        assertFalse(reader.observing)
        resolver.notifyChange(ContactsContract.Contacts.CONTENT_URI, null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, changes)
    }

    @Test fun aRefusedRegistrationIsNotKeptAndIsTriedAgain() {
        provider()
        val resolver = RuntimeEnvironment.getApplication().contentResolver
        var refuse = true
        val reader = ContactsReader(resolver, RecordingLog(), ContactIds { salt }) {
            if (refuse) throw SecurityException("no READ_CONTACTS (test)")
            resolver.registerContentObserver(ContactsContract.AUTHORITY_URI, true, it)
        }
        var changes = 0
        assertFalse(reader.observe({ changes++ }))
        assertFalse("a refused registration is not kept", reader.observing)
        refuse = false // READ_CONTACTS granted later
        assertTrue(reader.observe({ changes++ }))
        assertTrue(reader.observing)
        resolver.notifyChange(ContactsContract.Contacts.CONTENT_URI, null)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(1, changes)
        reader.stop()
    }

    @Test fun saltIsStoredOnceAndForgottenAtUnpair() {
        val dir = File(RuntimeEnvironment.getApplication().noBackupFilesDir, "telephony-test")
        val file = File(dir, ContactIdSalt.FILE_NAME)
        file.delete()
        val s1 = ContactIdSalt(file).get()
        assertEquals(ContactIdSalt.BYTES, s1.size)
        assertTrue(file.exists())
        assertTrue("the same salt after a restart", s1.contentEquals(ContactIdSalt(file).get()))
        val salt = ContactIdSalt(file)
        salt.forget()
        assertFalse(file.exists())
        assertFalse("a new pairing gets a new salt", s1.contentEquals(salt.get()))
        assertFalse(s1.contentEquals(ByteArray(ContactIdSalt.BYTES)))
    }
}

/** The merged manifest declares what the default-phone-app role and the SMS route need (resolved by Robolectric). */
@RunWith(RobolectricTestRunner::class)
class TelephonyManifestTest {
    private val app get() = RuntimeEnvironment.getApplication()

    @Test fun inCallServiceIsProtectedAndProvidesTheUi() {
        val s = app.packageManager.queryIntentServices(Intent("android.telecom.InCallService").setPackage(app.packageName),
            PackageManager.GET_META_DATA).single().serviceInfo
        assertEquals("android.permission.BIND_INCALL_SERVICE", s.permission)
        assertTrue(s.metaData.getBoolean("android.telecom.IN_CALL_SERVICE_UI"))
        assertFalse(s.metaData.getBoolean("android.telecom.IN_CALL_SERVICE_RINGING"))
    }

    @Test fun screeningServiceAndSmsReceiverAreProtected() {
        val screening = app.packageManager.queryIntentServices(
            Intent("android.telecom.CallScreeningService").setPackage(app.packageName), 0).single().serviceInfo
        assertEquals("android.permission.BIND_SCREENING_SERVICE", screening.permission)
        val sms = app.packageManager.queryBroadcastReceivers(
            Intent("android.provider.Telephony.SMS_RECEIVED").setPackage(app.packageName), 0).single().activityInfo
        assertEquals("android.permission.BROADCAST_SMS", sms.permission)
    }

    @Test fun missedCallReceiverAcceptsOnlyAPrivilegedSender() {
        val r = app.packageManager.queryBroadcastReceivers(
            Intent("android.telecom.action.SHOW_MISSED_CALLS_NOTIFICATION").setPackage(app.packageName), 0).single().activityInfo
        assertTrue(r.exported)
        assertEquals("android.permission.MODIFY_PHONE_STATE", r.permission)
    }

    @Test fun theDialPadHandlesDialAndTelLinks() {
        val dial = app.packageManager.queryIntentActivities(Intent(Intent.ACTION_DIAL).setPackage(app.packageName), 0)
        assertEquals(1, dial.size)
        val tel = app.packageManager.queryIntentActivities(
            Intent(Intent.ACTION_DIAL, Uri.parse("tel:" + Synthetic.NUMBER_A)).setPackage(app.packageName), 0)
        assertEquals(1, tel.size)
    }

    @Test fun noForbiddenPermissionIsDeclared() {
        val declared = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS).requestedPermissions!!.toSet()
        for (p in listOf("android.permission.REQUEST_INSTALL_PACKAGES",
            "android.permission.WRITE_SMS", "android.permission.WRITE_CALL_LOG", "android.permission.WRITE_CONTACTS",
            "android.permission.BIND_ACCESSIBILITY_SERVICE", "android.permission.MANAGE_OWN_CALLS",
            "android.permission.READ_PHONE_NUMBERS")) {
            assertFalse(p, p in declared)
        }
        // WRITE_SECURE_SETTINGS only where the self-ADB call-audio route ships (a `selfadb` product channel, D39/D40:
        // granted once over the app's own adb, used only to turn Wireless debugging back on); never anywhere else.
        assertEquals(WSS, BuildConfig.CALL_AUDIO_SELFADB, WSS in declared)
        assertTrue("android.permission.SEND_SMS" in declared)
    }

    private companion object {
        const val WSS = "android.permission.WRITE_SECURE_SETTINGS"
    }
}
