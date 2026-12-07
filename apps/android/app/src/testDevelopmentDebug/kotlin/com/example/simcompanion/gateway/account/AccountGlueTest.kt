package com.example.simcompanion.gateway.account

import android.app.Application
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Looper
import com.example.simcompanion.account.AccountError
import com.example.simcompanion.account.FileInstallationId
import com.example.simcompanion.account.SealedSessionStore
import com.example.simcompanion.account.ServiceEndpoint
import com.example.simcompanion.account.StoredSession
import com.example.simcompanion.gateway.AccountEntry
import com.example.simcompanion.gateway.MainActivity
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.pairing.FakeAndroidKeyStore
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import com.sun.net.httpserver.HttpServer
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.util.concurrent.atomic.AtomicReference

/**
 * The Android glue of customer sign-in in the development debug build (ADR-0013): the sealed refresh token in the
 * no-backup directory, the entry beside the development tabs, the manifest, and an account screen that sends nothing
 * when the build has no server. The Keystore is [FakeAndroidKeyStore] (plain in-memory keys): what the phone's Keystore
 * adds (non-exportable keys, StrongBox) is not tested here.
 */
@RunWith(RobolectricTestRunner::class)
class AccountGlueTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val token = "rt_" + "A".repeat(40)

    private companion object {
        const val ORIGIN = "http://127.0.0.1:8080"
    }

    private fun resetSingletons() {
        LinkTestController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
        AccountController::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
        AccountGraph::class.java.getDeclaredField("instance").apply { isAccessible = true }.set(null, null)
    }

    @Before
    fun setUp() {
        FakeAndroidKeyStore.install()
        resetSingletons()
    }

    @After
    fun tearDown() {
        resetSingletons()
        FakeAndroidKeyStore.uninstall()
    }

    private fun dir() = File(app.noBackupFilesDir, "account")

    @Test
    fun theRefreshTokenIsSealedInTheNoBackupDirectoryAndClearedWithItsKey() {
        val store = SealedSessionStore(AccountKeySealer(), NoBackupFile(dir(), "session-v1.bin"))
        store.save(StoredSession(ORIGIN, token, "2027-02-04T00:00:00Z"))
        val raw = File(dir(), "session-v1.bin").readBytes()
        assertFalse("the file holds no plain token", String(raw, Charsets.ISO_8859_1).contains("AAAAAAAA"))
        assertEquals(1, raw[0].toInt())
        assertEquals(token, store.load()?.refreshToken)
        store.clear()
        assertFalse(File(dir(), "session-v1.bin").exists())
        assertNull(store.load())
    }

    @Test
    fun aRecordDoesNotOpenWithoutItsKeyOrWhenChanged() {
        val sealer = AccountKeySealer()
        val sealed = sealer.seal("payload".toByteArray())
        assertArrayEquals("payload".toByteArray(), sealer.open(sealed))
        val flipped = sealed.copyOf().also { it[it.size - 1] = (it[it.size - 1].toInt() xor 1).toByte() }
        assertNull("a changed byte does not open", sealer.open(flipped))
        assertNull("another format byte does not open", sealer.open(sealed.copyOf().also { it[0] = 2 }))
        sealer.destroy()
        assertNull("after the key is gone (a reinstall), nothing opens", sealer.open(sealed))
        // The pairing key is untouched by this alias: a different sealer key never opens it.
        assertNull(AccountKeySealer("sc_other_alias").open(sealed))
    }

    @Test
    fun aStoredRecordThatNoLongerOpensIsDeletedAndReadsAsSignedOut() {
        val file = NoBackupFile(dir(), "session-v1.bin")
        SealedSessionStore(AccountKeySealer(), file).save(StoredSession(ORIGIN, token, "2027-02-04T00:00:00Z"))
        AccountKeySealer().destroy() // what a reinstall or a restored copy amounts to
        assertNull(SealedSessionStore(AccountKeySealer(), file).load())
        assertNull("the unreadable file is gone", file.read())
    }

    @Test
    fun theInstallationIdIsARandomV4KeptInTheNoBackupDirectory() {
        val first = FileInstallationId(NoBackupFile(dir(), "installation-id")).get()
        assertTrue(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$").matches(first))
        assertEquals(first, FileInstallationId(NoBackupFile(dir(), "installation-id")).get())
        File(dir(), "installation-id").delete() // a reinstall
        assertFalse(first == FileInstallationId(NoBackupFile(dir(), "installation-id")).get())
    }

    @Test
    fun theDevelopmentScreensOfferTheAccountEntryAndStayTheDefaultTab() {
        shadowOf(app).grantPermissions(*LinkTestController.REQUIRED_PERMISSIONS)
        val entry = AccountEntry.find(app)
        assertNotNull("development debug builds have the account screens", entry)
        assertEquals(AccountActivity::class.java.name, entry!!.intent.component?.className)
        assertEquals(app.getString(R.string.account_entry_label), entry.label)
        assertNull("a build that is not debuggable shows no entry", AccountEntry.find(app, debug = false))
        val ac = Robolectric.buildActivity(MainActivity::class.java, Intent(app, MainActivity::class.java)).setup()
        assertEquals("diagnostics stay the launch default", 0, ac.get().tab)
    }

    @Test
    fun theManifestAsksForInternetAndKeepsTheAccountScreenPrivate() {
        @Suppress("DEPRECATION")
        val info = app.packageManager.getPackageInfo(app.packageName, PackageManager.GET_PERMISSIONS or PackageManager.GET_ACTIVITIES)
        assertTrue(info.requestedPermissions!!.contains("android.permission.INTERNET"))
        val activity = info.activities!!.single { it.name == AccountActivity::class.java.name }
        assertFalse("only the app itself opens it", activity.exported)
    }

    @Test
    fun withoutAServerTheAccountScreenSendsNothingAndSaysSo() {
        assertNull("the build sets no address by default", ServiceEndpoint.configured())
        Robolectric.buildActivity(AccountActivity::class.java).setup()
        val c = AccountController.get(AccountGraph.get(app))
        assertNull(c.endpoint)
        c.signIn("user@example.com", "correct horse battery")
        assertEquals(Notice.Failed(AccountError.NotConfigured), c.notice)
        assertFalse(c.busy)
    }

    @Test
    fun theDevelopmentServerIsThePhoneOrTheEmulatorHostAndOnlyWhenSwitchedOn() {
        val off = DevServerSetting.Value("http://10.0.2.2:8080", enabled = false)
        assertNull("switched off: the build's (empty) address", DevServerSetting.resolve(debug = true, setting = off))
        val on = off.copy(enabled = true)
        assertEquals("http://10.0.2.2:8080", DevServerSetting.resolve(debug = true, setting = on)?.origin)
        assertNull("never in a build that is not debuggable", DevServerSetting.resolve(debug = false, setting = on))
        for (other in listOf("http://192.168.1.20:8080", "https://account.example.com", "https://203.0.113.7")) {
            assertNull(other, DevServerSetting.resolve(true, DevServerSetting.Value(other, true)))
        }
    }

    /** Runs the main looper until the controller has read the sign-in state and no operation is running. */
    private fun settle(c: AccountController) {
        val until = System.nanoTime() + 15_000_000_000L
        while (System.nanoTime() < until) {
            shadowOf(Looper.getMainLooper()).idle()
            if (c.stateKnown && !c.busy) return
            Thread.sleep(10)
        }
        throw AssertionError("the account controller did not settle")
    }

    @Test
    fun aSavedDevelopmentServerRebuildsTheClientWhileSignedOut() {
        val c = AccountController.get(AccountGraph.get(app))
        c.saveDevServer("http://127.0.0.1:8080", enabled = true)
        assertEquals(Notice.DevServerSaved, c.notice)
        assertEquals("http://127.0.0.1:8080", c.endpoint?.origin)
        assertTrue(c.endpoint!!.isDevelopmentOverride)
        settle(c)
        c.saveDevServer("http://203.0.113.7", enabled = true)
        assertEquals(Notice.DevServerInvalid, c.notice)
        assertEquals("http://127.0.0.1:8080", c.endpoint?.origin)
        c.saveDevServer("", enabled = false)
        assertNull(c.endpoint)
    }

    @Test
    fun theDevelopmentServerCannotBeChangedWhileSignedIn() {
        // A phone signed in with a development server: its sealed session names that server. Nothing listens on it, so
        // the account overview the screen loads fails on the network, which keeps the session.
        val port = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        val origin = "http://127.0.0.1:$port"
        DevServerSetting(app.getSharedPreferences(DevServerSetting.PREFS, Context.MODE_PRIVATE)).write(DevServerSetting.Value(origin, true))
        SealedSessionStore(AccountKeySealer(), NoBackupFile(dir(), "session-v1.bin")).save(StoredSession(origin, token, "2027-02-04T00:00:00Z"))
        val c = AccountController.get(AccountGraph.get(app))
        assertFalse("not before the sign-in state is known", c.stateKnown)
        c.saveDevServer("http://10.0.2.2:8080", enabled = true)
        assertEquals(origin, c.endpoint?.origin)
        settle(c)
        assertTrue(c.signedIn)
        c.saveDevServer("http://10.0.2.2:8080", enabled = true)
        assertEquals("refused while signed in", origin, c.endpoint?.origin)
        assertEquals(origin, c.devServer.read().url)
        assertTrue(c.notice != Notice.DevServerSaved)
        assertTrue("the session is kept", SealedSessionStore(AccountKeySealer(), NoBackupFile(dir(), "session-v1.bin")).load() != null)
    }

    @Test
    fun aSignUpRefusedForOldLegalVersionsLoadsTheCurrentOnes() {
        val terms = AtomicReference("2026-12-01")
        val server = HttpServer.create(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0)
        server.createContext("/") { ex ->
            ex.requestBody.readBytes()
            ex.responseHeaders.set("Connection", "close")
            ex.responseHeaders.set("Content-Type", "application/json")
            val (status, body) = when (ex.requestURI.path) {
                "/v1/public/legal" -> 200 to "{\"terms_version\":\"${terms.get()}\",\"privacy_version\":\"2026-12-01\"}"
                else -> 422 to "{\"error\":{\"code\":\"validation_failed\",\"message\":\"x\",\"field\":\"accept_terms_version\"}}"
            }
            val b = body.toByteArray()
            ex.sendResponseHeaders(status, b.size.toLong())
            ex.responseBody.use { it.write(b) }
        }
        server.start()
        try {
            val c = AccountController.get(AccountGraph.get(app))
            c.saveDevServer("http://127.0.0.1:${server.address.port}", enabled = true)
            settle(c)
            c.loadLegal()
            settle(c)
            assertEquals("2026-12-01", c.legal?.termsVersion)
            terms.set("2026-12-24") // the Terms change before the person taps "create"
            c.signUp("user@example.com", "correct horse battery", "en")
            settle(c)
            assertEquals(Notice.LegalChanged, c.notice)
            assertEquals("the current versions, to accept again", "2026-12-24", c.legal?.termsVersion)
        } finally {
            server.stop(0)
        }
    }
}
