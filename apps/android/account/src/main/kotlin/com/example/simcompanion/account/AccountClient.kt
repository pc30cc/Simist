package com.example.simcompanion.account

import java.util.Locale

/**
 * The server's limits on emailed links, mirrored on the phone (ADR-0012 §9: per account and purpose, one email per 60 s
 * and at most 5 an hour; ADR-0013 "Verify and resend"). The server answers every request the same way (accepted), so
 * the phone cannot read the limits from the answer; it keeps its own count, per address, in memory only, and adds any
 * `Retry-After` from a 429. [waitSeconds] is what the screen shows; while it is above zero no request is sent.
 */
class ResendGate(
    private val clock: AccountClock,
    private val cooldownMillis: Long = 60_000,
    private val maxPerHour: Int = 5,
) {
    private class History {
        val sent = ArrayDeque<Long>()
        var heldUntil = Long.MIN_VALUE
    }

    private val byAddress = HashMap<String, History>()

    @Synchronized
    fun waitSeconds(email: String): Long {
        val h = byAddress[key(email)] ?: return 0
        val now = clock.elapsedMillis()
        while (h.sent.isNotEmpty() && now - h.sent.first() >= HOUR) h.sent.removeFirst()
        var until = h.heldUntil
        h.sent.lastOrNull()?.let { until = maxOf(until, it + cooldownMillis) }
        if (h.sent.size >= maxPerHour) until = maxOf(until, h.sent.first() + HOUR)
        val ms = until - now
        return if (ms <= 0) 0 else (ms + 999) / 1000
    }

    @Synchronized
    fun recordSent(email: String) {
        byAddress.getOrPut(key(email)) { History() }.sent.addLast(clock.elapsedMillis())
    }

    @Synchronized
    fun recordRetryAfter(email: String, seconds: Long?) {
        val h = byAddress.getOrPut(key(email)) { History() }
        h.heldUntil = maxOf(h.heldUntil, clock.elapsedMillis() + (seconds ?: 60).coerceIn(1, 3600) * 1000)
    }

    private fun key(email: String) = email.trim().lowercase(Locale.ROOT)

    private companion object {
        const val HOUR = 3_600_000L
    }
}

/**
 * Everything the account screens do, in one place: the public calls (legal versions, sign-up, verification and its
 * resend, password reset) with the emailed-link limits, and the signed-in calls through [session]. Made only by
 * [create]: code outside this module can call these operations and nothing else (no request of its own, no other
 * address than [ServiceEndpoint.configured] or a development server).
 */
class AccountClient internal constructor(
    internal val api: AccountApi,
    val session: AccountSession,
    clock: AccountClock = AccountClock.SYSTEM,
    private val log: AccountLogger = AccountLogger.NONE,
) {
    companion object {
        /** What may follow `SimCompanion-Gateway/` in the User-Agent: a version name, nothing that could carry data. */
        private val APP_VERSION = Regex("^[0-9A-Za-z.+-]{1,32}$")

        /**
         * The client the app uses (ADR-0013): the platform's HttpURLConnection to [endpoint], the User-Agent
         * `SimCompanion-Gateway/<appVersion> (Android)` (the server lists it with each session; the platform default
         * would add the phone model and build), the refresh token sealed by [sealer] in [sessionFile], the installation
         * id in [installationFile].
         */
        fun create(
            endpoint: ServiceEndpoint,
            appVersion: String,
            sealer: SecretSealer,
            sessionFile: SecretFile,
            installationFile: SecretFile,
            clock: AccountClock = AccountClock.SYSTEM,
            log: AccountLogger = AccountLogger.NONE,
        ): AccountClient {
            require(APP_VERSION.matches(appVersion)) { "not a version name" }
            val api = AccountApi(UrlConnectionTransport(endpoint, userAgent(appVersion)), clock = clock, log = log)
            val store = SealedSessionStore(sealer, sessionFile, log)
            val session = AccountSession(api, store, FileInstallationId(installationFile), endpoint.origin, clock, log)
            return AccountClient(api, session, clock, log)
        }

        internal fun userAgent(appVersion: String): String = "SimCompanion-Gateway/$appVersion (Android)"
    }

    private val verifyGate = ResendGate(clock)
    private val resetGate = ResendGate(clock)

    fun legal(): Outcome<LegalVersions> = api.legal()

    /** A new account gets a verification email; the same answer comes for an existing address (the server's choice). */
    fun signUp(email: String, password: String, locale: String, legal: LegalVersions): Outcome<Unit> =
        api.signup(email, password, locale, legal).also { track(verifyGate, email, it) }

    fun resendWaitSeconds(email: String): Long = verifyGate.waitSeconds(email)

    fun resendVerification(email: String): Outcome<Unit> {
        val wait = verifyGate.waitSeconds(email)
        if (wait > 0) {
            log.log(AccountLogLine(AccountEvent.COOLING_DOWN, AccountOp.VERIFY_RESEND))
            return Outcome.Failed(AccountError.CoolingDown(wait))
        }
        return api.resendVerification(email).also { track(verifyGate, email, it) }
    }

    /** [linkOrToken]: the emailed link as pasted, or its token. */
    fun verify(linkOrToken: String): Outcome<VerifyResult> {
        val token = AccountInput.tokenFromLink(linkOrToken) ?: return Outcome.Failed(AccountError.LinkInvalid)
        return api.verify(token)
    }

    fun resetWaitSeconds(email: String): Long = resetGate.waitSeconds(email)

    fun startPasswordReset(email: String): Outcome<Unit> {
        val wait = resetGate.waitSeconds(email)
        if (wait > 0) {
            log.log(AccountLogLine(AccountEvent.COOLING_DOWN, AccountOp.RESET_START))
            return Outcome.Failed(AccountError.CoolingDown(wait))
        }
        return api.startPasswordReset(email).also { track(resetGate, email, it) }
    }

    fun finishPasswordReset(linkOrToken: String, newPassword: String): Outcome<Unit> {
        val token = AccountInput.tokenFromLink(linkOrToken) ?: return Outcome.Failed(AccountError.LinkInvalid)
        return api.finishPasswordReset(token, newPassword)
    }

    fun signIn(email: String, password: String): Outcome<AccountInfo> = session.signIn(email, password)

    private fun track(gate: ResendGate, email: String, r: Outcome<Unit>) {
        when {
            r is Outcome.Ok -> gate.recordSent(email)
            r is Outcome.Failed && r.error is AccountError.RateLimited ->
                gate.recordRetryAfter(email, (r.error as AccountError.RateLimited).retryAfterSeconds)
        }
    }
}
