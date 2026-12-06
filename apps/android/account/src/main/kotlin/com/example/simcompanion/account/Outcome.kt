package com.example.simcompanion.account

/** The result of an account operation: a value, or an [AccountError] the screens can state honestly. */
sealed interface Outcome<out T> {
    data class Ok<out T>(val value: T) : Outcome<T>
    data class Failed(val error: AccountError) : Outcome<Nothing>
}

/**
 * What went wrong, by the server's error code (`{error:{code,message,field}}`, ADR-0012) or the transport. The server's
 * English `message` is not kept: the screens show their own translated text for each case.
 */
sealed interface AccountError {
    /**
     * 401 `invalid_credentials`. The server gives the same answer for a wrong email or password and for a temporarily
     * locked account (10 failures), on purpose; the screen says both.
     */
    data object WrongCredentialsOrLocked : AccountError

    /** 403 `email_unverified`: the password was right but the address is not confirmed yet. */
    data object EmailNotVerified : AccountError

    /** 429 `rate_limited`; [retryAfterSeconds] from `Retry-After` when sent. Never retried automatically. */
    data class RateLimited(val retryAfterSeconds: Long?) : AccountError

    /** A local wait before asking for another email (the server's 60 s cooldown, at most 5 an hour; ADR-0012 §9). */
    data class CoolingDown(val waitSeconds: Long) : AccountError

    /** 422 `validation_failed`; [field] as the server names it (`email`, `password`, `accept_terms_version`, ...). */
    data class Invalid(val field: String?) : AccountError

    /** 404 `token_invalid`: the emailed link is invalid, already used or expired. */
    data object LinkInvalid : AccountError

    /** 409 `conflict` (deletion already requested, none pending, address taken). */
    data object Conflict : AccountError

    /** The access token was refused (401 `unauthenticated`); [AccountSession] refreshes once and retries once. */
    data object Unauthenticated : AccountError

    /**
     * The server ended this phone's session: the refresh token was refused (401 `refresh_invalid`: expired, revoked by
     * sign-out everywhere, a password reset or deletion, or presented twice, which the server treats as a stolen copy),
     * or a fresh access token was refused too. The tokens are already deleted on the phone.
     */
    data object SessionEnded : AccountError

    /** No account is signed in on this phone. */
    data object NotSignedIn : AccountError

    /** No service address is configured for this build (the base URL is a build setting; none set yet). */
    data object NotConfigured : AccountError

    /** The request failed on the way; [sent] says whether it may have reached the server. */
    data class Network(val kind: TransportException.Kind, val sent: Boolean) : AccountError

    /** 5xx, a redirect, a non-JSON answer (a captive portal) or a body that does not follow the contract. */
    data class Server(val status: Int) : AccountError

    /** Another 4xx the account screens do not expect (for example 403 `forbidden`, 404 `not_found`). */
    data class Refused(val status: Int, val code: String?) : AccountError
}
