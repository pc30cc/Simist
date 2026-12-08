// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/src/main/java/app/tether/helper/ShellEnv.kt
// (via the LAB-001 helper's copy, apps/android/labhelper/…/ShellEnv.kt, device-run in H2–H4).
package com.example.simcompanion.prodhelper

import android.annotation.SuppressLint
import android.content.AttributionSource
import android.content.Context
import android.content.ContextWrapper
import android.media.AudioManager
import android.os.Looper
import android.os.Process
import android.util.Log

/**
 * Minimal Android environment for the product helper, a process started with `app_process` as the shell user (uid
 * 2000): a system context wrapped with the identity the audio server accepts ("com.android.shell", uid 2000). Hidden
 * framework classes are reached only by reflection, only in this module.
 *
 * Logging goes to logcat only (tag [TAG]), events and counts, never audio: stdout is the frame stream and stderr is
 * discarded by the launch command.
 *
 * Lint: this code never runs in an app process. It runs in `app_process` as the shell uid, where the app's target-SDK
 * hidden-API rules (BlockedPrivateApi) do not describe what happens, and every such access is inside a try with a
 * fallback (the LAB-001 copy ran on the owner's phone in H2–H4). The context it keeps is the helper process's own
 * system context, alive exactly as long as that process (StaticFieldLeak does not apply: there is no Activity).
 */
@SuppressLint("PrivateApi", "DiscouragedPrivateApi", "BlockedPrivateApi", "StaticFieldLeak")
object ShellEnv {
    const val SHELL_PACKAGE = "com.android.shell"
    const val TAG = "SimCompanionCallAudio"

    @Volatile private var ctx: Context? = null

    fun init() {
        if (ctx != null) return
        if (Looper.getMainLooper() == null) {
            @Suppress("DEPRECATION")
            Looper.prepareMainLooper()
        }
        val atClass = Class.forName("android.app.ActivityThread")
        val thread = atClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
        atClass.getDeclaredField("sCurrentActivityThread").apply { isAccessible = true }.set(null, thread)
        // Some vendor audio code asks the current ActivityThread for application info.
        try {
            val appBindDataClass = Class.forName("android.app.ActivityThread\$AppBindData")
            val bind = appBindDataClass.getDeclaredConstructor().apply { isAccessible = true }.newInstance()
            val ai = android.content.pm.ApplicationInfo().apply { packageName = SHELL_PACKAGE; uid = Process.myUid() }
            appBindDataClass.getDeclaredField("appInfo").apply { isAccessible = true }.set(bind, ai)
            atClass.getDeclaredField("mBoundApplication").apply { isAccessible = true }.set(thread, bind)
        } catch (t: Throwable) {
            log("AppBindData workaround skipped: ${t.javaClass.simpleName}")
        }
        // Samsung's display sandboxing asks ActivityThread for its configuration while creating the system context.
        try {
            val ccClass = Class.forName("android.app.ConfigurationController")
            val internal = Class.forName("android.app.ActivityThreadInternal")
            val cc = ccClass.getDeclaredConstructor(internal).apply { isAccessible = true }.newInstance(thread)
            atClass.getDeclaredField("mConfigurationController").apply { isAccessible = true }.set(thread, cc)
        } catch (t: Throwable) {
            log("ConfigurationController workaround skipped: ${t.javaClass.simpleName}")
        }
        val system = atClass.getDeclaredMethod("getSystemContext").apply { isAccessible = true }.invoke(thread) as Context
        val shell = ShellContext(system)
        ctx = shell
        // Some vendors' audio code asks ActivityThread.currentApplication(), which is null in app_process.
        try {
            val app = android.app.Application()
            ContextWrapper::class.java.getDeclaredMethod("attachBaseContext", Context::class.java)
                .apply { isAccessible = true }.invoke(app, shell)
            atClass.getDeclaredField("mInitialApplication").apply { isAccessible = true }.set(thread, app)
        } catch (t: Throwable) {
            log("Application workaround skipped: ${t.javaClass.simpleName}")
        }
    }

    val context: Context get() = ctx ?: run { init(); ctx!! }

    /** AudioManager bound to our shell identity (the public getSystemService would cache the system one). */
    val audioManager: AudioManager by lazy {
        try {
            AudioManager::class.java.getDeclaredConstructor(Context::class.java).apply { isAccessible = true }.newInstance(context)
        } catch (t: Throwable) {
            context.getSystemService(AudioManager::class.java)
        }
    }

    fun log(msg: String) {
        Log.i(TAG, msg)
    }

    private class ShellContext(base: Context) : ContextWrapper(base) {
        override fun getPackageName() = SHELL_PACKAGE
        override fun getOpPackageName() = SHELL_PACKAGE
        override fun getAttributionSource(): AttributionSource = AttributionSource.Builder(Process.SHELL_UID).setPackageName(SHELL_PACKAGE).build()
        override fun getApplicationContext(): Context = this
        override fun getApplicationInfo(): android.content.pm.ApplicationInfo =
            android.content.pm.ApplicationInfo(super.getApplicationInfo()).apply { targetSdkVersion = android.os.Build.VERSION.SDK_INT }
    }
}
