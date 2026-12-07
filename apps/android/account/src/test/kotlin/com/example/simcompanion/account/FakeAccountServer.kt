package com.example.simcompanion.account

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonArray
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import java.net.InetAddress
import java.net.InetSocketAddress
import java.security.SecureRandom
import java.util.Base64
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * A fake of the customer API (WS-ADMIN's contract at origin/claude/admin-panel c7a1fe3: openapi.yaml,
 * openapi_customer.go, customer.go), on 127.0.0.1 only, with synthetic accounts. It follows the server where the client
 * depends on it: unknown body fields are refused with 422; the same 401 for a wrong password and a locked account; 403
 * only after a right password; app sessions bound to a UUIDv4 installation id; both tokens rotate on refresh; a
 * rotated-away refresh token presented again revokes its session; 429 carries Retry-After. Hooks inject delays, slow
 * bodies, forced statuses, redirects and HTML answers. Every secret it issues is recorded in [issued].
 */
class FakeAccountServer : AutoCloseable {
    class Account(val id: String, val email: String, @Volatile var password: String, @Volatile var verified: Boolean) {
        @Volatile var locked = false
        @Volatile var status = "ACTIVE"
        @Volatile var deletionDueAt: String? = null
    }

    class Session(val id: String, val account: Account, val installationId: String) {
        @Volatile var access: String = ""
        @Volatile var refresh: String = ""
        @Volatile var accessValid = true
        @Volatile var revoked = false
    }

    private val server: HttpServer = HttpServer.create(InetSocketAddress(InetAddress.getByName("127.0.0.1"), 0), 0)
    private val random = SecureRandom()
    private val counts = ConcurrentHashMap<String, AtomicInteger>()
    private val refreshLock = Any()

    val accounts = ConcurrentHashMap<String, Account>()
    val sessions = CopyOnWriteArrayList<Session>()
    private val usedRefresh = ConcurrentHashMap<String, Session>()

    /** Every token this server issued (access, refresh, emailed-link tokens): none may ever appear in a log. */
    val issued = ConcurrentLinkedQueue<String>()
    /** Raw request bodies by "METHOD path", in arrival order. */
    val bodies = ConcurrentLinkedQueue<Pair<String, String>>()
    val userAgents = ConcurrentLinkedQueue<String>()
    val connectionHeaders = ConcurrentLinkedQueue<String>()
    /** "METHOD path" to the request's Content-Type and Content-Length headers (null when absent), in arrival order. */
    val requestMeta = ConcurrentLinkedQueue<Triple<String, String?, String?>>()
    /** The client's port of each request: a new port is a new connection. */
    val clientPorts = ConcurrentLinkedQueue<Int>()
    /** Runs at the start of every request with "METHOD path" (tests use it to move a fake clock mid-request). */
    @Volatile var onRequest: ((String) -> Unit)? = null

    // ---- hooks (keys are paths such as "/v1/customer/me") ----
    val delayMillis = ConcurrentHashMap<String, Long>()
    val dripMillisPerByte = ConcurrentHashMap<String, Long>()
    val forcedStatus = ConcurrentHashMap<String, ArrayDeque<Int>>()
    /** Statuses answered with no body and no Content-Type at all. */
    val bareStatus = ConcurrentHashMap<String, ArrayDeque<Int>>()
    /** Until removed: every request to the path is answered with this status and error code. */
    val forcedCode = ConcurrentHashMap<String, Pair<Int, String>>()
    val rateLimited = ConcurrentHashMap<String, Long>()
    val redirectTo = ConcurrentHashMap<String, String>()
    val htmlAnswer = ConcurrentHashMap<String, Boolean>()
    val hugeAnswer = ConcurrentHashMap<String, Boolean>()
    @Volatile var meAlwaysUnauthenticated = false
    @Volatile var refreshDelayMillis = 0L

    val legal = LegalVersions("2026-12-01", "2026-12-01", 14)
    val verifyTokens = ConcurrentHashMap<String, Account>()
    val resetTokens = ConcurrentHashMap<String, Account>()
    val emailsSent = AtomicInteger()

    val origin: String get() = "http://127.0.0.1:${server.address.port}"

    init {
        server.executor = Executors.newCachedThreadPool { r -> Thread(r, "fake-account-server").apply { isDaemon = true } }
        server.createContext("/") { ex -> handleSafely(ex) }
        server.start()
    }

    override fun close() = server.stop(0)

    fun count(method: String, path: String): Int = counts["$method $path"]?.get() ?: 0

    fun addAccount(email: String, password: String, verified: Boolean = true): Account =
        Account(UUID.randomUUID().toString(), email, password, verified).also { accounts[email.lowercase()] = it }

    /** As if 15 minutes passed on the server: every access token is refused, refresh tokens stay valid. */
    fun expireAllAccess() = sessions.forEach { it.accessValid = false }

    fun forceNext(path: String, vararg statuses: Int) {
        forcedStatus.getOrPut(path) { ArrayDeque() }.addAll(statuses.toList())
    }

    fun forceBare(path: String, vararg statuses: Int) {
        bareStatus.getOrPut(path) { ArrayDeque() }.addAll(statuses.toList())
    }

    fun newEmailToken(map: ConcurrentHashMap<String, Account>, account: Account): String =
        secret("").also { map[it] = account }

    private fun secret(prefix: String): String {
        val b = ByteArray(32).also { random.nextBytes(it) }
        return (prefix + Base64.getUrlEncoder().withoutPadding().encodeToString(b)).also { issued.add(it) }
    }

    private fun handleSafely(ex: HttpExchange) {
        try {
            handle(ex)
        } catch (e: Exception) {
            // The client may have given up (timeouts, hard deadline): nothing to answer.
        } finally {
            ex.close()
        }
    }

    private fun handle(ex: HttpExchange) {
        val method = ex.requestMethod
        val path = ex.requestURI.rawPath
        onRequest?.invoke("$method $path")
        counts.computeIfAbsent("$method $path") { AtomicInteger() }.incrementAndGet()
        ex.requestHeaders.getFirst("User-Agent")?.let { userAgents.add(it) }
        connectionHeaders.add(ex.requestHeaders.getFirst("Connection") ?: "")
        requestMeta.add(Triple("$method $path", ex.requestHeaders.getFirst("Content-Type"), ex.requestHeaders.getFirst("Content-Length")))
        clientPorts.add(ex.remoteAddress.port)
        val body = ex.requestBody.readBytes().toString(Charsets.UTF_8)
        bodies.add("$method $path" to body)
        // As Go's net/http answers a request that says `Connection: close`: the answer says so too, and the connection
        // ends. (This server does not echo it by itself; the JDK client then keeps the closed connection for reuse.)
        if (ex.requestHeaders.getFirst("Connection").equals("close", ignoreCase = true)) {
            ex.responseHeaders.set("Connection", "close")
        }

        delayMillis[path]?.let { Thread.sleep(it) }
        redirectTo[path]?.let {
            ex.responseHeaders.add("Location", it + path)
            ex.sendResponseHeaders(302, -1)
            return
        }
        if (htmlAnswer[path] == true) return send(ex, 200, "<html><body>Sign in to the Wi-Fi</body></html>", "text/html")
        if (hugeAnswer[path] == true) return send(ex, 200, "{\"x\":\"" + "a".repeat(300 * 1024) + "\"}")
        dripMillisPerByte[path]?.let { return drip(ex, it) }
        rateLimited[path]?.let {
            ex.responseHeaders.add("Retry-After", it.toString())
            return error(ex, 429, "rate_limited")
        }
        forcedCode[path]?.let { (s, c) -> return error(ex, s, c) }
        bareStatus[path]?.let { q ->
            val s = synchronized(q) { q.removeFirstOrNull() }
            if (s != null) return send(ex, s, null)
        }
        forcedStatus[path]?.let { q ->
            val s = synchronized(q) { q.removeFirstOrNull() }
            if (s != null) return if (s >= 500) send(ex, s, "{\"error\":{\"code\":\"internal\",\"message\":\"x\"}}") else error(ex, s, "forced")
        }

        val json: JsonObject? = if (method == "POST" && body.isNotEmpty()) {
            try {
                Json.parseToJsonElement(body) as? JsonObject
            } catch (e: Exception) {
                null
            } ?: return error(ex, 422, "validation_failed")
        } else null

        when ("$method $path") {
            "GET /v1/public/legal" -> send(
                ex, 200,
                buildJsonObject {
                    put("terms_version", legal.termsVersion); put("privacy_version", legal.privacyVersion)
                    put("deletion_grace_days", 14); put("attribution_window_days", 30)
                }.toString(),
            )
            "POST /v1/customer/signup" -> signup(ex, strict(ex, json, SIGNUP_FIELDS) ?: return)
            "POST /v1/customer/verify" -> {
                val o = strict(ex, json, setOf("token")) ?: return
                val acct = verifyTokens.remove(o.s("token")) ?: return error(ex, 404, "token_invalid")
                acct.verified = true
                send(ex, 200, "{\"result\":\"verified\"}")
            }
            "POST /v1/customer/verify/resend", "POST /v1/customer/password/reset" -> {
                strict(ex, json, setOf("email")) ?: return
                emailsSent.incrementAndGet()
                send(ex, 202, "{\"result\":\"accepted\"}")
            }
            "POST /v1/customer/password/reset/finish" -> {
                val o = strict(ex, json, setOf("token", "password")) ?: return
                val pw = o.s("password") ?: ""
                if (pw.codePointCount(0, pw.length) !in 12..128) return error(ex, 422, "validation_failed", "password")
                val acct = resetTokens.remove(o.s("token")) ?: return error(ex, 404, "token_invalid")
                acct.password = pw
                sessions.filter { it.account === acct }.forEach { it.revoked = true }
                send(ex, 200, "{\"result\":\"password_set\"}")
            }
            "POST /v1/customer/login" -> login(ex, strict(ex, json, setOf("email", "password", "client", "installation_id")) ?: return)
            "POST /v1/customer/token/refresh" -> refresh(ex, strict(ex, json, setOf("refresh_token", "installation_id")) ?: return)
            "GET /v1/customer/me" -> {
                val s = bearer(ex) ?: return
                if (meAlwaysUnauthenticated) return error(ex, 401, "unauthenticated")
                send(ex, 200, me(s))
            }
            "POST /v1/customer/logout" -> bearer(ex)?.let { it.revoked = true; send(ex, 204, null) }
            "POST /v1/customer/logout-all" -> bearer(ex)?.let { s ->
                sessions.filter { it.account === s.account }.forEach { it.revoked = true }
                send(ex, 204, null)
            }
            "POST /v1/customer/deletion" -> {
                val s = bearer(ex) ?: return
                val o = strict(ex, json, setOf("password")) ?: return
                if (o.s("password") != s.account.password) return error(ex, 401, "invalid_credentials")
                if (s.account.status != "ACTIVE") return error(ex, 409, "conflict")
                s.account.status = "DELETION_REQUESTED"
                s.account.deletionDueAt = "2026-12-20T00:00:00Z"
                sessions.filter { it.account === s.account && it !== s }.forEach { it.revoked = true }
                send(ex, 200, "{\"deletion_due_at\":\"2026-12-20T00:00:00Z\"}")
            }
            "POST /v1/customer/deletion/cancel" -> {
                val s = bearer(ex) ?: return
                if (s.account.status != "DELETION_REQUESTED") return error(ex, 409, "conflict")
                s.account.status = "ACTIVE"
                s.account.deletionDueAt = null
                send(ex, 204, null)
            }
            else -> {
                if (method == "POST" && path.startsWith("/v1/customer/sessions/") && path.endsWith("/revoke")) {
                    val s = bearer(ex) ?: return
                    val id = path.removePrefix("/v1/customer/sessions/").removeSuffix("/revoke")
                    val target = sessions.firstOrNull { it.id == id && it.account === s.account && !it.revoked }
                        ?: return error(ex, 404, "not_found")
                    target.revoked = true
                    send(ex, 204, null)
                } else error(ex, 404, "not_found")
            }
        }
    }

    private fun signup(ex: HttpExchange, o: JsonObject) {
        val email = o.s("email")?.trim()?.lowercase() ?: return error(ex, 422, "validation_failed", "email")
        val pw = o.s("password") ?: ""
        if (pw.codePointCount(0, pw.length) !in 12..128) return error(ex, 422, "validation_failed", "password")
        if (o.s("accept_terms_version") != legal.termsVersion || o.s("accept_privacy_version") != legal.privacyVersion) {
            return error(ex, 422, "validation_failed", "accept_terms_version")
        }
        if (o.s("client") != null && o.s("client") !in setOf("web", "app")) return error(ex, 422, "validation_failed", "client")
        if (!accounts.containsKey(email)) {
            val a = addAccount(email, pw, verified = false)
            newEmailToken(verifyTokens, a)
        }
        emailsSent.incrementAndGet()
        send(ex, 202, "{\"result\":\"accepted\"}")
    }

    private fun login(ex: HttpExchange, o: JsonObject) {
        if (o.s("client") != "app") return error(ex, 422, "validation_failed", "client")
        val inst = o.s("installation_id")?.lowercase() ?: ""
        if (!FileInstallationId.V4.matches(inst)) return error(ex, 422, "validation_failed", "installation_id")
        val acct = accounts[o.s("email")?.trim()?.lowercase() ?: ""]
        if (acct == null || acct.locked || acct.status == "DELETED" || acct.password != o.s("password")) {
            return error(ex, 401, "invalid_credentials")
        }
        if (!acct.verified) return error(ex, 403, "email_unverified")
        val s = Session(UUID.randomUUID().toString(), acct, inst)
        s.access = secret("at_")
        s.refresh = secret("rt_")
        sessions.add(s)
        send(ex, 200, buildJsonObject { put("tokens", tokens(s)); put("account", account(acct)) }.toString())
    }

    private fun refresh(ex: HttpExchange, o: JsonObject) {
        if (refreshDelayMillis > 0) Thread.sleep(refreshDelayMillis)
        val presented = o.s("refresh_token") ?: ""
        val out = synchronized(refreshLock) {
            val s = sessions.firstOrNull { it.refresh == presented && !it.revoked }
            if (s == null) {
                usedRefresh[presented]?.revoked = true // reuse of a rotated-away token: revoke its session
                return@synchronized null
            }
            if (!s.installationId.equals(o.s("installation_id"), ignoreCase = true)) return@synchronized null
            usedRefresh[presented] = s
            s.access = secret("at_")
            s.refresh = secret("rt_")
            s.accessValid = true
            s
        } ?: return error(ex, 401, "refresh_invalid")
        send(ex, 200, buildJsonObject { put("tokens", tokens(out)) }.toString())
    }

    private fun bearer(ex: HttpExchange): Session? {
        val h = ex.requestHeaders.getFirst("Authorization") ?: ""
        val tok = h.removePrefix("Bearer ")
        val s = sessions.firstOrNull { it.access == tok && h.startsWith("Bearer ") }
        if (s == null || s.revoked || !s.accessValid) {
            error(ex, 401, "unauthenticated")
            return null
        }
        return s
    }

    private fun me(s: Session): String = buildJsonObject {
        put("account", account(s.account))
        put("entitled", false)
        put("entitlements", buildJsonArray { })
        put("device_pairs", buildJsonArray { })
        put("purchases", buildJsonArray { })
        put("payment_provider_connected", false)
        put("sessions", buildJsonArray {
            sessions.filter { it.account === s.account && !it.revoked }.forEach { o ->
                add(buildJsonObject {
                    put("id", o.id); put("kind", "app"); put("current", o === s)
                    put("created_at", "2026-12-06T10:00:00Z"); put("last_seen_at", "2026-12-06T10:05:00Z")
                    put("user_agent", "SimCompanion-Gateway/test (Android)")
                })
            }
        })
    }.toString()

    private fun tokens(s: Session) = buildJsonObject {
        put("access_token", s.access); put("access_expires_in", 900); put("refresh_token", s.refresh)
        put("refresh_expires_at", "2027-02-04T10:00:00Z"); put("token_type", "Bearer")
    }

    private fun account(a: Account) = buildJsonObject {
        put("id", a.id); put("email", a.email); put("locale", "en"); put("status", a.status)
        put("email_verified", a.verified); put("deletion_due_at", a.deletionDueAt); put("created_at", "2026-12-06T09:00:00Z")
    }

    /** The server's strict decoding: an unknown field is a 422, as with Go's DisallowUnknownFields. */
    private fun strict(ex: HttpExchange, o: JsonObject?, allowed: Set<String>): JsonObject? {
        val obj = o ?: JsonObject(emptyMap())
        val unknown = obj.keys - allowed
        if (unknown.isNotEmpty()) {
            error(ex, 422, "validation_failed")
            return null
        }
        return obj
    }

    private fun JsonObject.s(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

    private fun error(ex: HttpExchange, status: Int, code: String, field: String? = null) {
        send(ex, status, buildJsonObject {
            put("error", buildJsonObject { put("code", code); put("message", "synthetic"); field?.let { put("field", it) } })
        }.toString())
    }

    private fun send(ex: HttpExchange, status: Int, body: String?, type: String = "application/json; charset=utf-8") {
        if (body == null) {
            ex.sendResponseHeaders(status, -1)
            return
        }
        val bytes = body.toByteArray(Charsets.UTF_8)
        ex.responseHeaders.add("Content-Type", type)
        ex.sendResponseHeaders(status, bytes.size.toLong())
        ex.responseBody.use { it.write(bytes) }
    }

    private fun drip(ex: HttpExchange, perByte: Long) {
        val bytes = "{\"terms_version\":\"x\",\"privacy_version\":\"y\"}".toByteArray()
        ex.responseHeaders.add("Content-Type", "application/json")
        ex.sendResponseHeaders(200, bytes.size.toLong())
        val out = ex.responseBody
        for (b in bytes) {
            out.write(b.toInt()); out.flush(); Thread.sleep(perByte)
        }
        out.close()
    }

    companion object {
        val SIGNUP_FIELDS = setOf(
            "email", "password", "locale", "accept_terms_version", "accept_privacy_version", "referral_code", "client",
        )
    }
}
