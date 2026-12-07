package com.example.simcompanion.account

import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLException

/**
 * The account API over the platform's HttpURLConnection (ADR-0013 "Transport", "Requests"). No new HTTP library: on
 * Android this is the system stack, which applies the app's network security config (cleartext off; system trust
 * anchors only), so a plain-HTTP origin is refused there unless the debug config allows its loopback host.
 *
 * Per request:
 * - bounded: a connect timeout, a read timeout per read, and a hard deadline for the whole exchange: before the body
 *   a watchdog closes the connection at the deadline, and while the body is read the reading thread stops at its first
 *   read past it (a server that drips one byte at a time cannot hold a request open); an abandoned exchange is closed
 *   on another thread, so the caller never waits for a close;
 * - no redirects followed (a 3xx is returned as is and treated as an unexpected answer), no response cache, no cookies
 *   kept by this client, a response of at most [maxResponseBytes];
 * - `Connection: close`: every request asks for its own connection. A server that answers `Connection: close` too (Go's
 *   net/http does for such a request) leaves the stack nothing to reuse; the JDK's stack keeps the connection for reuse
 *   when the answer does not say so (checked on JDK 21) and then fails on it, which is why the POST mode matters:
 * - every POST body in fixed-length streaming mode ([PostMode]), so the stack holds no copy it could send again (a silent
 *   resend of a refresh would look like refresh-token reuse and revoke the session);
 * - only the requests [AccountRoutes] lists (method, path, token, body fields), checked before anything is opened;
 * - a fixed, minimal User-Agent: the server shows it in the account's session list, and the platform default would
 *   include the phone model and build.
 * It does not retry; [AccountApi] decides that with [RetryPolicy].
 */
internal class UrlConnectionTransport(
    private val endpoint: ServiceEndpoint,
    private val userAgent: String,
    private val timeouts: Timeouts = Timeouts(),
    private val maxResponseBytes: Int = 256 * 1024,
    private val postMode: PostMode = PostMode.FIXED_LENGTH,
) : HttpTransport {

    /**
     * How a POST body goes out (ADR-0013 "Requests").
     * - [FIXED_LENGTH], the app's mode: the length is declared and the body is written once, straight to the connection,
     *   so the HTTP stack keeps no copy to send again by itself. With a buffered body Android's stack may repeat the
     *   request after a connection failure, and the JDK's repeats a POST once when the connection closes before an
     *   answer (checked on JDK 21: the server received it twice; `sun.net.http.retryPost=false` stops it). A silent
     *   resend of a refresh presents a rotated-away token, which revokes the session. That Android's stack also keeps
     *   the body of a 401 in this mode (so `invalid_credentials` and `refresh_invalid` stay readable) is UNVERIFIED until
     *   a phone run: Android has its own HttpURLConnection, and the JDK's (below) does not.
     * - [BUFFERED], for this module's JVM tests only: in streaming mode the JDK drops the body of every 401 (checked: its
     *   error stream is null), which would hide the error codes the tests check. The test JVM sets
     *   `sun.net.http.retryPost=false` (account/build.gradle.kts), and a test shows a POST arrives once in either mode.
     */
    enum class PostMode { FIXED_LENGTH, BUFFERED }

    internal class Timeouts(
        val connectMillis: Int = 10_000,
        val readMillis: Int = 15_000,
        /** The whole exchange (connect, send, read) ends by this deadline at the latest. */
        val hardDeadlineMillis: Long = 30_000,
    ) {
        init {
            require(connectMillis > 0 && readMillis > 0 && hardDeadlineMillis > 0) { "timeouts must be bounded" }
        }
    }

    override fun execute(request: HttpRequest): HttpResponse {
        require(AccountRoutes.permits(request)) { "not an account API request" }
        val url = URL(endpoint.origin + request.path)
        val conn = url.openConnection() as HttpURLConnection
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeouts.hardDeadlineMillis)
        val phase = AtomicReference(Phase.EXCHANGE)
        // Up to the body, the watchdog abandons the exchange at the deadline and closes the connection. Once the body is
        // being read, the reading thread checks the deadline after every read instead (readBounded): the JDK's stack
        // answers a close in the middle of a keep-alive body by first reading the rest of it while holding the lock the
        // reading thread needs, which a server that drips bytes stretches out (seen in this module's tests).
        val watchdog = WATCHDOG.schedule({
            if (phase.compareAndSet(Phase.EXCHANGE, Phase.ABANDONED)) closeInBackground(conn, null)
        }, timeouts.hardDeadlineMillis, TimeUnit.MILLISECONDS)
        var stream: InputStream? = null
        var complete = false
        try {
            conn.instanceFollowRedirects = false
            conn.useCaches = false
            conn.connectTimeout = timeouts.connectMillis
            conn.readTimeout = timeouts.readMillis
            conn.requestMethod = request.method.name
            conn.setRequestProperty("Accept", "application/json")
            conn.setRequestProperty("User-Agent", userAgent)
            conn.setRequestProperty("Connection", "close")
            request.bearer?.let { conn.setRequestProperty("Authorization", "Bearer $it") }
            val post = request.method == HttpMethod.POST
            val body = request.jsonBody?.toByteArray(Charsets.UTF_8)
            if (post) {
                // A POST the contract gives no body goes out with Content-Length: 0 and no Content-Type.
                conn.doOutput = true
                if (postMode == PostMode.FIXED_LENGTH) conn.setFixedLengthStreamingMode(body?.size ?: 0)
                if (body != null) conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
            try {
                conn.connect() // name lookup, TCP and TLS: nothing of the request has left yet
            } catch (e: IOException) {
                throw classify(e, sent = false, phase.get() == Phase.ABANDONED)
            }
            try {
                if (post) conn.outputStream.use { out -> if (body != null) out.write(body) }
                val status = conn.responseCode
                stream = if (status >= 400) conn.errorStream else conn.inputStream
                if (!phase.compareAndSet(Phase.EXCHANGE, Phase.BODY)) {
                    throw TransportException(TransportException.Kind.TIMEOUT, sent = true) // the watchdog came first
                }
                val text = stream?.let { readBounded(it, deadline) } ?: ""
                val response = HttpResponse(status, text, conn.contentType, parseRetryAfter(conn.getHeaderField("Retry-After")))
                complete = true
                return response
            } catch (e: TransportException) {
                throw e
            } catch (e: IOException) {
                throw classify(e, sent = true, phase.get() == Phase.ABANDONED)
            }
        } finally {
            watchdog.cancel(false)
            if (complete) {
                closeQuietly(stream) // read to its end: nothing left to wait for
                conn.disconnect()
            } else if (phase.getAndSet(Phase.ABANDONED) != Phase.ABANDONED) {
                closeInBackground(conn, stream) // never make the caller wait for a close (see the watchdog)
            }
        }
    }

    /** Where an exchange is: the watchdog may abandon it only before its body is being read. */
    private enum class Phase { EXCHANGE, BODY, ABANDONED }

    /**
     * Reads the body, at most [maxResponseBytes]. The hard deadline is checked here after every read, by the reading
     * thread itself (the watchdog leaves a body that is being read alone, see [execute]); each read is bounded by the read
     * timeout, so a body that arrives a byte at a time ends at most one read timeout after the deadline.
     */
    private fun readBounded(input: InputStream, deadline: Long): String {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = input.read(buf)
            if (System.nanoTime() - deadline >= 0) throw TransportException(TransportException.Kind.TIMEOUT, sent = true)
            if (n < 0) break
            if (out.size() + n > maxResponseBytes) {
                throw TransportException(TransportException.Kind.RESPONSE_TOO_LARGE, sent = true)
            }
            out.write(buf, 0, n)
        }
        return out.toString(Charsets.UTF_8.name())
    }

    private fun classify(e: IOException, sent: Boolean, watchdogFired: Boolean): TransportException = when {
        e is TransportException -> e
        watchdogFired || e is SocketTimeoutException -> TransportException(TransportException.Kind.TIMEOUT, sent, e)
        e is SSLException -> TransportException(TransportException.Kind.TLS, sent, e)
        else -> TransportException(TransportException.Kind.NETWORK, sent, e)
    }

    companion object {
        /** One daemon thread marks exchanges that outlive their hard deadline; it never waits on a connection itself. */
        private val WATCHDOG: ScheduledExecutorService = ScheduledThreadPoolExecutor(1) { r ->
            Thread(r, "account-http-deadline").apply { isDaemon = true }
        }.apply { removeOnCancelPolicy = true }

        private fun closeQuietly(stream: InputStream?) {
            try {
                stream?.close()
            } catch (e: IOException) {
                // the answer is already complete
            }
        }

        /** Closes an abandoned exchange on its own short-lived thread: a close can wait on the connection's lock. */
        private fun closeInBackground(conn: HttpURLConnection, stream: InputStream?) {
            Thread({
                closeQuietly(stream)
                conn.disconnect()
            }, "account-http-close").apply { isDaemon = true }.start()
        }

        internal fun parseRetryAfter(value: String?): Long? {
            val n = value?.trim()?.toLongOrNull() ?: return null
            return n.coerceIn(0, 3600)
        }
    }
}
