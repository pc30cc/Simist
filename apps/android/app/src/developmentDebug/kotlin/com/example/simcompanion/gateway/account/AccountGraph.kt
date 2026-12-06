package com.example.simcompanion.gateway.account

import android.content.Context
import android.content.SharedPreferences
import android.os.SystemClock
import android.util.Log
import androidx.core.content.edit
import com.example.simcompanion.account.AccountApi
import com.example.simcompanion.account.AccountClient
import com.example.simcompanion.account.AccountClock
import com.example.simcompanion.account.AccountLogger
import com.example.simcompanion.account.AccountSession
import com.example.simcompanion.account.FileInstallationId
import com.example.simcompanion.account.InstallationIdSource
import com.example.simcompanion.account.SealedSessionStore
import com.example.simcompanion.account.ServiceEndpoint
import com.example.simcompanion.account.SessionStore
import com.example.simcompanion.account.UrlConnectionTransport
import com.example.simcompanion.gateway.BuildConfig
import java.io.File

/**
 * The development server a debug build may use instead of the build's service address (ADR-0013 "Transport"): set by
 * the person at the phone on the account screen, never by a launch extra or another app. Off until switched on.
 */
class DevServerSetting(private val prefs: SharedPreferences) {
    data class Value(val url: String, val enabled: Boolean)

    fun read(): Value = Value(prefs.getString(KEY_URL, "") ?: "", prefs.getBoolean(KEY_ENABLED, false))

    fun write(v: Value) {
        prefs.edit { putString(KEY_URL, v.url.trim()).putBoolean(KEY_ENABLED, v.enabled) }
    }

    companion object {
        const val PREFS = "account_development"
        private const val KEY_URL = "server_url"
        private const val KEY_ENABLED = "use_server"

        /**
         * The address the client uses: the development server when a debug build has it switched on (HTTPS, or HTTP to
         * the phone itself or the emulator host only), else the build's HTTPS address; null when neither is valid, and
         * then nothing is sent anywhere.
         */
        fun resolve(buildUrl: String, debug: Boolean, setting: Value): ServiceEndpoint? =
            if (debug && setting.enabled) ServiceEndpoint.developmentOverride(setting.url) else ServiceEndpoint.release(buildUrl)
    }
}

/**
 * The account client of this process (development debug builds only; ADR-0013). Files live in `no_backup/account/`:
 * `session-v1.bin` (the refresh token, sealed by [AccountKeySealer]) and `installation-id` (random UUID v4). The access
 * token lives only in [session]'s memory. Nothing here is reachable from the link, SMS or call code.
 */
class AccountGraph private constructor(context: Context) {
    private val dir = File(context.noBackupFilesDir, "account")
    val devServer = DevServerSetting(context.getSharedPreferences(DevServerSetting.PREFS, Context.MODE_PRIVATE))
    private val log = AccountLogger { Log.i(TAG, it.render()) }
    private val clock = AccountClock { SystemClock.elapsedRealtime() }
    private val installation: InstallationIdSource = FileInstallationId(NoBackupFile(dir, "installation-id"))
    private val store: SessionStore = SealedSessionStore(AccountKeySealer(), NoBackupFile(dir, "session-v1.bin"), log)

    @Volatile
    var endpoint: ServiceEndpoint? = null
        private set

    @Volatile
    var client: AccountClient? = null
        private set

    init {
        rebuild()
    }

    /**
     * Builds the client for the address in force. Called at start and after the development server setting changed;
     * the account screen allows that change only while signed out, so a session never moves to another server.
     */
    @Synchronized
    fun rebuild() {
        val e = DevServerSetting.resolve(BuildConfig.ACCOUNT_BASE_URL, BuildConfig.DEBUG, devServer.read())
        endpoint = e
        client = e?.let {
            val api = AccountApi(UrlConnectionTransport(it, USER_AGENT), clock = clock, log = log)
            AccountClient(api, AccountSession(api, store, installation, clock, log), clock, log)
        }
    }

    companion object {
        const val TAG = "SC-ACCOUNT"

        /** The server lists it with each session; the platform default would add the phone model and build. */
        val USER_AGENT = "SimCompanion-Gateway/${BuildConfig.VERSION_NAME} (Android)"

        @Volatile
        private var instance: AccountGraph? = null

        fun get(context: Context): AccountGraph =
            instance ?: synchronized(this) { instance ?: AccountGraph(context.applicationContext).also { instance = it } }
    }
}
