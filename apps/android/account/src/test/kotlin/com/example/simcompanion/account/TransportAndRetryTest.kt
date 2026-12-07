package com.example.simcompanion.account

import org.junit.jupiter.api.AfterEach
import org.junit.jupiter.api.Assertions.assertEquals
import org.junit.jupiter.api.Assertions.assertFalse
import org.junit.jupiter.api.Assertions.assertTrue
import org.junit.jupiter.api.Test
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/** Bounded timeouts and retries, no redirects, bounded answers (ADR-0013 "Transport", "Requests"). */
class TransportAndRetryTest {
    private val server = FakeAccountServer()
    private val short = UrlConnectionTransport.Timeouts(connectMillis = 1_000, readMillis = 300, hardDeadlineMillis = 2_000)

    @AfterEach
    fun stop() = server.close()

    @Test
    fun `a POST is not repeated after a timeout, because it may have reached the server`() {
        server.addAccount(EMAIL, PASSWORD)
        server.delayMillis["/v1/customer/login"] = 1_500
        val h = Harness(server.origin, timeouts = short)
        assertEquals(AccountError.Network(TransportException.Kind.TIMEOUT, sent = true), h.session.signIn(EMAIL, PASSWORD).err())
        assertEquals(1, server.count("POST", "/v1/customer/login"))
        assertTrue(h.sleeper.sleeps.isEmpty())
    }

    @Test
    fun `a GET is repeated after a timeout, at most three attempts with bounded backoff`() {
        server.delayMillis["/v1/public/legal"] = 1_500
        val h = Harness(server.origin, timeouts = short)
        val started = System.nanoTime()
        assertEquals(AccountError.Network(TransportException.Kind.TIMEOUT, sent = true), h.client.legal().err())
        assertEquals(3, server.count("GET", "/v1/public/legal"))
        assertEquals(listOf(500L, 1_500L), h.sleeper.sleeps.toList())
        assertTrue((System.nanoTime() - started) / 1_000_000 < 3 * 2_000 + 1_000, "each attempt ends by its deadline")
    }

    @Test
    fun `a GET answered 503 is repeated and can then succeed`() {
        server.forceNext("/v1/public/legal", 503, 502)
        val h = Harness(server.origin)
        assertEquals("2026-12-01", h.client.legal().ok().termsVersion)
        assertEquals(3, server.count("GET", "/v1/public/legal"))
    }

    @Test
    fun `no attempt starts after the retry budget`() {
        server.forceNext("/v1/public/legal", 503, 503, 503)
        val clock = FakeClock()
        val h = Harness(server.origin, clock = clock, sleeper = RecordingSleeper(clock), retry = RetryPolicy(3, listOf(6_000), 5_000))
        assertEquals(AccountError.Server(503), h.client.legal().err())
        assertEquals(2, server.count("GET", "/v1/public/legal"), "the backoff used up the budget: no third attempt")
    }

    @Test
    fun `a request that never reached a server is repeated a bounded number of times, then reported`() {
        val closedPort = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
        val attempts = AtomicInteger()
        val endpoint = ServiceEndpoint.developmentServer("http://127.0.0.1:$closedPort")!!
        val real = UrlConnectionTransport(endpoint, Harness.USER_AGENT, short)
        val clock = FakeClock()
        val sleeper = RecordingSleeper(clock)
        val api = AccountApi({ attempts.incrementAndGet(); real.execute(it) }, RetryPolicy(), clock, sleeper)
        val r = api.login(EMAIL, PASSWORD, "6f1c3c2e-6b4b-4c41-9b0e-3b8d2f0f4a11")
        assertEquals(AccountError.Network(TransportException.Kind.NETWORK, sent = false), r.err())
        assertEquals(3, attempts.get(), "safe to repeat (nothing was sent), but never more than three attempts")
        assertEquals(listOf(500L, 1_500L), sleeper.sleeps.toList())
    }

    @Test
    fun `a server that sends one byte at a time is cut off by the hard deadline`() {
        server.dripMillisPerByte["/v1/public/legal"] = 200
        val t = UrlConnectionTransport.Timeouts(connectMillis = 1_000, readMillis = 1_000, hardDeadlineMillis = 1_200)
        val h = Harness(server.origin, timeouts = t, retry = RetryPolicy(maxAttempts = 1))
        val started = System.nanoTime()
        assertEquals(AccountError.Network(TransportException.Kind.TIMEOUT, sent = true), h.client.legal().err())
        val ms = (System.nanoTime() - started) / 1_000_000
        assertTrue(ms < 3_000, "ended after $ms ms, not after the whole slow body")
    }

    @Test
    fun `a 429 is not repeated and carries Retry-After`() {
        server.addAccount(EMAIL, PASSWORD)
        server.rateLimited["/v1/customer/login"] = 60
        val h = Harness(server.origin)
        assertEquals(AccountError.RateLimited(60), h.session.signIn(EMAIL, PASSWORD).err())
        assertEquals(1, server.count("POST", "/v1/customer/login"))
    }

    @Test
    fun `a 429 on a GET is not repeated either`() {
        server.addAccount(EMAIL, PASSWORD)
        val h = Harness(server.origin)
        h.session.signIn(EMAIL, PASSWORD).ok()
        server.rateLimited["/v1/customer/me"] = 30
        assertEquals(AccountError.RateLimited(30), h.session.overview().err())
        assertEquals(1, server.count("GET", "/v1/customer/me"))
        assertEquals(AccountSession.State.SignedIn, h.session.state(), "a rate limit keeps the session")
    }

    @Test
    fun `a redirect is not followed and nothing reaches its target`() {
        val elsewhere = FakeAccountServer()
        try {
            server.redirectTo["/v1/public/legal"] = elsewhere.origin
            server.redirectTo["/v1/customer/login"] = elsewhere.origin
            server.addAccount(EMAIL, PASSWORD)
            val h = Harness(server.origin)
            assertEquals(AccountError.Server(302), h.client.legal().err())
            assertEquals(AccountError.Server(302), h.session.signIn(EMAIL, PASSWORD).err())
            assertEquals(0, elsewhere.count("GET", "/v1/public/legal"))
            assertEquals(0, elsewhere.count("POST", "/v1/customer/login"), "the password never goes to the redirect target")
        } finally {
            elsewhere.close()
        }
    }

    @Test
    fun `a captive portal page is an unexpected answer, not a success`() {
        server.htmlAnswer["/v1/public/legal"] = true
        assertEquals(AccountError.Server(200), Harness(server.origin).client.legal().err())
    }

    @Test
    fun `an oversized answer is refused and not repeated`() {
        server.hugeAnswer["/v1/public/legal"] = true
        assertEquals(
            AccountError.Network(TransportException.Kind.RESPONSE_TOO_LARGE, sent = true),
            Harness(server.origin).client.legal().err(),
        )
        assertEquals(1, server.count("GET", "/v1/public/legal"))
    }

    @Test
    fun `a TLS failure is reported and never repeated`() {
        val accepted = AtomicInteger()
        val plain = ServerSocket(0, 5, InetAddress.getByName("127.0.0.1"))
        val acceptor = thread(isDaemon = true) {
            try {
                while (true) {
                    plain.accept().use { s ->
                        accepted.incrementAndGet()
                        s.getOutputStream().write("HTTP/1.1 400 Bad Request\r\n\r\n".toByteArray())
                    }
                }
            } catch (e: Exception) {
                // closed
            }
        }
        try {
            val endpoint = ServiceEndpoint.release("https://127.0.0.1:${plain.localPort}")!!
            val api = AccountApi(UrlConnectionTransport(endpoint, Harness.USER_AGENT, short), RetryPolicy(), FakeClock(), RecordingSleeper())
            assertEquals(AccountError.Network(TransportException.Kind.TLS, sent = false), api.legal().err())
            assertEquals(1, accepted.get())
        } finally {
            plain.close()
            acceptor.join(1_000)
        }
    }

    @Test
    fun `requests carry the fixed user agent and ask for their own connection`() {
        val h = Harness(server.origin)
        h.client.legal().ok()
        assertEquals(listOf(Harness.USER_AGENT), server.userAgents.toList())
        assertFalse(server.userAgents.single().contains("Dalvik"))
        assertEquals("close", server.connectionHeaders.single().lowercase())
        server.addAccount(EMAIL, PASSWORD)
        h.session.signIn(EMAIL, PASSWORD).ok()
        h.session.overview().ok()
        h.session.signOut()
        assertEquals(4, server.clientPorts.toSet().size, "four requests, four connections")
    }

    @Test
    fun `error codes map to what the screens can say`() {
        val h = Harness(server.origin)
        assertEquals(AccountError.Invalid("password"), h.api.signup(EMAIL, "short", "en", server.legal).err())
        assertEquals(
            AccountError.Invalid("accept_terms_version"),
            h.api.signup(EMAIL, PASSWORD, "en", LegalVersions("old", "old", null)).err(),
        )
        assertEquals(AccountError.LinkInvalid, h.api.verify("x".repeat(43)).err())
        server.forceNext("/v1/customer/login", 500)
        assertEquals(AccountError.Server(500), h.session.signIn(EMAIL, PASSWORD).err())
        assertEquals(1, server.count("POST", "/v1/customer/login"), "a POST answered 500 is not repeated")
        server.forceNext("/v1/public/legal", 418)
        assertEquals(AccountError.Refused(418, "forced"), h.client.legal().err())
    }

    @Test
    fun `the transport sends only the contract's requests`() {
        val t = UrlConnectionTransport(ServiceEndpoint.developmentServer(server.origin)!!, Harness.USER_AGENT)
        val inst = "6f1c3c2e-6b4b-4c41-9b0e-3b8d2f0f4a11"
        val refused = listOf(
            HttpRequest(HttpMethod.GET, "/admin"),
            HttpRequest(HttpMethod.GET, "/v1/../admin"),
            HttpRequest(HttpMethod.GET, "//evil.example/v1/public/legal"),
            HttpRequest(HttpMethod.GET, "/v1/public/legal?x=1"),
            HttpRequest(HttpMethod.POST, "/v1/public/legal"),
            HttpRequest(HttpMethod.GET, "/v1/public/legal", "{\"x\":\"y\"}"),
            HttpRequest(HttpMethod.POST, "/v1/customer/sms", "{\"sms\":\"synthetic\"}"),
            // A field the contract does not name, a nested value, a number, an empty body, a body that is not JSON.
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"email\":\"$EMAIL\",\"password\":\"p\",\"client\":\"app\",\"installation_id\":\"$inst\",\"sms\":\"x\"}"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"email\":{\"sms\":\"x\"}}"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"email\":1}"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{}"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "sms=x"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"email\":\"${"a".repeat(AccountRoutes.MAX_FIELD_CHARS + 1)}\"}"),
            // The access token only where the contract asks for it; no body where it has none.
            HttpRequest(HttpMethod.GET, "/v1/customer/me"),
            HttpRequest(HttpMethod.POST, "/v1/customer/login", "{\"email\":\"$EMAIL\"}", bearer = "at_x"),
            HttpRequest(HttpMethod.POST, "/v1/customer/logout", "{}", bearer = "at_x"),
            HttpRequest(HttpMethod.POST, "/v1/customer/sessions/not-a-uuid/revoke", bearer = "at_x"),
            HttpRequest(HttpMethod.POST, "/v1/customer/sessions/$inst/revoke/x", bearer = "at_x"),
        )
        for (r in refused) {
            val e = runCatching { t.execute(r) }.exceptionOrNull()
            assertTrue(e is IllegalArgumentException, "refused: $r ${r.jsonBody}")
        }
        assertTrue(server.bodies.isEmpty(), "nothing reached the server")
        assertEquals(200, t.execute(HttpRequest(HttpMethod.GET, "/v1/public/legal")).status)
    }

    @Test
    fun `the test JVM turns off the JDK's resend of a buffered POST`() {
        assertEquals("false", System.getProperty("sun.net.http.retryPost"), "set in account/build.gradle.kts")
    }

    @Test
    fun `a POST whose connection closes before an answer is sent once, in either body mode`() {
        val received = AtomicInteger()
        val silent = ServerSocket(0, 5, InetAddress.getByName("127.0.0.1"))
        val acceptor = thread(isDaemon = true) {
            try {
                while (true) {
                    silent.accept().use { s ->
                        received.incrementAndGet()
                        s.soTimeout = 500
                        runCatching { s.getInputStream().read(ByteArray(8192)) }
                    } // closed without an answer
                }
            } catch (e: Exception) {
                // closed
            }
        }
        try {
            val endpoint = ServiceEndpoint.developmentServer("http://127.0.0.1:${silent.localPort}")!!
            for (mode in UrlConnectionTransport.PostMode.entries) {
                received.set(0)
                val api = AccountApi(UrlConnectionTransport(endpoint, Harness.USER_AGENT, short, postMode = mode), RetryPolicy(), FakeClock(), RecordingSleeper())
                assertEquals(AccountError.Network(TransportException.Kind.NETWORK, sent = true), api.refresh("rt_" + "A".repeat(43), "6f1c3c2e-6b4b-4c41-9b0e-3b8d2f0f4a11").err())
                Thread.sleep(300)
                assertEquals(1, received.get(), "$mode: a refresh is never sent twice by the HTTP stack")
            }
        } finally {
            silent.close()
            acceptor.join(1_000)
        }
    }

    @Test
    fun `in fixed-length mode the JDK drops the body of a 401, which is why the JVM tests buffer`() {
        // The app streams (PostMode.FIXED_LENGTH). On the JDK a 401 then has no readable body; Android has its own
        // HttpURLConnection, where this is UNVERIFIED until a phone run (ADR-0013 "Requests").
        server.addAccount(EMAIL, PASSWORD)
        val streaming = Harness(server.origin, postMode = UrlConnectionTransport.PostMode.FIXED_LENGTH)
        assertEquals(AccountError.Unauthenticated, streaming.session.signIn(EMAIL, "wrong password 123").err())
        val buffered = Harness(server.origin)
        assertEquals(AccountError.WrongCredentialsOrLocked, buffered.session.signIn(EMAIL, "wrong password 123").err())
    }
}
