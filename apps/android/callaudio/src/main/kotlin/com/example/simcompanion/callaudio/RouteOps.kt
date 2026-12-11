package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.helper.AdbStreamChannel
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperRefusedException
import java.io.Closeable
import java.io.IOException

/**
 * The blocking steps [CallAudioRuntime] asks for, each run off its loop thread. The real one is [AdbRouteOps]; the
 * host tests replace it. None throws: every outcome is a value.
 */
interface RouteOps {
    /**
     * Connects to this phone's own adbd with our paired key, grants this app WRITE_SECURE_SETTINGS over that connection
     * when [grant] (the reboot re-enable, CALL-AUDIO-2 §5, behind the user's switch), then starts the helper and waits
     * for its HELLO.
     */
    fun connect(grant: Boolean): Connected

    /** Writes `adb_wifi_enabled = 1` (only ever after a system-caused "off"; the lifecycle decides). False if refused. */
    fun reEnableDebugging(): Boolean

    /** Pairs our key with the code the user read in Settings → Wireless debugging → Pair device with pairing code. */
    fun pair(code: String): SelfAdbClient.PairResult

    /** Deletes our key, the paired mark and the connect pin (the user removes adbd's own entry in Settings). */
    fun forgetPairing()

    sealed interface Connected {
        /** The helper answered with a valid HELLO over [link]; [connection] is the adb connection under it. */
        class Ready(val link: HelperLink, val connection: Closeable, val granted: Boolean) : Connected

        /** No usable pairing: none stored, adbd no longer accepts our key, or its connect key is not the pinned one. */
        data object PairingLost : Connected

        /** The helper said this phone has no call-audio route it can open (FAULT UNSUPPORTED_SDK). */
        data object Unsupported : Connected

        /** Anything transient (no connect service yet, TLS or adb error, no HELLO in time): retried with backoff. */
        data class Failed(val reason: String) : Connected
    }
}

/**
 * [RouteOps] over [SelfAdbClient] and the real adb connection. Device-verified only (S7): the transport underneath is
 * Conscrypt TLS on loopback. The shell sees exactly two commands from here, both fixed or validated:
 * [SelfAdbClient.grantWriteSecureSettingsCommand] and [HelperLaunch.command].
 */
class AdbRouteOps(
    private val client: SelfAdbClient<AdbConnection>,
    private val packageName: String,
    /** This APK's path (`ApplicationInfo.sourceDir`): app_process loads the helper from it. */
    private val apkPath: String,
    /** Whether this app holds WRITE_SECURE_SETTINGS now. */
    private val holdsSecureSettings: () -> Boolean,
    /** `Settings.Global.putInt(resolver, "adb_wifi_enabled", 1)`; throws SecurityException without the permission. */
    private val writeDebuggingOn: () -> Unit,
    private val grantTimeoutMillis: Long = 10_000,
) : RouteOps {

    override fun connect(grant: Boolean): RouteOps.Connected {
        val connection = when (val r = client.connect()) {
            is SelfAdbClient.ConnectResult.Connected -> r.connection
            SelfAdbClient.ConnectResult.NotPaired,
            SelfAdbClient.ConnectResult.NotAuthorized,
            SelfAdbClient.ConnectResult.ProofMismatch,
            -> return RouteOps.Connected.PairingLost
            SelfAdbClient.ConnectResult.NoConnectService -> return RouteOps.Connected.Failed("no connect service")
            SelfAdbClient.ConnectResult.Failed -> return RouteOps.Connected.Failed("connect failed")
        }
        return try {
            val granted = grant && !holdsSecureSettings() && grantOver(connection)
            val link = HelperLink.open(AdbStreamChannel(connection.exec(HelperLaunch.command(apkPath))))
            RouteOps.Connected.Ready(link, connection, granted)
        } catch (e: HelperRefusedException) {
            runCatching { connection.close() }
            if (e.code == FaultCode.UNSUPPORTED_SDK) RouteOps.Connected.Unsupported else RouteOps.Connected.Failed("helper refused")
        } catch (e: IOException) {
            runCatching { connection.close() }
            RouteOps.Connected.Failed("helper did not start")
        } catch (e: IllegalArgumentException) {
            // An APK path HelperLaunch will not put on a command line: nothing is sent.
            runCatching { connection.close() }
            RouteOps.Connected.Failed("helper command refused")
        }
    }

    /** `pm grant` over our own adb; true when the permission is held afterwards. A failed grant is not fatal. */
    private fun grantOver(connection: AdbConnection): Boolean = try {
        connection.exec(SelfAdbClient.grantWriteSecureSettingsCommand(packageName)).use { it.readAll(grantTimeoutMillis) }
        holdsSecureSettings()
    } catch (e: IOException) {
        false
    }

    override fun reEnableDebugging(): Boolean = try {
        writeDebuggingOn()
        true
    } catch (e: SecurityException) {
        false
    }

    override fun pair(code: String): SelfAdbClient.PairResult = client.pair(code)

    override fun forgetPairing() = client.forget()
}
