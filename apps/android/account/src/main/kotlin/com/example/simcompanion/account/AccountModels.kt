package com.example.simcompanion.account

/**
 * The tokens of an app sign-in (`client=app`): a 15-minute access token, kept in memory only, and a rotating refresh
 * token (60 days, 180 days absolute), kept sealed by the app. Never printed: see [toString].
 */
class Tokens(
    val accessToken: String,
    val accessExpiresInSeconds: Long,
    val refreshToken: String,
    /** RFC 3339 as the server sent it; shown, never used to decide anything (the server decides). */
    val refreshExpiresAt: String,
) {
    override fun toString(): String = "Tokens(access=redacted, expiresIn=${accessExpiresInSeconds}s, refresh=redacted)"
}

/** The customer's own account as `/v1/customer/me` and sign-in return it. [toString] masks the address. */
data class AccountInfo(
    val id: String,
    val email: String,
    val locale: String,
    /** ACTIVE, DELETION_REQUESTED or DELETED. */
    val status: String,
    val emailVerified: Boolean,
    val deletionDueAt: String?,
    val createdAt: String,
) {
    val deletionRequested: Boolean get() = status == "DELETION_REQUESTED"

    override fun toString(): String =
        "AccountInfo(status=$status, verified=$emailVerified, deletionDue=${deletionDueAt != null}, email=redacted)"
}

/** One of the account's sessions (web or app) as `/me` lists them. */
data class SessionInfo(
    val id: String,
    /** `web` or `app`. */
    val kind: String,
    val current: Boolean,
    val createdAt: String,
    val lastSeenAt: String,
    /** What the session's client sent as User-Agent (this app sends only its name and version). */
    val userAgent: String,
)

/**
 * What the account screens read from `/v1/customer/me`. The response also carries entitlements, sanitized device-pair
 * facts and purchases; only whether a licence is active and the sessions are kept. Nothing about the phones' pairing is
 * read or sent by this app (ADR-0013 "No data leaves except account data").
 */
data class AccountOverview(
    val account: AccountInfo,
    val entitled: Boolean,
    val sessions: List<SessionInfo>,
)

/** `GET /v1/public/legal`: the versions a sign-up must accept. */
data class LegalVersions(val termsVersion: String, val privacyVersion: String, val deletionGraceDays: Int?)

/** `POST /v1/customer/verify`: `verified`, or `email_changed` when the link confirmed a new address. */
enum class VerifyResult { VERIFIED, EMAIL_CHANGED }

/** The server's two answers to a sign-in. */
class LoginResult(val tokens: Tokens, val account: AccountInfo) {
    override fun toString(): String = "LoginResult($tokens, $account)"
}

/** The result of signing out on this phone. The tokens are deleted on the phone in every case. */
data class SignOutResult(
    /** True when the server confirmed the session's end; false when it could not be reached or refused. */
    val serverConfirmed: Boolean,
)

/** Client-side checks before a request (the server checks again; these only give a quicker, translated message). */
object AccountInput {
    /** The server's password policy (ADR-0012 §9): 12 to 128 characters, counted as Unicode code points. */
    fun passwordAcceptable(password: String): Boolean = password.codePointCount(0, password.length) in 12..128

    /** A rough shape check; the server's own check decides. */
    fun emailPlausible(email: String): Boolean {
        val e = email.trim()
        val at = e.indexOf('@')
        return e.length in 3..254 && at > 0 && at == e.lastIndexOf('@') && at < e.length - 1 && e.none { it.isWhitespace() }
    }

    /**
     * The single-use token from an emailed link: the part after `#t=` in `https://<domain>/my/verify#t=…` or
     * `/my/reset#t=…`, or the token itself when the person pasted only that. Null when nothing usable was pasted.
     */
    fun tokenFromLink(pasted: String): String? {
        val text = pasted.trim()
        val raw = text.substringAfter("#t=", missingDelimiterValue = text).substringBefore('&').trim()
        return raw.takeIf { it.length in 20..256 && it.all { c -> c in 'A'..'Z' || c in 'a'..'z' || c in '0'..'9' || c == '-' || c == '_' } }
    }
}
