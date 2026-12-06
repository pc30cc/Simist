package com.example.simcompanion.gateway.shell.model

import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.protocol.v1.CatalogueFeature

/**
 * The catalogue features the gateway serves to the iPhone, as the shell's "What your iPhone can use" card shows them
 * (D17 preview, D21; docs/product/D17-UI-PLAN.md section 6). [from] is a pure mirror of `CommandRouter.features()`:
 * the same permission, role and consent checks, in the same order. ServedFeaturesParityTest builds the real router over
 * every combination of the inputs and requires both lists to be equal, so the card can never promise a feature the
 * router does not list.
 */
object ServedFeatures {
    /** What `CommandRouter.features()` lists for these grants (MESSAGES.md section 5.1). */
    fun from(granted: Set<TelephonyPermission>, holdsDialer: Boolean, ussdConsent: Boolean): List<CatalogueFeature> =
        buildList {
            if (TelephonyPermission.READ_SMS in granted) {
                add(CatalogueFeature.CATALOGUE_FEATURE_SMS_SYNC)
                add(CatalogueFeature.CATALOGUE_FEATURE_SMS_EVENTS)
            }
            if (TelephonyPermission.SEND_SMS in granted) add(CatalogueFeature.CATALOGUE_FEATURE_SMS_SEND)
            // SMS_MODIFY is never listed (the router never lists it: not journaled, the default SMS role is not taken).
            if (holdsDialer) {
                add(CatalogueFeature.CATALOGUE_FEATURE_CALL_EVENTS)
                add(CatalogueFeature.CATALOGUE_FEATURE_CALL_CONTROL)
            }
            if (TelephonyPermission.CALL_PHONE in granted) add(CatalogueFeature.CATALOGUE_FEATURE_CALL_DIAL)
            if (TelephonyPermission.READ_CONTACTS in granted) add(CatalogueFeature.CATALOGUE_FEATURE_CONTACTS_SYNC)
            if (TelephonyPermission.READ_CALL_LOG in granted) add(CatalogueFeature.CATALOGUE_FEATURE_CALL_LOG_SYNC)
            if (ussdConsent && TelephonyPermission.CALL_PHONE in granted) add(CatalogueFeature.CATALOGUE_FEATURE_USSD)
        }

    /** One row of the card per family the iPhone can use; [catalogue] is what the router must list for it to be shared. */
    enum class Feature(
        @StringRes val title: Int,
        val catalogue: Set<CatalogueFeature>,
        /** The permissions the router checks for it (none: a role or consent decides). */
        val permissions: Set<TelephonyPermission>,
    ) {
        MESSAGES(R.string.shell_feature_messages,
            setOf(CatalogueFeature.CATALOGUE_FEATURE_SMS_SYNC, CatalogueFeature.CATALOGUE_FEATURE_SMS_EVENTS),
            setOf(TelephonyPermission.READ_SMS)),
        SEND_TEXTS(R.string.shell_feature_send_texts, setOf(CatalogueFeature.CATALOGUE_FEATURE_SMS_SEND),
            setOf(TelephonyPermission.SEND_SMS)),
        CALL_HISTORY(R.string.shell_feature_call_history, setOf(CatalogueFeature.CATALOGUE_FEATURE_CALL_LOG_SYNC),
            setOf(TelephonyPermission.READ_CALL_LOG)),
        CONTACTS(R.string.shell_feature_contacts, setOf(CatalogueFeature.CATALOGUE_FEATURE_CONTACTS_SYNC),
            setOf(TelephonyPermission.READ_CONTACTS)),
        PLACE_CALLS(R.string.shell_feature_place_calls, setOf(CatalogueFeature.CATALOGUE_FEATURE_CALL_DIAL),
            setOf(TelephonyPermission.CALL_PHONE)),
        /** Needs the default phone app role (CALL_EVENTS and CALL_CONTROL). */
        ANSWER_AND_END_CALLS(R.string.shell_feature_answer_end,
            setOf(CatalogueFeature.CATALOGUE_FEATURE_CALL_EVENTS, CatalogueFeature.CATALOGUE_FEATURE_CALL_CONTROL), emptySet()),
        /** Needs its own consent (spec section 16), for which no screen exists: not offered yet. */
        USSD(R.string.shell_feature_ussd, setOf(CatalogueFeature.CATALOGUE_FEATURE_USSD), setOf(TelephonyPermission.CALL_PHONE)),
    }

    enum class State(@StringRes val label: Int) {
        /** The router lists every catalogue feature of the row. */
        SHARED(R.string.shell_feature_shared),
        /** A permission the router checks is missing; the row offers Fix (the missing permissions). */
        NEEDS_PERMISSION(R.string.shell_feature_needs_permission),
        /** The default phone app role is not held. */
        NEEDS_DEFAULT_PHONE_APP(R.string.shell_feature_needs_dialer),
        /** USSD: there is no consent screen yet (TelephonyGraph.ussdConsent stays false). */
        NOT_OFFERED_YET(R.string.shell_feature_not_offered),
    }

    data class Row(val feature: Feature, val state: State, val missing: Set<TelephonyPermission>)

    /** The card's rows, in [Feature] order; a row is SHARED exactly when [from] lists all of its catalogue features. */
    fun rows(granted: Set<TelephonyPermission>, holdsDialer: Boolean, ussdConsent: Boolean): List<Row> {
        val served = from(granted, holdsDialer, ussdConsent).toSet()
        return Feature.entries.map { f ->
            val missing = f.permissions - granted
            val state = when {
                served.containsAll(f.catalogue) -> State.SHARED
                f == Feature.USSD && !ussdConsent -> State.NOT_OFFERED_YET
                f == Feature.ANSWER_AND_END_CALLS -> State.NEEDS_DEFAULT_PHONE_APP
                else -> State.NEEDS_PERMISSION
            }
            Row(f, state, if (state == State.NEEDS_PERMISSION) missing else emptySet())
        }
    }
}
