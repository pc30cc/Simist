package com.example.simcompanion.account

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test

/** Sign-up, verification with resend and its cooldown, password reset (ADR-0013 "Verify and resend"). */
class VerificationAndResetTest {
    private val server = FakeAccountServer()
    private val h = Harness(server.origin)

    @AfterEach
    fun stop() = server.close()

    private fun resends() = server.count("POST", "/v1/customer/verify/resend")

    @Test
    fun `sign-up sends exactly the contract's fields with the current legal versions`() {
        val legal = h.client.legal().ok()
        h.client.signUp(EMAIL, PASSWORD, "fa", legal).ok()
        val body = Json.parseToJsonElement(server.bodies.last { it.first == "POST /v1/customer/signup" }.second) as JsonObject
        assertEquals(
            setOf("email", "password", "locale", "accept_terms_version", "accept_privacy_version", "client"),
            body.keys,
            "no referral code unless given; nothing about the phone",
        )
        assertEquals(1, server.emailsSent.get())
    }

    @Test
    fun `resend waits out the 60 second cooldown after sign-up, then sends`() {
        h.client.signUp(EMAIL, PASSWORD, "en", server.legal).ok()
        assertEquals(AccountError.CoolingDown(60), h.client.resendVerification(EMAIL).err())
        h.clock.advance(30_000)
        assertEquals(30, h.client.resendWaitSeconds(EMAIL))
        assertEquals(AccountError.CoolingDown(30), h.client.resendVerification(EMAIL).err())
        assertEquals(0, resends(), "nothing is sent while the screen counts down")
        h.clock.advance(30_000)
        assertEquals(0, h.client.resendWaitSeconds(EMAIL))
        h.client.resendVerification(EMAIL).ok()
        assertEquals(1, resends())
        assertEquals(60, h.client.resendWaitSeconds(EMAIL))
    }

    @Test
    fun `at most five emails an hour, as on the server`() {
        h.client.signUp(EMAIL, PASSWORD, "en", server.legal).ok() // the first email
        repeat(4) {
            h.clock.advance(60_000)
            h.client.resendVerification(EMAIL).ok()
        }
        assertEquals(4, resends())
        h.clock.advance(60_000)
        val wait = h.client.resendWaitSeconds(EMAIL)
        assertEquals(3_600L - 5 * 60, wait, "the sixth waits until the first is an hour old")
        assertEquals(AccountError.CoolingDown(wait), h.client.resendVerification(EMAIL).err())
        assertEquals(4, resends())
        h.clock.advance(wait * 1000)
        h.client.resendVerification(EMAIL).ok()
        assertEquals(5, resends())
    }

    @Test
    fun `a 429 from the server holds the button for its Retry-After`() {
        server.rateLimited["/v1/customer/verify/resend"] = 120
        assertEquals(AccountError.RateLimited(120), h.client.resendVerification(EMAIL).err())
        assertEquals(120, h.client.resendWaitSeconds(EMAIL))
        assertEquals(AccountError.CoolingDown(120), h.client.resendVerification(EMAIL).err())
        assertEquals(1, resends())
    }

    @Test
    fun `each address has its own count`() {
        h.client.signUp(EMAIL, PASSWORD, "en", server.legal).ok()
        assertTrue(h.client.resendWaitSeconds("USER@example.com ") > 0, "the same address, written differently")
        assertEquals(0, h.client.resendWaitSeconds("other@example.com"))
    }

    @Test
    fun `the emailed link confirms the address, once`() {
        h.client.signUp(EMAIL, PASSWORD, "en", server.legal).ok()
        val token = server.verifyTokens.keys.single()
        assertEquals(AccountError.EmailNotVerified, h.session.signIn(EMAIL, PASSWORD).err())
        assertEquals(VerifyResult.VERIFIED, h.client.verify("https://accounts.example.test/my/verify#t=$token").ok())
        assertEquals(AccountError.LinkInvalid, h.client.verify(token).err(), "single use")
        assertEquals(AccountError.LinkInvalid, h.client.verify("no token here").err())
        h.session.signIn(EMAIL, PASSWORD).ok()
    }

    @Test
    fun `password reset by link sets a new password and ends existing sessions`() {
        server.addAccount(EMAIL, PASSWORD)
        h.session.signIn(EMAIL, PASSWORD).ok()
        h.client.startPasswordReset(EMAIL).ok()
        assertEquals(AccountError.CoolingDown(60), h.client.startPasswordReset(EMAIL).err())
        val token = server.newEmailToken(server.resetTokens, server.accounts[EMAIL]!!)
        assertEquals(AccountError.Invalid("password"), h.client.finishPasswordReset(token, "too short").err())
        h.client.finishPasswordReset("https://accounts.example.test/my/reset#t=$token", "a brand new passphrase").ok()
        h.clock.advance(15 * 60_000L)
        assertEquals(AccountError.SessionEnded, h.session.overview().err(), "the reset revoked this phone's session")
        h.session.signIn(EMAIL, "a brand new passphrase").ok()
    }
}
