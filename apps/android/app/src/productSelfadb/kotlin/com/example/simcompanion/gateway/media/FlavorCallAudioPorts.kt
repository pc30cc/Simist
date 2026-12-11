package com.example.simcompanion.gateway.media

import android.content.Context
import android.util.Log
import com.example.simcompanion.callaudio.CallAudioRoute
import com.example.simcompanion.gateway.callaudio.CallAudioShellUi
import com.example.simcompanion.gateway.pairing.FileBlobStore
import com.example.simcompanion.gateway.pairing.KeystoreSealer
import java.util.concurrent.CopyOnWriteArrayList

/**
 * A product channel that carries the self-ADB call-audio route (app/channels.properties = selfadb; D40): the one
 * [CallAudioRoute] of this process, built on first use, held by the link service ([attach]) and by the call-audio
 * screens ([setupUi]) while they show.
 * A port exists only while the route's helper is serving (state ACTIVE after the helper's HELLO, CALL-AUDIO-2 §7), so
 * no MEDIA offer is made and nothing claims call audio before that.
 *
 * The adb key is sealed by the Keystore under its own alias ([KEY_ALIAS], not the link's) in a no-backup file.
 */
object FlavorCallAudioPorts : CallAudioPortSource {
    const val KEY_ALIAS = "sc_adbkey_wrap_v1"
    private const val TAG = "SC-CallAudio"

    @Volatile private var built: CallAudioRoute? = null
    private val portListeners = CopyOnWriteArrayList<() -> Unit>()
    @Volatile private var serving = false

    /** The process's route (blocking on first use: it starts the route's thread). */
    fun route(context: Context): CallAudioRoute = built ?: synchronized(this) {
        built ?: run {
            val app = context.applicationContext
            CallAudioRoute.create(
                context = app,
                sealer = KeystoreSealer(KEY_ALIAS),
                blobs = FileBlobStore(app.noBackupFilesDir, CallAudioRoute.IDENTITY_FILE),
                appLabel = app.applicationInfo.loadLabel(app.packageManager),
                log = { Log.i(TAG, it) },
            ).also { r ->
                // Port listeners hear only when a port appears or goes, not every status change.
                r.observe { s ->
                    if (s.serving != serving) {
                        serving = s.serving
                        portListeners.forEach { it() }
                    }
                }
                built = r
            }
        }
    }

    override fun attach(context: Context): AutoCloseable = route(context).acquire()

    override fun current(): CallAudioPort? {
        val r = built ?: return null
        if (!r.snapshot.serving) return null
        return HelperMediaPort(r::startCall, r::stopCall)
    }

    override fun observe(listener: () -> Unit): AutoCloseable {
        portListeners += listener
        return AutoCloseable { portListeners -= listener }
    }

    /** The route's row and page in the shell (WS-SELFADB S5-d). */
    override val setupUi: CallAudioSetupUi get() = CallAudioShellUi
}
