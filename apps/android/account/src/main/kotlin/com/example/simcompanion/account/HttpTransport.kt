package com.example.simcompanion.account

import java.io.IOException

enum class HttpMethod { GET, POST }

/**
 * One request to the account API. The body (it can hold a password) and the bearer token are never printed: see
 * [toString]. [path] is a fixed API path built by [AccountApi], never user text.
 */
class HttpRequest(
    val method: HttpMethod,
    val path: String,
    val jsonBody: String? = null,
    val bearer: String? = null,
) {
    /** GET is the only method retried after the request may have reached the server (ADR-0013 "Requests"). */
    val idempotent: Boolean get() = method == HttpMethod.GET

    override fun toString(): String =
        "HttpRequest($method $path, body=${if (jsonBody == null) "none" else "redacted"}, " +
            "bearer=${if (bearer == null) "none" else "redacted"})"
}

/** A response as received. [body] is bounded by the transport; never logged. */
class HttpResponse(
    val status: Int,
    val body: String,
    val contentType: String?,
    /** `Retry-After` in seconds when the server sent a number (429), clamped to 0..3600; null otherwise. */
    val retryAfterSeconds: Long?,
) {
    override fun toString(): String = "HttpResponse($status, ${body.length} chars)"
}

/**
 * A request that did not produce a response. [sent] is false only when the request certainly did not reach the server
 * (name lookup, connection or TLS handshake failed), so it may be repeated without risk; true when it may have arrived
 * (the failure came while writing or reading), so only an idempotent request may be repeated.
 */
class TransportException(val kind: Kind, val sent: Boolean, cause: Throwable? = null) :
    IOException("account transport failure: $kind (sent=$sent)", cause) {
    enum class Kind {
        /** Connect or read timeout, or the per-request hard deadline. */
        TIMEOUT,
        /** TLS handshake or certificate failure: never retried. */
        TLS,
        /** Name lookup, connection refused or reset, any other I/O failure. */
        NETWORK,
        /** The response was larger than the transport accepts. */
        RESPONSE_TOO_LARGE,
    }

    /** No cause text: exception messages can name hosts or addresses and are not needed to report the failure. */
    override fun toString(): String = "TransportException($kind, sent=$sent)"
}

/** Sends one request and returns its response, or throws [TransportException]. Implementations do not retry. */
fun interface HttpTransport {
    @Throws(TransportException::class)
    fun execute(request: HttpRequest): HttpResponse
}
