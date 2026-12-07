package com.example.simcompanion.account

/** Monotonic milliseconds (Android: elapsedRealtime; tests: a fake). Never the wall clock, which the user can change. */
fun interface AccountClock {
    fun elapsedMillis(): Long

    companion object {
        val SYSTEM = AccountClock { System.nanoTime() / 1_000_000 }
    }
}

internal fun interface Sleeper {
    fun sleep(millis: Long)

    companion object {
        val SYSTEM = Sleeper { Thread.sleep(it) }
    }
}

/**
 * Bounded retries (ADR-0013 "Requests"; owner rule: authentication and real in-flight requests keep bounded timeouts,
 * never infinite). At most [maxAttempts] attempts, separated by [backoffMillis]; no attempt starts once [budgetMillis]
 * have passed since the first. With [UrlConnectionTransport.Timeouts] (hard deadline 30 s per attempt, noticed in a body at
 * the next read, read timeout 15 s) a call ends within the budget + the last backoff + one deadline + one read timeout:
 * 40 + 1.5 + 30 + 15 = 86.5 s at most with the defaults.
 *
 * What is repeated:
 * - a request that certainly did not reach the server (name lookup, connection, timeout before sending): any method;
 * - a GET that may have reached it (timeout or failure while reading), and a GET answered 502, 503 or 504.
 * What is never repeated:
 * - a POST that may have reached the server: a refresh repeated after its answer was lost would present a refresh
 *   token the server already rotated, which revokes the session; a sign-up or resend repeated would send another email;
 * - a TLS failure (a certificate problem does not fix itself; repeating it only talks to the same interceptor again);
 * - a 429: the screens show its Retry-After instead.
 */
internal class RetryPolicy(
    val maxAttempts: Int = 3,
    val backoffMillis: List<Long> = listOf(500, 1_500),
    val budgetMillis: Long = 40_000,
) {
    init {
        require(maxAttempts in 1..5) { "attempts must be bounded" }
        require(budgetMillis in 1..120_000) { "the retry budget must be bounded" }
        require(backoffMillis.all { it in 0..10_000 }) { "backoff must be bounded" }
    }

    fun backoffBefore(attempt: Int): Long = backoffMillis.getOrElse(attempt - 2) { backoffMillis.lastOrNull() ?: 0 }

    fun mayRetry(request: HttpRequest, failure: TransportException): Boolean = when {
        failure.kind == TransportException.Kind.TLS || failure.kind == TransportException.Kind.RESPONSE_TOO_LARGE -> false
        !failure.sent -> true
        else -> request.idempotent
    }

    fun mayRetry(request: HttpRequest, status: Int): Boolean = request.idempotent && status in RETRYABLE_STATUS

    companion object {
        val RETRYABLE_STATUS = setOf(502, 503, 504)
    }
}
