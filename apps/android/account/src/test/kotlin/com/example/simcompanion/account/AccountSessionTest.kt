package com.example.simcompanion.account

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertNotEquals
import org.junit.jupiter.api.Assertions.assertNull
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Sign-in, refresh rotation and reuse, 401 handling and sign-out against the fake server (ADR-0013 "Tokens"). */
class AccountSessionTest {
    private val server = FakeAccountServer()
    private val h = Harness(server.origin)

    @AfterEach
    fun stop() = server.close()

    private fun signedIn(): AccountInfo {
        server.addAccount(EMAIL, PASSWORD)
        return h.session.signIn(EMAIL, PASSWORD).ok()
    }

    private fun lastBody(path: String): JsonObject =
        Json.parseToJsonElement(server.bodies.last { it.first == "POST $path" }.second) as JsonObject

    private fun JsonObject.s(k: String) = (this[k] as? JsonPrimitive)?.contentOrNull

    private val currentServerSession get() = server.sessions.single { !it.revoked }

    @Test
    fun `sign-in seals the refresh token and keeps the access token in memory only`() {
        val account = signedIn()
        assertEquals(EMAIL, account.email)
        assertEquals(AccountSession.State.SignedIn, h.session.state())
        val s = currentServerSession
        val sealed = h.sessionFile.bytes!!.toString(Charsets.ISO_8859_1)
        assertFalse(sealed.contains(s.refresh), "the refresh token is sealed, not stored in clear")
        assertFalse(sealed.contains(s.access), "the access token is never stored")
        assertEquals(s.refresh, h.store.load()!!.refreshToken)

        val body = lastBody("/v1/customer/login")
        assertEquals(setOf("email", "password", "client", "installation_id"), body.keys, "exactly the contract's fields")
        assertEquals("app", body.s("client"))
        assertTrue(FileInstallationId.V4.matches(body.s("installation_id")!!))
        assertEquals(s.installationId, body.s("installation_id"))

        h.session.overview().ok()
        assertEquals(0, server.count("POST", "/v1/customer/token/refresh"), "a fresh access token is used as is")
    }

    @Test
    fun `the installation id is random, kept for the installation, and new for a new installation`() {
        signedIn()
        val first = lastBody("/v1/customer/login").s("installation_id")
        h.session.signOut()
        h.session.signIn(EMAIL, PASSWORD).ok()
        assertEquals(first, lastBody("/v1/customer/login").s("installation_id"), "same installation, same id")

        val reinstalled = Harness(server.origin) // new no-backup files: a reinstall
        reinstalled.session.signIn(EMAIL, PASSWORD).ok()
        assertNotEquals(first, lastBody("/v1/customer/login").s("installation_id"))
    }

    @Test
    fun `a wrong password and a locked account get the same answer and store nothing`() {
        server.addAccount(EMAIL, PASSWORD)
        assertEquals(AccountError.WrongCredentialsOrLocked, h.session.signIn(EMAIL, "wrong password 123").err())
        server.accounts[EMAIL]!!.locked = true
        assertEquals(AccountError.WrongCredentialsOrLocked, h.session.signIn(EMAIL, PASSWORD).err())
        assertNull(h.sessionFile.bytes)
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.NONE), h.session.state())
    }

    @Test
    fun `an unconfirmed address is reported after the right password`() {
        server.addAccount(EMAIL, PASSWORD, verified = false)
        assertEquals(AccountError.EmailNotVerified, h.session.signIn(EMAIL, PASSWORD).err())
        assertNull(h.sessionFile.bytes)
    }

    @Test
    fun `an expiring access token is refreshed, both tokens rotate, and the new refresh token is sealed`() {
        signedIn()
        val before = currentServerSession.refresh
        h.clock.advance(15 * 60_000L)
        h.session.overview().ok()
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
        val after = currentServerSession.refresh
        assertNotEquals(before, after)
        assertEquals(after, h.store.load()!!.refreshToken, "the rotated token replaced the old one")
        assertEquals(before, lastBody("/v1/customer/token/refresh").s("refresh_token"))
        assertEquals(setOf("refresh_token", "installation_id"), lastBody("/v1/customer/token/refresh").keys)
        h.session.overview().ok()
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"), "the new access token is used until it expires")
    }

    @Test
    fun `concurrent callers with an expired access token cause a single refresh`() {
        signedIn()
        h.clock.advance(15 * 60_000L)
        server.refreshDelayMillis = 300
        val results = runConcurrently(8) { h.session.overview() }
        results.forEach { it.ok() }
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
        assertEquals(8, server.count("GET", "/v1/customer/me"))
    }

    @Test
    fun `concurrent 401 answers cause a single refresh and one retry each`() {
        signedIn()
        server.expireAllAccess()
        server.refreshDelayMillis = 300
        val results = runConcurrently(6) { h.session.overview() }
        results.forEach { it.ok() }
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
        // Each caller sends at most two requests (one refused, one retry); a caller that started after the refresh
        // already had the new token and needed one.
        val me = server.count("GET", "/v1/customer/me")
        assertTrue(me in 7..12, "requests to /me: $me")
    }

    @Test
    fun `a 401 leads to one refresh and a single retry`() {
        signedIn()
        server.expireAllAccess()
        h.session.overview().ok()
        assertEquals(2, server.count("GET", "/v1/customer/me"))
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
    }

    @Test
    fun `a 401 after a fresh token ends the session without further retries`() {
        signedIn()
        server.expireAllAccess()
        server.meAlwaysUnauthenticated = true
        assertEquals(AccountError.SessionEnded, h.session.overview().err())
        assertEquals(2, server.count("GET", "/v1/customer/me"))
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
        assertNull(h.sessionFile.bytes, "tokens deleted")
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.SESSION_ENDED), h.session.state())
    }

    @Test
    fun `a reused refresh token revokes the session and the phone is signed out`() {
        signedIn()
        val copied = h.store.load()!!.refreshToken
        val installationId = h.installation.get()
        // Someone with a full copy of this phone's sign-in uses it first.
        val other = Harness(server.origin)
        other.api.refresh(copied, installationId).ok()
        h.clock.advance(15 * 60_000L)
        assertEquals(AccountError.SessionEnded, h.session.overview().err())
        assertNull(h.sessionFile.bytes, "tokens deleted on the phone")
        assertTrue(h.sealer.destroyed > 0, "the wrapping key is deleted too")
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.SESSION_ENDED), h.session.state())
        assertTrue(server.sessions.all { it.revoked }, "the server revoked the whole session, the copy's tokens too")
        assertEquals(AccountError.NotSignedIn, h.session.overview().err())
    }

    @Test
    fun `a refresh refused for another installation ends the session`() {
        signedIn()
        h.installationFile.bytes = "not-a-uuid".toByteArray() // replaced by a new id on next use
        h.clock.advance(15 * 60_000L)
        assertEquals(AccountError.SessionEnded, h.session.overview().err())
        assertNull(h.sessionFile.bytes)
    }

    @Test
    fun `a refresh that fails on the network or the server keeps the tokens`() {
        signedIn()
        h.clock.advance(15 * 60_000L)
        server.forceNext("/v1/customer/token/refresh", 503)
        assertEquals(AccountError.Server(503), h.session.overview().err())
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"), "a POST answered 503 is not repeated")
        assertEquals(AccountSession.State.SignedIn, h.session.state())
        h.session.overview().ok()
        assertEquals(2, server.count("POST", "/v1/customer/token/refresh"))
    }

    @Test
    fun `sign-out deletes the tokens and ends the server session`() {
        signedIn()
        assertTrue(h.session.signOut().serverConfirmed)
        assertNull(h.sessionFile.bytes)
        assertTrue(h.sealer.destroyed > 0)
        assertTrue(server.sessions.all { it.revoked })
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.USER), h.session.state())
        val before = server.count("GET", "/v1/customer/me")
        assertEquals(AccountError.NotSignedIn, h.session.overview().err())
        assertEquals(before, server.count("GET", "/v1/customer/me"), "nothing sent without a session")
    }

    @Test
    fun `sign-out without a network still deletes the tokens and says the server was not reached`() {
        signedIn()
        server.close()
        assertFalse(h.session.signOut().serverConfirmed)
        assertNull(h.sessionFile.bytes)
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.USER), h.session.state())
    }

    @Test
    fun `sign-out with a lapsed access token refreshes once, then ends the server session`() {
        signedIn()
        h.clock.advance(15 * 60_000L)
        assertTrue(h.session.signOut().serverConfirmed)
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"))
        assertTrue(server.sessions.all { it.revoked })
        assertNull(h.sessionFile.bytes)
    }

    @Test
    fun `sign-out everywhere deletes the tokens only after the server confirmed it`() {
        signedIn()
        Harness(server.origin).session.signIn(EMAIL, PASSWORD).ok() // a second session of the same account
        server.forceNext("/v1/customer/logout-all", 503)
        assertEquals(AccountError.Server(503), h.session.signOutEverywhere().err())
        assertEquals(AccountSession.State.SignedIn, h.session.state(), "not signed out when the server did not confirm")
        h.session.signOutEverywhere().ok()
        assertTrue(server.sessions.all { it.revoked })
        assertNull(h.sessionFile.bytes)
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.EVERYWHERE), h.session.state())
    }

    @Test
    fun `the account overview lists the sessions, and another session can be ended`() {
        signedIn()
        Harness(server.origin).session.signIn(EMAIL, PASSWORD).ok()
        val overview = h.session.overview().ok()
        assertEquals(2, overview.sessions.size)
        assertEquals(1, overview.sessions.count { it.current })
        assertFalse(overview.entitled)
        val other = overview.sessions.single { !it.current }
        h.session.revokeSession(other.id).ok()
        assertEquals(1, h.session.overview().ok().sessions.size)
        assertEquals(AccountError.Invalid("id"), h.session.revokeSession("../../admin").err(), "only a UUID reaches the path")
    }

    @Test
    fun `deletion needs the password, keeps this session, and can be cancelled`() {
        signedIn()
        assertEquals(AccountError.WrongCredentialsOrLocked, h.session.requestDeletion("not the password").err())
        assertEquals("2026-12-20T00:00:00Z", h.session.requestDeletion(PASSWORD).ok())
        assertEquals(setOf("password"), lastBody("/v1/customer/deletion").keys)
        assertTrue(h.session.overview().ok().account.deletionRequested)
        assertEquals(AccountError.Conflict, h.session.requestDeletion(PASSWORD).err())
        h.session.cancelDeletion().ok()
        assertFalse(h.session.overview().ok().account.deletionRequested)
    }

    @Test
    fun `after a restart the sealed refresh token restores the sign-in`() {
        signedIn()
        val restarted = h.restarted()
        assertEquals(AccountSession.State.SignedIn, restarted.state())
        restarted.overview().ok()
        assertEquals(1, server.count("POST", "/v1/customer/token/refresh"), "no access token survives a restart")
    }

    @Test
    fun `a sealed record that does not open is deleted and the phone is signed out`() {
        signedIn()
        val other = TestSealer() // another key: a copied file, or the key gone after a reinstall
        val store = SealedSessionStore(other, h.sessionFile)
        val s = AccountSession(h.api, store, h.installation, h.clock)
        assertEquals(AccountSession.State.SignedOut(AccountSession.SignedOutReason.NONE), s.state())
        assertNull(h.sessionFile.bytes)
    }

    private fun <T> runConcurrently(n: Int, block: () -> T): List<T> {
        val pool = Executors.newFixedThreadPool(n)
        val start = CountDownLatch(1)
        try {
            val futures = (1..n).map { pool.submit<T> { start.await(); block() } }
            start.countDown()
            return futures.map { it.get(30, TimeUnit.SECONDS) }
        } finally {
            pool.shutdownNow()
        }
    }
}
