package com.example.simcompanion.gateway.shell.model

import androidx.annotation.StringRes
import com.example.simcompanion.gateway.R

/**
 * What the gateway shell offers today and what it shows as "Not yet" (D17 preview, D21; docs/product/COPY-RULES.md
 * sections 3 and 5). Constant on purpose: an entry changes only together with the gate or decision named on it, in the
 * same commit as its test (ShellAvailabilityTest).
 */
object ShellAvailability {
    enum class Availability(@StringRes val pill: Int) {
        AVAILABLE(R.string.shell_pill_works),
        IN_TESTING(R.string.shell_pill_in_testing),
        NOT_YET(R.string.shell_pill_not_yet),
    }

    /**
     * Call audio through the iPhone: not available while G2-MEDIA is open (docs/GATES.md). Calls the iPhone starts use
     * this phone's own earpiece or speaker. No toggle, and no copy that suggests otherwise (CLAUDE.md, spec section 15).
     */
    val callAudio: Availability = Availability.NOT_YET

    /**
     * Messages, call history, contacts and calls through the link: G2-CONTROL is not decided (docs/GATES.md). SIM-CONTROL-1 ran
     * SMS and call commands from the iPhone's development screens in one configuration only; these screens have not run on a
     * phone.
     */
    val messagesAndCalls: Availability = Availability.IN_TESTING

    /** Pairing and the link while the app is open on both phones (G1 passed; the background is G2-LIFECYCLE). */
    val pairingAndLink: Availability = Availability.AVAILABLE

    /** USSD needs its own consent screen (spec section 16), which is not built: TelephonyGraph.ussdConsent stays false. */
    val ussd: Availability = Availability.NOT_YET

    /**
     * Asking for the default phone app role from the shell waits for the owner (owner question: it makes the development
     * in-call screen this phone's call screen). Until then the development dial pad (DialerActivity) has the request.
     */
    val defaultPhoneAppRequest: Availability = Availability.NOT_YET
}
