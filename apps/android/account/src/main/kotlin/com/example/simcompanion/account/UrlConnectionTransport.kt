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
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.SSLException

/**
 * The account API over the platform's HttpURLConnection (ADR-0013 "Transport", "Requests"). No new HTTP library: on
 * Android this is the system stack, which applies the app's network security config (cleartext off; system trust
 * anchors only), so a plain-HTTP origin is refused there unless the debug config allows its loopback host.
 *
 * Per request:
 * - bounded: a connect timeout, a read timeout per read, and a hard deadline for the whole exchange after which a
 *   watchdog closes the connection (a server that drips one byte at a time cannot hold a request open);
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
        val timedOut = AtomicBoolean(false)
        val watchdog = WATCHDOG.schedule({
            timedOut.set(true)
            conn.disconnect()
        }, timeouts.hardDeadlineMillis, TimeUnit.MILLISECONDS)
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
                throw classify(e, sent = false, timedOut.get())
            }
            try {
                if (body != null) conn.outputStream.use { it.write(body) }
                val status = conn.responseCode
                val stream: InputStream? = if (status >= 400) conn.errorStream else conn.inputStream
                val text = stream?.use { readBounded(it) } ?: ""
                if (timedOut.get()) throw TransportException(TransportException.Kind.TIMEOUT, sent = true)
                return HttpResponse(status, text, conn.contentType, parseRetryAfter(conn.getHeaderField("Retry-After")))
            } catch (e: TransportException) {
                throw e
            } catch (e: IOException) {
                throw classify(e, sent = true, timedOut.get())
            }
        } finally {
            watchdog.cancel(false)
            conn.disconnect()
        }
    }

    private fun readBounded(input: InputStream): String {
        val out = ByteArrayOutputStream()
        val buf = ByteArray(8192)
        while (true) {
            val n = input.read(buf)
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
        /** One daemon thread closes connections that outlive their hard deadline. */
        private val WATCHDOG: ScheduledExecutorService = ScheduledThreadPoolExecutor(1) { r ->
            Thread(r, "account-http-deadline").apply { isDaemon = true }
        }.apply { removeOnCancelPolicy = true }

        internal fun parseRetryAfter(value: String?): Long? {
            val n = value?.trim()?.toLongOrNull() ?: return null
            return n.coerceIn(0, 3600)
        }
    }
}
