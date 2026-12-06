package com.example.simcompanion.account

/**
 * The phone's app sign-in (ADR-0013 "Tokens"): the access token in memory only, the refresh token sealed in [store],
 * rotated on every refresh. All state changes and every refresh run under one lock, so:
 * - concurrent callers that find the access token missing, expiring or refused cause a single refresh request; the
 *   others wait and use its result ([accessToken], `stale`);
 * - a sign-out can never be undone by a refresh that was in flight.
 * The lock is held during a refresh or sign-out request; both are bounded ([RetryPolicy], [UrlConnectionTransport]).
 *
 * The local link, SMS and calls never call into this class: signing in or out gates nothing yet (ADR-0013).
 */
class AccountSession(
    private val api: AccountApi,
    private val store: SessionStore,
    private val installation: InstallationIdSource,
    private val clock: AccountClock = AccountClock.SYSTEM,
    private val log: AccountLogger = AccountLogger.NONE,
    /** Refresh this long before the access token expires, so a request does not start with a token about to lapse. */
    private val refreshMarginMillis: Long = 60_000,
) {
    enum class SignedOutReason {
        /** Nobody signed in on this phone (or the app was just installed). */
        NONE,
        /** The person signed out on this phone. */
        USER,
        /** The person signed out of every session. */
        EVERYWHERE,
        /** The server ended the session (refresh refused, or a fresh access token refused). */
        SESSION_ENDED,
    }

    sealed interface State {
        data object SignedIn : State
        data class SignedOut(val reason: SignedOutReason) : State
    }

    private class Access(val token: String, val expiresAtElapsed: Long) {
        override fun toString(): String = "Access(redacted)"
    }

    private val lock = Any()
    private var access: Access? = null
    private var stored: Boolean? = null // null until the store was read once
    private var reason = SignedOutReason.NONE

    /** Called on every change of [state], under the session's lock: post elsewhere, do not block or call back. */
    @Volatile
    var onStateChanged: ((State) -> Unit)? = null

    fun state(): State = synchronized(lock) {
        if (access != null || hasStoredSession()) State.SignedIn else State.SignedOut(reason)
    }

    /** `client=app` sign-in. On success the refresh token is sealed first, then the access token is kept in memory. */
    fun signIn(email: String, password: String): Outcome<AccountInfo> = synchronized(lock) {
        when (val r = api.login(email, password, installation.get())) {
            is Outcome.Ok -> {
                adopt(r.value.tokens)
                log.log(AccountLogLine(AccountEvent.LOGIN_OK, AccountOp.LOGIN))
                notifyState()
                Outcome.Ok(r.value.account)
            }
            is Outcome.Failed -> {
                log.log(AccountLogLine(AccountEvent.LOGIN_REFUSED, AccountOp.LOGIN))
                r
            }
        }
    }

    /**
     * Runs [call] with a valid access token. A 401 `unauthenticated` leads to one refresh (shared with any concurrent
     * caller) and one retry; a second 401 ends the session on the phone ([AccountError.SessionEnded]).
     */
    fun <T> authorized(call: (accessToken: String) -> Outcome<T>): Outcome<T> {
        val first = when (val a = accessToken(stale = null)) {
            is Outcome.Ok -> a.value
            is Outcome.Failed -> return a
        }
        val r = call(first)
        if (!(r is Outcome.Failed && r.error == AccountError.Unauthenticated)) return r
        val second = when (val a = accessToken(stale = first)) {
            is Outcome.Ok -> a.value
            is Outcome.Failed -> return a
        }
        val r2 = call(second)
        if (r2 is Outcome.Failed && r2.error == AccountError.Unauthenticated) {
            synchronized(lock) { end(SignedOutReason.SESSION_ENDED) }
            return Outcome.Failed(AccountError.SessionEnded)
        }
        return r2
    }

    fun overview(): Outcome<AccountOverview> = authorized { api.me(it) }

    fun revokeSession(sessionId: String): Outcome<Unit> = authorized { api.revokeSession(it, sessionId) }

    fun requestDeletion(password: String): Outcome<String> = authorized { api.requestDeletion(it, password) }

    fun cancelDeletion(): Outcome<Unit> = authorized { api.cancelDeletion(it) }

    /**
     * Signs out of every session of the account. Only after the server confirmed it are the phone's tokens deleted; when
     * the request fails the phone stays signed in and the screen says so (the person can try again).
     */
    fun signOutEverywhere(): Outcome<Unit> {
        val r = authorized { api.logoutAll(it) }
        if (r is Outcome.Ok) {
            synchronized(lock) { end(SignedOutReason.EVERYWHERE) }
            log.log(AccountLogLine(AccountEvent.SIGNED_OUT_EVERYWHERE, AccountOp.LOGOUT_ALL))
        }
        return r
    }

    /**
     * Signs out on this phone: the tokens are deleted first, whatever the network does; then the session is ended on
     * the server with the tokens just removed (a refresh first if the access token has lapsed). [SignOutResult] says
     * whether the server confirmed it; if not, the server's session can no longer be used from this phone and ends at
     * its expiry or with "sign out everywhere" from another device.
     */
    fun signOut(): SignOutResult = synchronized(lock) {
        val had = if (hasStoredSession()) store.load() else null
        val cur = access?.takeIf { clock.elapsedMillis() < it.expiresAtElapsed - refreshMarginMillis }
        end(SignedOutReason.USER)
        if (had == null && cur == null) return SignOutResult(serverConfirmed = false)
        var token = cur?.token
        if (token == null && had != null) {
            token = (api.refresh(had.refreshToken, installation.get()) as? Outcome.Ok)?.value?.accessToken
        }
        val confirmed = token != null && api.logout(token) is Outcome.Ok
        log.log(
            AccountLogLine(
                if (confirmed) AccountEvent.SIGN_OUT_SERVER_CONFIRMED else AccountEvent.SIGN_OUT_SERVER_UNCONFIRMED,
                AccountOp.LOGOUT,
            ),
        )
        SignOutResult(confirmed)
    }

    /**
     * A valid access token: the one in memory unless it is missing, within [refreshMarginMillis] of expiry, or equal to
     * [stale] (refused by the server); otherwise one refresh. A caller that waited while another refreshed gets the new
     * token without a request of its own. A refused refresh ends the session; a network or server failure keeps the
     * tokens (the next attempt may work) and reports the failure.
     */
    private fun accessToken(stale: String?): Outcome<String> = synchronized(lock) {
        val cur = access
        if (cur != null && cur.token != stale && clock.elapsedMillis() < cur.expiresAtElapsed - refreshMarginMillis) {
            return Outcome.Ok(cur.token)
        }
        val saved = if (hasStoredSession()) store.load() else null
        if (saved == null) {
            access = null
            stored = false
            return Outcome.Failed(AccountError.NotSignedIn)
        }
        when (val r = api.refresh(saved.refreshToken, installation.get())) {
            is Outcome.Ok -> {
                adopt(r.value)
                log.log(AccountLogLine(AccountEvent.REFRESH_OK, AccountOp.REFRESH))
                Outcome.Ok(r.value.accessToken)
            }
            is Outcome.Failed -> when (r.error) {
                AccountError.SessionEnded, AccountError.Unauthenticated, is AccountError.Invalid, is AccountError.Refused -> {
                    log.log(AccountLogLine(AccountEvent.REFRESH_REJECTED, AccountOp.REFRESH))
                    end(SignedOutReason.SESSION_ENDED)
                    Outcome.Failed(AccountError.SessionEnded)
                }
                else -> {
                    log.log(AccountLogLine(AccountEvent.REFRESH_FAILED, AccountOp.REFRESH))
                    r
                }
            }
        }
    }

    /** Seals the new refresh token before the access token is used: the rotated-away token is never needed again. */
    private fun adopt(tokens: Tokens) {
        store.save(StoredSession(tokens.refreshToken, tokens.refreshExpiresAt))
        stored = true
        access = Access(tokens.accessToken, clock.elapsedMillis() + tokens.accessExpiresInSeconds * 1000)
    }

    private fun end(why: SignedOutReason) {
        access = null
        store.clear()
        stored = false
        reason = why
        if (why == SignedOutReason.SESSION_ENDED) log.log(AccountLogLine(AccountEvent.SESSION_ENDED))
        if (why == SignedOutReason.USER) log.log(AccountLogLine(AccountEvent.SIGNED_OUT))
        notifyState()
    }

    private fun hasStoredSession(): Boolean {
        val known = stored
        if (known != null) return known
        val present = store.load() != null
        stored = present
        if (present) log.log(AccountLogLine(AccountEvent.SESSION_RESTORED))
        return present
    }

    private fun notifyState() {
        onStateChanged?.invoke(if (access != null || stored == true) State.SignedIn else State.SignedOut(reason))
    }
}
