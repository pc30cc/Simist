// Adapted from Tether 1.3.3 (MIT, via 2tell-old b5998b5): android/app/src/main/java/app/twotell/telecom/Calls.kt
package com.example.simcompanion.gateway.telephony.calls

import android.annotation.SuppressLint
import android.content.Context
import android.net.Uri
import android.os.Bundle
import android.telecom.Call
import android.telecom.TelecomManager
import android.telecom.VideoProfile
import android.telephony.TelephonyManager
import com.example.simcompanion.gateway.telephony.device.AndroidSimDirectory

/** Extra key under `EXTRA_OUTGOING_CALL_EXTRAS`: the CALL_PLACE operation id, read back from the call's intent extras. */
const val EXTRA_OPERATION_ID = "com.example.simcompanion.gateway.telephony.OPERATION_ID"

/** `android.telecom.Call` as a [PlatformCall]. Equality is the platform call's identity. */
class AndroidPlatformCall(val call: Call, private val sims: AndroidSimDirectory) : PlatformCall {
    private val d get() = call.details
    override val platformState: Int get() = d.state
    override val platformDirection: Int get() = d.callDirection
    override val number: String? get() = d.handle?.schemeSpecificPart
    override val subscriptionId: Int? get() = sims.subFor(d.accountHandle)
    override val canHold: Boolean get() = d.can(Call.Details.CAPABILITY_HOLD)
    override val connectTimeMillis: Long get() = d.connectTimeMillis
    override val disconnectCode: Int? get() = d.disconnectCause?.code
    override val disconnectTone: Int? get() = d.disconnectCause?.tone
    override val operationIdExtra: String? get() = runCatching { d.intentExtras?.getString(EXTRA_OPERATION_ID) }.getOrNull()

    override fun answer() = call.answer(VideoProfile.STATE_AUDIO_ONLY)
    override fun reject() = call.reject(false, null)
    override fun disconnect() = call.disconnect()
    override fun hold() = call.hold()
    override fun unhold() = call.unhold()
    override fun playDtmf(digit: Char) = call.playDtmfTone(digit)
    override fun stopDtmf() = call.stopDtmfTone()

    /** Another app's self-managed (VoIP) call: it has its own UI and is not ours to track. */
    fun isOtherAppsSelfManaged(ownPackage: String): Boolean =
        d.hasProperty(Call.Details.PROPERTY_SELF_MANAGED) && d.accountHandle?.componentName?.packageName != ownPackage

    override fun equals(other: Any?): Boolean = other is AndroidPlatformCall && other.call === call
    override fun hashCode(): Int = System.identityHashCode(call)
}

/** `TelecomManager.placeCall` on the SIM's calling account, with the operation id in the call's extras. */
class AndroidCallPlacer(private val context: Context, private val sims: AndroidSimDirectory) : CallPlacer {
    @SuppressLint("MissingPermission") // CALL_PHONE is checked by the executor before this runs
    override fun placeCall(number: String, subscriptionId: Int, operationId: String) {
        val account = sims.accountFor(subscriptionId) ?: throw IllegalArgumentException("no calling account for the SIM")
        val extras = Bundle().apply {
            putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, account)
            putBundle(TelecomManager.EXTRA_OUTGOING_CALL_EXTRAS, Bundle().apply { putString(EXTRA_OPERATION_ID, operationId) })
        }
        val telecom = context.getSystemService(TelecomManager::class.java) ?: throw IllegalStateException("no Telecom")
        telecom.placeCall(Uri.fromParts("tel", number, null), extras)
    }
}

/** `TelephonyManager.isEmergencyNumber`: throws when telephony cannot answer (the executor then refuses). */
class AndroidEmergencyNumbers(private val context: Context) : EmergencyNumbers {
    override fun isEmergency(number: String): Boolean {
        val tm = context.getSystemService(TelephonyManager::class.java) ?: throw IllegalStateException("no telephony")
        return tm.isEmergencyNumber(number)
    }
}
