package com.example.simcompanion.gateway.shell.model

import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.link.LinkTestController
import com.example.simcompanion.protocol.LinkState
import com.example.simcompanion.protocol.PairingState

/**
 * What the gateway shell's Home hero says about the link to the iPhone (D17 preview, D21; docs/product/D17-UI-PLAN.md
 * section 9, COPY-RULES section 4). Pure: it reads [Inputs] taken from `LinkTestController.state`, its `pairingState`,
 * the Bluetooth adapter and the Bluetooth permissions; it starts, stops and logs nothing.
 *
 * "Linked to your iPhone" ([LINKED]) only for an LK1 session that is READY on the stored pairing's keys
 * (`Auth.NOISE_PAIRED_KEYS`) while the pairing is PAIRED: never for the LT1 echo test, debug fixture keys, an
 * unauthenticated debug session, or a READY left over from a stopped session. The word "encrypted" is not used (RA-001,
 * owner question).
 *
 * One state each, checked in this order: what must be fixed first comes first. Each has one action at most.
 */
enum class GatewayStatus(
    @StringRes val title: Int,
    @StringRes val detail: Int,
    /** The one action the hero offers, or null. */
    val action: Action?,
) {
    /** BLUETOOTH_ADVERTISE / BLUETOOTH_CONNECT are not granted: no link can start. */
    PERMISSIONS_NEEDED(R.string.shell_status_permissions_title, R.string.shell_status_permissions_detail, Action.ALLOW_NEARBY),

    /** The adapter is off (or the phone has none). */
    BLUETOOTH_OFF(R.string.shell_status_bluetooth_off_title, R.string.shell_status_bluetooth_off_detail, Action.TURN_ON_BLUETOOTH),

    /** A pairing window is open: the code is on screen (or was a moment ago). */
    PAIRING(R.string.shell_status_pairing_title, R.string.shell_status_pairing_detail, Action.SHOW_CODE),

    /** The stored trust could not be read and was cleared (REPAIR_REQUIRED): the iPhone must be paired again. */
    PAIR_AGAIN(R.string.shell_status_pair_again_title, R.string.shell_status_pair_again_detail, Action.PAIR),

    /** No iPhone is stored: never paired, forgotten (REVOKED), or the last code expired. */
    NOT_PAIRED(R.string.shell_status_not_paired_title, R.string.shell_status_not_paired_detail, Action.PAIR),

    /**
     * A development test holds Bluetooth: the LT1 echo test, or a session that does not use the stored pairing (debug
     * fixture keys, the unauthenticated debug opt-in). The shell does not stop it; the development screens do.
     */
    DEVELOPMENT_TEST(R.string.shell_status_dev_test_title, R.string.shell_status_dev_test_detail, Action.OPEN_DEVELOPMENT_SCREENS),

    /** Paired, but no session runs (never started, stopped, or failed to start). */
    LINK_OFF(R.string.shell_status_link_off_title, R.string.shell_status_link_off_detail, Action.TURN_ON_LINK),

    /** The paired session runs and is not READY yet (advertising, the iPhone connecting or reconnecting). */
    WAITING(R.string.shell_status_waiting_title, R.string.shell_status_waiting_detail, null),

    /** READY on the stored pairing's keys. */
    LINKED(R.string.shell_status_linked_title, R.string.shell_status_linked_detail, null),
    ;

    enum class Action(@StringRes val label: Int) {
        ALLOW_NEARBY(R.string.shell_allow),
        TURN_ON_BLUETOOTH(R.string.shell_bluetooth_turn_on),
        SHOW_CODE(R.string.shell_status_show_code),
        PAIR(R.string.shell_pair_button),
        OPEN_DEVELOPMENT_SCREENS(R.string.shell_settings_open_dev),
        TURN_ON_LINK(R.string.shell_status_turn_on_link),
    }

    /** What the status is read from; every field is a plain value, so the decision can be tested on the JVM. */
    data class Inputs(
        /** `LinkTestController.hasPermissions()`: BLUETOOTH_ADVERTISE and BLUETOOTH_CONNECT. */
        val bluetoothPermissions: Boolean,
        /** `BluetoothAdapter.isEnabled`; false without an adapter. */
        val bluetoothOn: Boolean,
        /** `GatewayPairing.ui.state` of `LinkTestController.pairing`; null when no pairing object exists yet. */
        val pairing: PairingState?,
        val link: LinkTestController.State,
    )

    companion object {
        /** Phases in which the controller's link thread runs (a start was accepted and not stopped or failed). */
        private val RUNNING = setOf(
            LinkTestController.Phase.STARTING, LinkTestController.Phase.ADVERTISING,
            LinkTestController.Phase.CONNECTED, LinkTestController.Phase.SUBSCRIBED,
        )

        fun of(i: Inputs): GatewayStatus {
            val link = i.link
            val running = link.phase in RUNNING
            // The LK1 session on the stored pairing's keys: the only session the iPhone's commands use (LinkTestController).
            val pairedSession = link.mode == LinkTestController.Mode.SESSION &&
                link.auth == LinkTestController.Auth.NOISE_PAIRED_KEYS
            return when {
                !i.bluetoothPermissions -> PERMISSIONS_NEEDED
                !i.bluetoothOn -> BLUETOOTH_OFF
                i.pairing == PairingState.PENDING_LOCAL_CONSENT -> PAIRING
                i.pairing == PairingState.REPAIR_REQUIRED -> PAIR_AGAIN
                i.pairing != PairingState.PAIRED -> NOT_PAIRED
                running && !pairedSession -> DEVELOPMENT_TEST
                !running -> LINK_OFF
                // linkState keeps its last value after a stop; only a running session's READY counts (checked above).
                link.linkState == LinkState.READY.name -> LINKED
                else -> WAITING
            }
        }
    }
}
