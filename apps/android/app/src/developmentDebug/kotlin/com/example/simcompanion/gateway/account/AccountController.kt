package com.example.simcompanion.gateway.account

import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.example.simcompanion.account.AccountClient
import com.example.simcompanion.account.AccountError
import com.example.simcompanion.account.AccountOverview
import com.example.simcompanion.account.AccountSession
import com.example.simcompanion.account.LegalVersions
import com.example.simcompanion.account.Outcome
import com.example.simcompanion.account.ServiceEndpoint
import com.example.simcompanion.account.VerifyResult
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/** The account screens (development debug builds only). */
enum class AccountScreen { SIGN_IN, SIGN_UP, VERIFY, FORGOT, ACCOUNT, DEV_SERVER }

/** A line the screen shows: what happened, or what went wrong, in the screen's own words. */
sealed interface Notice {
    data object SignUpSent : Notice
    data object ResendSent : Notice
    data class Verified(val result: VerifyResult) : Notice
    data object ResetSent : Notice
    data object ResetDone : Notice
    data class SignedOut(val serverConfirmed: Boolean) : Notice
    data object SignedOutEverywhere : Notice
    data object SessionRevoked : Notice
    data class DeletionRequested(val dueAt: String) : Notice
    data object DeletionCancelled : Notice
    data object DevServerSaved : Notice
    data object DevServerInvalid : Notice
    data object PasswordRule : Notice
    data object EmailRule : Notice
    data object StorageFailed : Notice
    data object LegalChanged : Notice
    data class Failed(val error: AccountError) : Notice
}

/**
 * Runs the account operations off the main thread, one at a time (a second tap while one runs is ignored), and holds
 * what the screens show. Process-wide like the link test controller, so a recreated activity finds the same state.
 * Fields typed by the person (email, password, pasted link) stay in the screens and are never kept here.
 */
class AccountController private constructor(private val graph: AccountGraph) {
    private val main = Handler(Looper.getMainLooper())
    private val worker: ExecutorService = Executors.newSingleThreadExecutor { r ->
        Thread(r, "account-worker").apply { isDaemon = true }
    }

    var screen by mutableStateOf(AccountScreen.SIGN_IN)
    var busy by mutableStateOf(false)
        private set
    var notice by mutableStateOf<Notice?>(null)
    var signedIn by mutableStateOf(false)
        private set
    var overview by mutableStateOf<AccountOverview?>(null)
        private set
    var legal by mutableStateOf<LegalVersions?>(null)
        private set

    /** The address a verification email went to, for the "confirm your email" screen; kept in memory only. */
    var pendingEmail by mutableStateOf("")

    val endpoint: ServiceEndpoint? get() = graph.endpoint
    val devServer: DevServerSetting get() = graph.devServer

    /**
     * False from the start until the session's state was read (off the main thread): until then [signedIn] is not known
     * and the development server cannot be changed. The sealed session names its server too, so a token is never sent
     * elsewhere even if the setting changed (ADR-0013 "Transport").
     */
    var stateKnown = false
        private set

    init {
        attach()
    }

    private fun attach() {
        val c = graph.client
        if (c == null) {
            stateKnown = true // no client: no session can be used
            return
        }
        stateKnown = false
        c.session.onStateChanged = { s -> main.post { onSessionState(s) } }
        worker.execute {
            val s = guarded { c.session.state() }
            main.post {
                stateKnown = true
                if (s != null) {
                    onSessionState(s)
                    if (s is AccountSession.State.SignedIn) loadOverview()
                }
            }
        }
    }

    private fun onSessionState(s: AccountSession.State) {
        val now = s is AccountSession.State.SignedIn
        if (signedIn && !now) {
            overview = null
            if (s is AccountSession.State.SignedOut && s.reason == AccountSession.SignedOutReason.SESSION_ENDED) {
                notice = Notice.Failed(AccountError.SessionEnded)
            }
        }
        signedIn = now
        if (now && screen != AccountScreen.ACCOUNT && screen != AccountScreen.DEV_SERVER) screen = AccountScreen.ACCOUNT
        if (!now && screen == AccountScreen.ACCOUNT) screen = AccountScreen.SIGN_IN
    }

    fun show(next: AccountScreen) {
        notice = null
        screen = next
    }

    fun resendWaitSeconds(email: String): Long = graph.client?.resendWaitSeconds(email) ?: 0

    fun resetWaitSeconds(email: String): Long = graph.client?.resetWaitSeconds(email) ?: 0

    fun signIn(email: String, password: String) {
        if (!checkEmail(email)) return
        run({ it.signIn(email.trim(), password) }) { r ->
            when (r) {
                is Outcome.Ok -> {
                    notice = null
                    overview = null
                    screen = AccountScreen.ACCOUNT
                    loadOverview()
                }
                is Outcome.Failed -> {
                    notice = Notice.Failed(r.error)
                    if (r.error == AccountError.EmailNotVerified) {
                        pendingEmail = email.trim()
                        screen = AccountScreen.VERIFY
                    }
                }
            }
        }
    }

    fun loadLegal() {
        if (legal != null) return
        run({ it.legal() }) { r ->
            when (r) {
                is Outcome.Ok -> legal = r.value
                is Outcome.Failed -> notice = Notice.Failed(r.error)
            }
        }
    }

    fun signUp(email: String, password: String, locale: String) {
        val l = legal ?: return
        if (!checkEmail(email) || !checkPassword(password)) return
        run({ it.signUp(email.trim(), password, locale, l) }) { r ->
            when (r) {
                is Outcome.Ok -> {
                    pendingEmail = email.trim()
                    screen = AccountScreen.VERIFY
                    notice = Notice.SignUpSent
                }
                is Outcome.Failed -> {
                    val e = r.error
                    if (e is AccountError.Invalid && e.field in LEGAL_FIELDS) {
                        // The versions changed since they were loaded: load the current ones; the person reads and
                        // accepts them (the tick resets with them) and taps "create" again.
                        legal = null
                        notice = Notice.LegalChanged
                        loadLegal()
                    } else {
                        notice = Notice.Failed(e)
                    }
                }
            }
        }
    }

    fun resend(email: String) {
        if (!checkEmail(email)) return
        run({ it.resendVerification(email.trim()) }) { r -> notice = unitNotice(r, Notice.ResendSent) }
    }

    fun verify(link: String) {
        run({ it.verify(link) }) { r ->
            notice = when (r) {
                is Outcome.Ok -> Notice.Verified(r.value)
                is Outcome.Failed -> Notice.Failed(r.error)
            }
            if (r is Outcome.Ok && !signedIn) screen = AccountScreen.SIGN_IN
            if (r is Outcome.Ok && signedIn) loadOverview()
        }
    }

    fun startReset(email: String) {
        if (!checkEmail(email)) return
        run({ it.startPasswordReset(email.trim()) }) { r -> notice = unitNotice(r, Notice.ResetSent) }
    }

    fun finishReset(link: String, newPassword: String) {
        if (!checkPassword(newPassword)) return
        run({ it.finishPasswordReset(link, newPassword) }) { r ->
            notice = unitNotice(r, Notice.ResetDone)
            if (r is Outcome.Ok) screen = AccountScreen.SIGN_IN
        }
    }

    fun loadOverview() {
        run({ it.session.overview() }) { r ->
            when (r) {
                is Outcome.Ok -> overview = r.value
                is Outcome.Failed -> notice = Notice.Failed(r.error)
            }
        }
    }

    fun revokeSession(id: String) {
        run({ it.session.revokeSession(id) }) { r ->
            notice = unitNotice(r, Notice.SessionRevoked)
            if (r is Outcome.Ok) loadOverview()
        }
    }

    fun requestDeletion(password: String) {
        run({ it.session.requestDeletion(password) }) { r ->
            notice = when (r) {
                is Outcome.Ok -> Notice.DeletionRequested(r.value)
                is Outcome.Failed -> Notice.Failed(r.error)
            }
            if (r is Outcome.Ok) loadOverview()
        }
    }

    fun cancelDeletion() {
        run({ it.session.cancelDeletion() }) { r ->
            notice = unitNotice(r, Notice.DeletionCancelled)
            if (r is Outcome.Ok) loadOverview()
        }
    }

    fun signOut() {
        run({ Outcome.Ok(it.session.signOut()) }) { r ->
            overview = null
            screen = AccountScreen.SIGN_IN
            notice = (r as? Outcome.Ok)?.let { Notice.SignedOut(it.value.serverConfirmed) }
        }
    }

    fun signOutEverywhere() {
        run({ it.session.signOutEverywhere() }) { r ->
            notice = unitNotice(r, Notice.SignedOutEverywhere)
            if (r is Outcome.Ok) {
                overview = null
                screen = AccountScreen.SIGN_IN
            }
        }
    }

    /**
     * Saves the development server setting; refused while signed in, and until the sign-in state is known, so a session
     * never moves to another server (were it to, its sealed origin keeps its token from being sent there).
     */
    fun saveDevServer(url: String, enabled: Boolean) {
        if (signedIn) return
        if (busy || !stateKnown) return
        if (enabled && ServiceEndpoint.developmentServer(url) == null) {
            notice = Notice.DevServerInvalid
            return
        }
        graph.devServer.write(DevServerSetting.Value(url, enabled))
        graph.client?.session?.onStateChanged = null
        graph.rebuild()
        legal = null
        attach()
        notice = Notice.DevServerSaved
    }

    private fun unitNotice(r: Outcome<Unit>, ok: Notice): Notice = when (r) {
        is Outcome.Ok -> ok
        is Outcome.Failed -> Notice.Failed(r.error)
    }

    private fun checkEmail(email: String): Boolean =
        com.example.simcompanion.account.AccountInput.emailPlausible(email).also { if (!it) notice = Notice.EmailRule }

    private fun checkPassword(password: String): Boolean =
        com.example.simcompanion.account.AccountInput.passwordAcceptable(password).also { if (!it) notice = Notice.PasswordRule }

    /**
     * One operation on the worker thread; [done] runs on the main thread. Without a configured server nothing is sent
     * and the screen says so. A failure of the phone's key store is reported as such, never as a server answer.
     */
    private fun <T> run(work: (AccountClient) -> Outcome<T>, done: (Outcome<T>) -> Unit) {
        if (busy) return
        val c = graph.client
        if (c == null) {
            notice = Notice.Failed(AccountError.NotConfigured)
            return
        }
        busy = true
        worker.execute {
            val r: Outcome<T>? = guarded { work(c) }
            main.post {
                busy = false
                if (r == null) notice = Notice.StorageFailed else done(r)
            }
        }
    }

    /** Only the exception's class is logged: messages of key-store and file errors can carry paths, never needed here. */
    private fun <T> guarded(block: () -> T): T? = try {
        block()
    } catch (e: Exception) {
        Log.w(AccountGraph.TAG, "event=STORAGE_FAILED type=${e.javaClass.simpleName}")
        null
    }

    companion object {
        /** The sign-up fields a 422 names when the accepted Terms or Privacy Policy version is no longer current. */
        private val LEGAL_FIELDS = setOf("accept_terms_version", "accept_privacy_version")

        @Volatile
        private var instance: AccountController? = null

        fun get(graph: AccountGraph): AccountController =
            instance ?: synchronized(this) { instance ?: AccountController(graph).also { instance = it } }
    }
}
