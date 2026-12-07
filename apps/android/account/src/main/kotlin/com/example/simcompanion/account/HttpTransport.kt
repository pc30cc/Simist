package com.example.simcompanion.account

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.io.IOException

// The HTTP plumbing is internal to this module (ADR-0013 §1): code outside it gets an [AccountClient] from
// [AccountClient.create] and has no way to send a request of its own choosing, to a path or with a body of its own.

internal enum class HttpMethod { GET, POST }

/**
 * One request to the account API. The body (it can hold a password) and the bearer token are never printed: see
 * [toString]. [path] is a fixed API path built by [AccountApi], never user text; [AccountRoutes] checks the whole request.
 */
internal class HttpRequest(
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
internal class HttpResponse(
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
 * (the failure came while writing or reading), so only an idempotent request may be repeated. Public only so that
 * [AccountError.Network] can name its [Kind]; only this module creates one.
 */
class TransportException internal constructor(val kind: Kind, val sent: Boolean, cause: Throwable? = null) :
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
internal fun interface HttpTransport {
    @Throws(TransportException::class)
    fun execute(request: HttpRequest): HttpResponse
}

/**
 * Every request the account client may send, as WS-ADMIN's contract defines it (openapi.yaml at c7a1fe3): the method,
 * the exact path, whether the access token goes with it, and the JSON body's fields. [UrlConnectionTransport] refuses
 * anything else before it opens a connection: no other path, no field the contract does not name, no value that is not
 * a short string (so no nested object or list can carry other data), no body where the contract has none.
 */
internal object AccountRoutes {
    private class Route(val method: HttpMethod, val path: String, val bearer: Boolean, val fields: Set<String>?) {
        fun matches(m: HttpMethod, p: String): Boolean {
            if (m != method) return false
            val i = path.indexOf(ID)
            if (i < 0) return p == path
            val prefix = path.substring(0, i)
            val suffix = path.substring(i + ID.length)
            return p.length > prefix.length + suffix.length && p.startsWith(prefix) && p.endsWith(suffix) &&
                UUID_SHAPE.matches(p.substring(prefix.length, p.length - suffix.length))
        }
    }

    private const val ID = "{id}"
    /** Longer than any password (128 code points), token (512) or address the client sends. */
    const val MAX_FIELD_CHARS = 1_024
    private val UUID_SHAPE = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

    private val ROUTES = listOf(
        Route(HttpMethod.GET, "/v1/public/legal", bearer = false, fields = null),
        Route(
            HttpMethod.POST, "/v1/customer/signup", bearer = false,
            fields = setOf("email", "password", "locale", "accept_terms_version", "accept_privacy_version", "referral_code", "client"),
        ),
        Route(HttpMethod.POST, "/v1/customer/verify", bearer = false, fields = setOf("token")),
        Route(HttpMethod.POST, "/v1/customer/verify/resend", bearer = false, fields = setOf("email")),
        Route(HttpMethod.POST, "/v1/customer/login", bearer = false, fields = setOf("email", "password", "client", "installation_id")),
        Route(HttpMethod.POST, "/v1/customer/token/refresh", bearer = false, fields = setOf("refresh_token", "installation_id")),
        Route(HttpMethod.POST, "/v1/customer/password/reset", bearer = false, fields = setOf("email")),
        Route(HttpMethod.POST, "/v1/customer/password/reset/finish", bearer = false, fields = setOf("token", "password")),
        Route(HttpMethod.GET, "/v1/customer/me", bearer = true, fields = null),
        Route(HttpMethod.POST, "/v1/customer/logout", bearer = true, fields = null),
        Route(HttpMethod.POST, "/v1/customer/logout-all", bearer = true, fields = null),
        Route(HttpMethod.POST, "/v1/customer/sessions/$ID/revoke", bearer = true, fields = null),
        Route(HttpMethod.POST, "/v1/customer/deletion", bearer = true, fields = setOf("password")),
        Route(HttpMethod.POST, "/v1/customer/deletion/cancel", bearer = true, fields = null),
    )

    fun permits(request: HttpRequest): Boolean {
        val route = ROUTES.firstOrNull { it.matches(request.method, request.path) } ?: return false
        if ((request.bearer != null) != route.bearer) return false
        val body = request.jsonBody
        val fields = route.fields ?: return body == null
        if (body == null) return false
        val o = try {
            Json.parseToJsonElement(body) as? JsonObject
        } catch (e: SerializationException) {
            null
        } catch (e: IllegalArgumentException) {
            null
        } ?: return false
        return o.isNotEmpty() && fields.containsAll(o.keys) &&
            o.values.all { it is JsonPrimitive && it.isString && it.content.length <= MAX_FIELD_CHARS }
    }
}
