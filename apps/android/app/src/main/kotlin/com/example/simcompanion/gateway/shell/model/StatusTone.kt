package com.example.simcompanion.gateway.shell.model

/**
 * How the gateway shell marks a state (D37; docs/product/ANDROID-MATERIAL-SHELL.md): which Material 3 colour role
 * carries it. Material 3 has no success or warning colours, so the shell uses the scheme's own roles: primary for what
 * works, secondary for what is under way, tertiary for what needs the person's attention, error for what failed, and
 * the neutral on-surface-variant for the rest (`ui/components/ShellTone.kt` turns a tone into colours). Never colour
 * alone: every state also has its symbol and its words (spec section 21). Pure, so the mapping is tested on the JVM
 * (StatusToneTest); the tones are those of the D28 preview's status pills.
 */
enum class StatusTone {
    /** Works, shared, allowed, linked. */
    POSITIVE,

    /** Under way or in testing. */
    INFO,

    /** Nothing to do yet, or not set. */
    NEUTRAL,

    /** Needs the person's attention, or not offered yet. */
    ATTENTION,

    /** Failed. */
    ERROR,
    ;

    companion object {
        /** The Home hero's tone for each link status. */
        fun of(status: GatewayStatus): StatusTone = when (status) {
            GatewayStatus.PERMISSIONS_NEEDED, GatewayStatus.BLUETOOTH_OFF, GatewayStatus.PAIR_AGAIN, GatewayStatus.LINK_OFF ->
                ATTENTION
            GatewayStatus.PAIRING, GatewayStatus.PAIRING_VERIFYING, GatewayStatus.DEVELOPMENT_TEST, GatewayStatus.WAITING -> INFO
            GatewayStatus.NOT_PAIRED -> NEUTRAL
            GatewayStatus.LINK_FAILED -> ERROR
            GatewayStatus.LINKED -> POSITIVE
        }

        /** A feature row of "What your iPhone can use". */
        fun of(state: ServedFeatures.State): StatusTone = when (state) {
            ServedFeatures.State.SHARED -> POSITIVE
            ServedFeatures.State.NEEDS_PERMISSION, ServedFeatures.State.NEEDS_DEFAULT_PHONE_APP -> NEUTRAL
            ServedFeatures.State.NOT_OFFERED_YET -> ATTENTION
        }

        /** Works, In testing, Not yet (COPY-RULES section 3). */
        fun of(availability: ShellAvailability.Availability): StatusTone = when (availability) {
            ShellAvailability.Availability.AVAILABLE -> POSITIVE
            ShellAvailability.Availability.IN_TESTING -> INFO
            ShellAvailability.Availability.NOT_YET -> ATTENTION
        }

        /** A permission row: allowed, may be asked, or refused for good (app settings). */
        fun of(row: PermissionChecklist.RowState): StatusTone = when (row) {
            PermissionChecklist.RowState.GRANTED -> POSITIVE
            PermissionChecklist.RowState.ASK -> NEUTRAL
            PermissionChecklist.RowState.OPEN_SETTINGS -> ATTENTION
        }
    }
}
