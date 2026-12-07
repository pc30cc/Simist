package com.example.simcompanion.account

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.longOrNull
import kotlinx.serialization.json.put

/**
 * The customer API (the `/v1/customer/` routes and `GET /v1/public/legal`) as WS-ADMIN defines it (services/api/openapi/openapi.yaml
 * and internal/server/openapi_customer.go at origin/claude/admin-panel c7a1fe3; ADR-0012 §9). Stateless: tokens are
 * handled by [AccountSession]. Every body holds exactly the fields the contract names (the server refuses unknown fields
 * with 422), and the routes without a body send none; nothing else is ever sent: no phone, SIM, contact, message, call,
 * pairing or link data. [AccountRoutes] checks each request again in the transport. Internal to this module.
 */
internal class AccountApi(
    private val transport: HttpTransport,
    private val retry: RetryPolicy = RetryPolicy(),
    private val clock: AccountClock = AccountClock.SYSTEM,
    private val sleeper: Sleeper = Sleeper.SYSTEM,
    private val log: AccountLogger = AccountLogger.NONE,
) {
    fun legal(): Outcome<LegalVersions> =
        call(AccountOp.LEGAL, HttpRequest(HttpMethod.GET, "/v1/public/legal")) { o ->
            LegalVersions(o.str("terms_version"), o.str("privacy_version"), o.optInt("deletion_grace_days"))
        }

    /** The answer is the same whether or not the address has an account (the server's choice); 202 means "accepted". */
    fun signup(
        email: String,
        password: String,
        locale: String,
        legal: LegalVersions,
        referralCode: String? = null,
    ): Outcome<Unit> {
        val body = buildJsonObject {
            put("email", email.trim())
            put("password", password)
            put("locale", if (locale == "fa") "fa" else "en")
            put("accept_terms_version", legal.termsVersion)
            put("accept_privacy_version", legal.privacyVersion)
            referralCode?.trim()?.takeIf { it.isNotEmpty() }?.let { put("referral_code", it) }
            put("client", "app")
        }
        return call(AccountOp.SIGNUP, post("/v1/customer/signup", body), expect = 202) { }
    }

    fun verify(token: String): Outcome<VerifyResult> =
        call(AccountOp.VERIFY, post("/v1/customer/verify", buildJsonObject { put("token", token) })) { o ->
            when (o.str("result")) {
                "verified" -> VerifyResult.VERIFIED
                "email_changed" -> VerifyResult.EMAIL_CHANGED
                else -> throw ContractException()
            }
        }

    fun resendVerification(email: String): Outcome<Unit> =
        call(AccountOp.VERIFY_RESEND, post("/v1/customer/verify/resend", emailOnly(email)), expect = 202) { }

    fun login(email: String, password: String, installationId: String): Outcome<LoginResult> {
        val body = buildJsonObject {
            put("email", email.trim())
            put("password", password)
            put("client", "app")
            put("installation_id", installationId)
        }
        return call(AccountOp.LOGIN, post("/v1/customer/login", body)) { o ->
            LoginResult(tokens(o.obj("tokens")), account(o.obj("account")))
        }
    }

    fun refresh(refreshToken: String, installationId: String): Outcome<Tokens> {
        val body = buildJsonObject {
            put("refresh_token", refreshToken)
            put("installation_id", installationId)
        }
        return call(AccountOp.REFRESH, post("/v1/customer/token/refresh", body)) { o -> tokens(o.obj("tokens")) }
    }

    fun startPasswordReset(email: String): Outcome<Unit> =
        call(AccountOp.RESET_START, post("/v1/customer/password/reset", emailOnly(email)), expect = 202) { }

    fun finishPasswordReset(token: String, newPassword: String): Outcome<Unit> {
        val body = buildJsonObject {
            put("token", token)
            put("password", newPassword)
        }
        return call(AccountOp.RESET_FINISH, post("/v1/customer/password/reset/finish", body)) { }
    }

    fun me(access: String): Outcome<AccountOverview> =
        call(AccountOp.ME, HttpRequest(HttpMethod.GET, "/v1/customer/me", bearer = access)) { o ->
            AccountOverview(
                account = account(o.obj("account")),
                entitled = o.bool("entitled"),
                sessions = (o["sessions"] as? JsonArray ?: throw ContractException()).map { s ->
                    val so = s as? JsonObject ?: throw ContractException()
                    SessionInfo(
                        id = so.str("id"),
                        kind = so.str("kind"),
                        current = so.bool("current"),
                        createdAt = so.str("created_at"),
                        lastSeenAt = so.str("last_seen_at"),
                        userAgent = so.optStr("user_agent") ?: "",
                    )
                },
            )
        }

    fun logout(access: String): Outcome<Unit> =
        call(AccountOp.LOGOUT, post("/v1/customer/logout", null, access), expect = 204) { }

    fun logoutAll(access: String): Outcome<Unit> =
        call(AccountOp.LOGOUT_ALL, post("/v1/customer/logout-all", null, access), expect = 204) { }

    fun revokeSession(access: String, sessionId: String): Outcome<Unit> {
        if (!UUID_SHAPE.matches(sessionId)) return Outcome.Failed(AccountError.Invalid("id"))
        return call(AccountOp.SESSION_REVOKE, post("/v1/customer/sessions/$sessionId/revoke", null, access), expect = 204) { }
    }

    /** Asks for deletion after the grace period; returns `deletion_due_at`. The server ends the account's other sessions. */
    fun requestDeletion(access: String, password: String): Outcome<String> =
        call(AccountOp.DELETION, post("/v1/customer/deletion", buildJsonObject { put("password", password) }, access)) { o ->
            o.str("deletion_due_at")
        }

    fun cancelDeletion(access: String): Outcome<Unit> =
        call(AccountOp.DELETION_CANCEL, post("/v1/customer/deletion/cancel", null, access), expect = 204) { }

    // ---- plumbing ----

    private class ContractException : RuntimeException("response does not follow the contract")

    private fun emailOnly(email: String) = buildJsonObject { put("email", email.trim()) }

    /** A POST; [body] null where the contract defines no request body (sent with Content-Length: 0). */
    private fun post(path: String, body: JsonObject?, bearer: String? = null) =
        HttpRequest(HttpMethod.POST, path, body?.toString(), bearer)

    /**
     * Sends [request] with bounded retries, then maps the answer. [expect] is the success status the contract names
     * (200 unless given); a 204 has no body and [parse] is not called with one.
     */
    private fun <T> call(op: AccountOp, request: HttpRequest, expect: Int = 200, parse: (JsonObject) -> T): Outcome<T> {
        val started = clock.elapsedMillis()
        var attempt = 1
        while (true) {
            val response = try {
                transport.execute(request)
            } catch (e: TransportException) {
                log.log(AccountLogLine(AccountEvent.REQUEST, op, attempt = attempt, failure = e.kind))
                if (canRetry(attempt, started) && retry.mayRetry(request, e)) {
                    attempt = nextAttempt(op, attempt, e.kind)
                    continue
                }
                return Outcome.Failed(AccountError.Network(e.kind, e.sent))
            }
            log.log(AccountLogLine(AccountEvent.REQUEST, op, status = response.status, attempt = attempt))
            if (response.status != expect && canRetry(attempt, started) && retry.mayRetry(request, response.status)) {
                attempt = nextAttempt(op, attempt, null)
                continue
            }
            return map(response, expect, parse)
        }
    }

    private fun canRetry(attempt: Int, started: Long): Boolean =
        attempt < retry.maxAttempts && clock.elapsedMillis() - started < retry.budgetMillis

    private fun nextAttempt(op: AccountOp, attempt: Int, kind: TransportException.Kind?): Int {
        val next = attempt + 1
        log.log(AccountLogLine(AccountEvent.RETRY, op, attempt = next, failure = kind))
        sleeper.sleep(retry.backoffBefore(next))
        return next
    }

    private fun <T> map(response: HttpResponse, expect: Int, parse: (JsonObject) -> T): Outcome<T> {
        val status = response.status
        if (status == expect) {
            if (status == 204) return Outcome.Ok(parse(EMPTY))
            val obj = jsonObject(response) ?: return Outcome.Failed(AccountError.Server(status))
            return try {
                Outcome.Ok(parse(obj))
            } catch (e: ContractException) {
                Outcome.Failed(AccountError.Server(status))
            } catch (e: IllegalArgumentException) {
                Outcome.Failed(AccountError.Server(status))
            }
        }
        if (status in 200..399) return Outcome.Failed(AccountError.Server(status)) // other 2xx, or a redirect
        if (status >= 500) return Outcome.Failed(AccountError.Server(status))
        val err = jsonObject(response)?.get("error") as? JsonObject
        val code = err?.optStr("code")
        val field = err?.optStr("field")
        return Outcome.Failed(
            when {
                status == 429 || code == "rate_limited" -> AccountError.RateLimited(response.retryAfterSeconds)
                code == "invalid_credentials" -> AccountError.WrongCredentialsOrLocked
                code == "email_unverified" -> AccountError.EmailNotVerified
                code == "refresh_invalid" -> AccountError.SessionEnded
                code == "unauthenticated" || (status == 401 && code == null) -> AccountError.Unauthenticated
                code == "validation_failed" -> AccountError.Invalid(field)
                code == "token_invalid" -> AccountError.LinkInvalid
                code == "conflict" -> AccountError.Conflict
                else -> AccountError.Refused(status, code?.take(40))
            },
        )
    }

    /** The body as a JSON object, only when the answer says it is JSON (a captive portal's HTML page is not). */
    private fun jsonObject(response: HttpResponse): JsonObject? {
        val type = response.contentType?.lowercase() ?: return null
        if (!type.startsWith("application/json")) return null
        return try {
            Json.parseToJsonElement(response.body) as? JsonObject
        } catch (e: SerializationException) {
            null
        } catch (e: IllegalArgumentException) {
            null
        }
    }

    private fun tokens(o: JsonObject): Tokens {
        if (o.optStr("token_type") != "Bearer") throw ContractException()
        val access = o.str("access_token")
        val refresh = o.str("refresh_token")
        if (access.length !in 20..512 || refresh.length !in 20..512) throw ContractException()
        val expiresIn = (o["access_expires_in"] as? JsonPrimitive)?.longOrNull ?: throw ContractException()
        if (expiresIn !in 1..86_400) throw ContractException()
        return Tokens(access, expiresIn, refresh, o.str("refresh_expires_at"))
    }

    private fun account(o: JsonObject) = AccountInfo(
        id = o.str("id"),
        email = o.str("email"),
        locale = o.str("locale"),
        status = o.str("status"),
        emailVerified = o.bool("email_verified"),
        deletionDueAt = o.optStr("deletion_due_at"),
        createdAt = o.str("created_at"),
    )

    private fun JsonObject.obj(key: String): JsonObject = this[key] as? JsonObject ?: throw ContractException()
    private fun JsonObject.str(key: String): String = optStr(key) ?: throw ContractException()
    private fun JsonObject.bool(key: String): Boolean =
        (this[key] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull ?: throw ContractException()
    private fun JsonObject.optInt(key: String): Int? = (this[key] as? JsonPrimitive)?.intOrNull

    companion object {
        private val EMPTY = JsonObject(emptyMap())
        private val UUID_SHAPE = Regex("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")

        private fun JsonObject.optStr(key: String): String? {
            val e: JsonElement = this[key] ?: return null
            if (e is JsonNull) return null
            return (e as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull
        }
    }
}
