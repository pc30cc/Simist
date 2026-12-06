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
 * - `Connection: close`: every request gets its own connection, so the HTTP stack never resends a request on a stale
 *   pooled connection by itself (a silent resend of a refresh would look like refresh-token reuse);
 * - a fixed, minimal User-Agent: the server shows it in the account's session list, and the platform default would
 *   include the phone model and build.
 * It does not retry; [AccountApi] decides that with [RetryPolicy].
 */
class UrlConnectionTransport(
    private val endpoint: ServiceEndpoint,
    private val userAgent: String,
    private val timeouts: Timeouts = Timeouts(),
    private val maxResponseBytes: Int = 256 * 1024,
) : HttpTransport {

    class Timeouts(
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
        require(request.path.startsWith("/v1/") && !request.path.contains("..") && !request.path.contains("//")) {
            "not an account API path"
        }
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
            val body = request.jsonBody?.toByteArray(Charsets.UTF_8)
            if (body != null) {
                // Buffered, not streaming: the bodies are small, and in streaming mode the JDK's stack drops the body of a
                // 401 (it throws HttpRetryException), which would hide `invalid_credentials` behind a bare 401.
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
            try {
                conn.connect() // name lookup, TCP and TLS: nothing of the request has left yet
            } catch (e: IOException) {
                throw classify(e, sent = false, phase.get() == Phase.ABANDONED)
            }
            try {
                if (body != null) conn.outputStream.use { it.write(body) }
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
