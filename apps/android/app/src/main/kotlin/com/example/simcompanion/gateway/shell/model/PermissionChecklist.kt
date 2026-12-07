package com.example.simcompanion.gateway.shell.model

import android.Manifest
import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission

/**
 * The permissions the gateway shell asks for, grouped as its setup steps show them (D17 preview, D21;
 * docs/product/D17-UI-PLAN.md section 9). Pure: the activity passes in what Android reports (granted, refused for good,
 * rationale offered) and gets back what each row shows; this file asks for nothing itself.
 *
 * Only Nearby devices (BLUETOOTH_ADVERTISE and BLUETOOTH_CONNECT, as `LinkTestController.REQUIRED_PERMISSIONS`) is
 * required: without it no link starts. Notifications are asked in the same request but are optional (the service's
 * notification then is not visible), as on the development screen. Every phone and messages item is optional: it
 * decides only what the iPhone can use (ServedFeatures).
 *
 * After a permanent denial (a request of the shell came back refused for good, see [afterAnswer], and Android still
 * offers no rationale) a row shows "Open app settings" and is never requested again. Having asked is not enough: closing
 * Android's question with Back is no denial, and the row keeps its Allow (review A3).
 */
object PermissionChecklist {
    enum class Step { NEARBY, ACCESS }

    enum class Item(
        val step: Step,
        val required: Boolean,
        /** Manifest permission names, all requested together. */
        val permissions: List<String>,
        @StringRes val title: Int,
        /** What it lets the iPhone do (or why the link needs it). */
        @StringRes val body: Int,
        /** The family it shares with the iPhone; null for the link's own permissions. */
        val feature: ServedFeatures.Feature?,
    ) {
        NEARBY(Step.NEARBY, true, LinkTestController.REQUIRED_PERMISSIONS.toList(),
            R.string.shell_nearby_item_title, R.string.shell_nearby_item_body, null),
        NOTIFICATIONS(Step.NEARBY, false, listOf(Manifest.permission.POST_NOTIFICATIONS),
            R.string.shell_notifications_item_title, R.string.shell_notifications_item_body, null),
        /** RECEIVE_SMS wakes the gateway for a new message (AndroidSms); the router serves messages with READ_SMS. */
        MESSAGES(Step.ACCESS, false, perms(TelephonyPermission.READ_SMS, TelephonyPermission.RECEIVE_SMS),
            R.string.shell_feature_messages, R.string.shell_access_messages_body, ServedFeatures.Feature.MESSAGES),
        SEND_TEXTS(Step.ACCESS, false, perms(TelephonyPermission.SEND_SMS),
            R.string.shell_feature_send_texts, R.string.shell_access_send_texts_body, ServedFeatures.Feature.SEND_TEXTS),
        CALL_HISTORY(Step.ACCESS, false, perms(TelephonyPermission.READ_CALL_LOG),
            R.string.shell_feature_call_history, R.string.shell_access_call_history_body, ServedFeatures.Feature.CALL_HISTORY),
        CONTACTS(Step.ACCESS, false, perms(TelephonyPermission.READ_CONTACTS),
            R.string.shell_feature_contacts, R.string.shell_access_contacts_body, ServedFeatures.Feature.CONTACTS),
        /** READ_PHONE_STATE also lets this phone list its SIM cards (DeviceStatus). */
        PLACE_CALLS(Step.ACCESS, false, perms(TelephonyPermission.CALL_PHONE, TelephonyPermission.READ_PHONE_STATE),
            R.string.shell_feature_place_calls, R.string.shell_access_place_calls_body, ServedFeatures.Feature.PLACE_CALLS),
    }

    enum class RowState { GRANTED, ASK, OPEN_SETTINGS }

    /**
     * Phone access for the SIM cards on Home: READ_PHONE_STATE alone, which DeviceStatus needs to list them (the
     * router's status then names them to the iPhone too). Not a checklist row: it serves no catalogue feature by itself
     * (placing calls needs CALL_PHONE, which only the Place calls row asks for).
     */
    val SIM_CARDS: List<String> = perms(TelephonyPermission.READ_PHONE_STATE)

    /** What Android reports about one permission, read by the activity. */
    data class Facts(
        val granted: (String) -> Boolean,
        /** An answer to one of the shell's requests refused it for good ([Refusals.forGood]; Android does not tell). */
        val refusedForGood: (String) -> Boolean,
        /** `shouldShowRequestPermissionRationale`. */
        val rationale: (String) -> Boolean,
    )

    fun items(step: Step): List<Item> = Item.entries.filter { it.step == step }

    fun state(item: Item, f: Facts): RowState = state(item.permissions, f)

    /** The state of one group of permissions asked together (a row, or [SIM_CARDS]). */
    fun state(permissions: List<String>, f: Facts): RowState {
        val missing = permissions.filterNot(f.granted)
        return when {
            missing.isEmpty() -> RowState.GRANTED
            missing.any { f.refusedForGood(it) && !f.rationale(it) } -> RowState.OPEN_SETTINGS
            else -> RowState.ASK
        }
    }

    /**
     * The one runtime request a step's Allow button makes: every missing permission of its rows that may still be asked.
     * Rows that need app settings are left out, so a permanent denial is never prompted again.
     */
    fun request(step: Step, f: Facts): List<String> = items(step)
        .filter { state(it, f) == RowState.ASK }
        .flatMap { item -> item.permissions.filterNot(f.granted) }

    /** One Allow for one row (the Access step and a feature's Fix): its missing permissions, or none. */
    fun request(item: Item, f: Facts): List<String> = request(item.permissions, f)

    /** One Allow for one group of permissions (a row, or [SIM_CARDS]): its missing permissions, or none. */
    fun request(permissions: List<String>, f: Facts): List<String> =
        if (state(permissions, f) == RowState.ASK) permissions.filterNot(f.granted) else emptyList()

    /**
     * What the shell keeps about refusals (in memory for the life of the process, never stored: ShellRefusals, review
     * SEC-R2-2), written only from the answer to one of its own requests: [once] came back denied with no rationale,
     * which may also be Back closing Android's question; [forGood] are refused for good.
     */
    data class Refusals(val once: Set<String> = emptySet(), val forGood: Set<String> = emptySet())

    /**
     * The refusals after one request's [answers] (name to granted). A permission is refused for good only when it came
     * back denied, Android offers no rationale after it ([rationaleNow]) and it had been denied before: Android offered a
     * rationale just before this request ([rationaleBefore]: the user had said no once) or an earlier answer already came
     * back denied with no rationale (it may have been refused for good before the shell asked). A first denied answer
     * with no rationale is only [Refusals.once]: Back closing the question also answers so on Android 11 and later. A
     * granted answer, or one Android may ask again, clears both.
     */
    fun afterAnswer(
        before: Refusals,
        answers: Map<String, Boolean>,
        rationaleBefore: Set<String>,
        rationaleNow: (String) -> Boolean,
    ): Refusals {
        val once = before.once.toMutableSet()
        val forGood = before.forGood.toMutableSet()
        for ((name, granted) in answers) {
            when {
                granted || rationaleNow(name) -> {
                    once -= name
                    forGood -= name
                }
                name in rationaleBefore || name in once || name in forGood -> {
                    once -= name
                    forGood += name
                }
                else -> once += name
            }
        }
        return Refusals(once, forGood)
    }

    /** Setup can go on from a step once its required rows are granted (the Access step has none). */
    fun requiredGranted(step: Step, granted: (String) -> Boolean): Boolean =
        items(step).filter { it.required }.all { item -> item.permissions.all(granted) }

    /** The row whose Allow fixes [feature] on the Home card, or null (a role or consent decides). */
    fun itemFor(feature: ServedFeatures.Feature): Item? = Item.entries.firstOrNull { it.feature == feature }

    private fun perms(vararg p: TelephonyPermission) = p.map { it.androidName }
}
