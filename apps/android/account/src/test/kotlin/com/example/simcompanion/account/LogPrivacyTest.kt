package com.example.simcompanion.account

import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.io.ByteArrayOutputStream
import java.io.PrintStream

/**
 * No token, email address, password or emailed-link token in the log, on stdout/stderr, or in the text form of any
 * value the client returns (ADR-0013 "Logging"), across every operation and the error paths.
 */
class LogPrivacyTest {
    private val server = FakeAccountServer()

    @AfterEach
    fun stop() = server.close()

    @Test
    fun `no secret or address reaches the log, the console or a value's text`() {
        val h = Harness(server.origin)
        val outputs = mutableListOf<Any?>()
        val console = ByteArrayOutputStream()
        val out = System.out
        val err = System.err
        System.setOut(PrintStream(console, true))
        System.setErr(PrintStream(console, true))
        try {
            outputs += h.client.legal()
            outputs += h.client.signUp(EMAIL, PASSWORD, "en", server.legal)
            outputs += h.client.resendVerification(EMAIL)
            outputs += h.session.signIn(EMAIL, PASSWORD) // not verified yet
            val verifyToken = server.verifyTokens.keys.single()
            outputs += h.client.verify("https://accounts.example.test/my/verify#t=$verifyToken")
            outputs += h.session.signIn(EMAIL, "wrong password here")
            outputs += h.session.signIn(EMAIL, PASSWORD)
            outputs += h.store.load()
            outputs += h.session.overview()
            h.clock.advance(15 * 60_000L)
            outputs += h.session.overview() // refresh
            server.expireAllAccess()
            outputs += h.session.overview() // 401, refresh, retry
            outputs += h.session.requestDeletion(PASSWORD)
            outputs += h.session.cancelDeletion()
            outputs += h.client.startPasswordReset(EMAIL)
            val resetToken = server.newEmailToken(server.resetTokens, server.accounts[EMAIL]!!)
            outputs += h.client.finishPasswordReset(resetToken, "another long passphrase")
            outputs += h.session.overview() // session ended by the reset
            outputs += h.session.signIn(EMAIL, "another long passphrase")
            outputs += h.session.signOut()
            outputs += HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"password\":\"$PASSWORD\"}", bearer = "at_secret_value")
        } finally {
            System.setOut(out)
            System.setErr(err)
        }

        val secrets = server.issued.toList() + listOf(EMAIL, PASSWORD, "another long passphrase", "wrong password here", "at_secret_value")
        assertTrue(server.issued.size >= 8, "the flow issued tokens to look for")
        val logText = h.log.lines.joinToString("\n")
        assertTrue(h.log.lines.isNotEmpty())
        val texts = mapOf("log" to logText, "console" to console.toString(Charsets.UTF_8), "values" to outputs.joinToString("\n") { it.toString() })
        for ((where, text) in texts) {
            for (s in secrets) {
                assertFalse(text.contains(s, ignoreCase = true), "$where holds a secret or address (${s.take(4)}…)")
            }
            assertFalse(text.contains("example.com", ignoreCase = true), "$where holds a domain of an address")
        }
        // Lines are enums and numbers only.
        val allowed = Regex("^event=[A-Z_]+( op=[A-Z_]+)?( status=[0-9]+)?( attempt=[0-9]+)?( failure=[A-Z_]+)?$")
        h.log.lines.forEach { assertTrue(allowed.matches(it), "unexpected log line shape: $it") }
    }
}
