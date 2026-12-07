package com.example.simcompanion.account

/**
 * The phone's app sign-in (ADR-0013 "Tokens"): the access token in memory only, the refresh token sealed in [store],
 * rotated on every refresh. All state changes and every refresh run under one lock, so:
 * - concurrent callers that find the access token missing, expiring or refused cause a single refresh request; the
 *   others wait and use its result ([grant], `stale`);
 * - a sign-out can never be undone by a refresh that was in flight.
 * The lock is held during a refresh or sign-out request; both are bounded ([RetryPolicy], [UrlConnectionTransport]).
 *
 * A stored session belongs to the server that issued it ([StoredSession.origin]): with a client for another origin (a
 * development server switch, a build with another service address) the phone counts as signed out, the record is
 * deleted unused and its token is never sent.
 *
 * Only [AccountClient.create] makes one. The local link, SMS and calls never call into this class: signing in or out
 * gates nothing yet (ADR-0013).
 */
class AccountSession internal constructor(
    private val api: AccountApi,
    private val store: SessionStore,
    private val installation: InstallationIdSource,
    /** The origin of the server [api] sends to. */
    private val origin: String,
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

    /** An access token, and the [generation] of the session it belongs to. */
    private class Grant(val token: String, val generation: Long) {
        override fun toString(): String = "Grant(redacted, $generation)"
    }

    private val lock = Any()
    private var access: Access? = null
    private var stored: Boolean? = null // null until the store was read once
    private var reason = SignedOutReason.NONE
    /** Changes with every sign-in, refresh and sign-out: a token's answer applies to its own session only. */
    private var generation = 0L

    /** Called on every change of [state], under the session's lock: post elsewhere, do not block or call back. */
    @Volatile
    var onStateChanged: ((State) -> Unit)? = null

    fun state(): State = synchronized(lock) {
        if (access != null || hasStoredSession()) State.SignedIn else State.SignedOut(reason)
    }

    /** `client=app` sign-in. On success the refresh token is sealed first, then the access token is kept in memory. */
    fun signIn(email: String, password: String): Outcome<AccountInfo> = synchronized(lock) {
        val started = clock.elapsedMillis()
        when (val r = api.login(email, password, installation.get())) {
            is Outcome.Ok -> {
                adopt(r.value.tokens, started, afterRefresh = false)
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
     * caller) and one retry; a second 401 ends the session on the phone ([AccountError.SessionEnded]), but only if it is
     * still the session that token belongs to (no sign-out, sign-in or other refresh came in between).
     */
    fun <T> authorized(call: (accessToken: String) -> Outcome<T>): Outcome<T> {
        val first = when (val a = grant(stale = null)) {
            is Outcome.Ok -> a.value
            is Outcome.Failed -> return a
        }
        val r = call(first.token)
        if (!(r is Outcome.Failed && r.error == AccountError.Unauthenticated)) return r
        val second = when (val a = grant(stale = first.token)) {
            is Outcome.Ok -> a.value
            is Outcome.Failed -> return a
        }
        val r2 = call(second.token)
        if (r2 is Outcome.Failed && r2.error == AccountError.Unauthenticated) {
            synchronized(lock) {
                if (generation != second.generation) return r2 // another session by now: this answer is not about it
                end(SignedOutReason.SESSION_ENDED)
            }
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
        val had = loadSaved()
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
     * token without a request of its own. Only `refresh_invalid` ([AccountError.SessionEnded]) ends the session; any
     * other failure (network, timeout, 429, another 4xx, a 401 without that code, a server error) keeps the tokens, so
     * the next attempt may work, and is reported as it is.
     */
    private fun grant(stale: String?): Outcome<Grant> = synchronized(lock) {
        val cur = access
        if (cur != null && cur.token != stale && clock.elapsedMillis() < cur.expiresAtElapsed - refreshMarginMillis) {
            return Outcome.Ok(Grant(cur.token, generation))
        }
        val wasSignedIn = access != null || stored == true
        val saved = loadSaved()
        if (saved == null) {
            access = null
            stored = false
            if (wasSignedIn) notifyState() // the record became unreadable or belongs to another server
            return Outcome.Failed(AccountError.NotSignedIn)
        }
        val started = clock.elapsedMillis()
        when (val r = api.refresh(saved.refreshToken, installation.get())) {
            is Outcome.Ok -> {
                adopt(r.value, started, afterRefresh = true)
                log.log(AccountLogLine(AccountEvent.REFRESH_OK, AccountOp.REFRESH))
                Outcome.Ok(Grant(r.value.accessToken, generation))
            }
            is Outcome.Failed -> when (r.error) {
                AccountError.SessionEnded -> {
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

    /**
     * Seals the new refresh token before the access token is used: the rotated-away token is never needed again. The
     * access token's lifetime counts from [requestStarted], when the request that got it was sent, not from its answer.
     *
     * When the token cannot be sealed (a key store or file failure) the session cannot go on: after a refresh the stored
     * token is spent (presenting it again would revoke the session), after a sign-in nothing was stored. The new session
     * is then ended on the server with its access token, the record deleted, the phone signed out, and the failure
     * thrown on (the screen reports a storage failure, never a server answer).
     */
    private fun adopt(tokens: Tokens, requestStarted: Long, afterRefresh: Boolean) {
        try {
            store.save(StoredSession(origin, tokens.refreshToken, tokens.refreshExpiresAt))
        } catch (e: Exception) {
            log.log(AccountLogLine(AccountEvent.STORE_FAILED))
            api.logout(tokens.accessToken)
            try {
                store.clear()
            } catch (ignored: Exception) {
                // nothing more can be done here; the record cannot be read back either
            }
            access = null
            stored = false
            generation++
            if (afterRefresh) {
                reason = SignedOutReason.SESSION_ENDED
                log.log(AccountLogLine(AccountEvent.SESSION_ENDED))
            }
            notifyState()
            throw e
        }
        stored = true
        generation++
        access = Access(tokens.accessToken, requestStarted + tokens.accessExpiresInSeconds * 1000)
    }

    private fun end(why: SignedOutReason) {
        access = null
        store.clear()
        stored = false
        generation++
        reason = why
        if (why == SignedOutReason.SESSION_ENDED) log.log(AccountLogLine(AccountEvent.SESSION_ENDED))
        if (why == SignedOutReason.USER) log.log(AccountLogLine(AccountEvent.SIGNED_OUT))
        notifyState()
    }

    /** The store's session if it belongs to [origin]. A record for another server is deleted, its token never sent. */
    private fun readStore(): StoredSession? {
        val s = store.load() ?: return null
        if (s.origin == origin) return s
        log.log(AccountLogLine(AccountEvent.STORE_OTHER_SERVER))
        store.clear()
        return null
    }

    private fun hasStoredSession(): Boolean {
        val known = stored
        if (known != null) return known
        val present = readStore() != null
        stored = present
        if (present) log.log(AccountLogLine(AccountEvent.SESSION_RESTORED))
        return present
    }

    private fun loadSaved(): StoredSession? = if (hasStoredSession()) readStore() else null

    private fun notifyState() {
        onStateChanged?.invoke(if (access != null || stored == true) State.SignedIn else State.SignedOut(reason))
    }
}
