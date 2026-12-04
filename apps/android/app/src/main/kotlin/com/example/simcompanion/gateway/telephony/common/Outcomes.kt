package com.example.simcompanion.gateway.telephony.common

/**
 * Why the gateway refused a command without crossing the side-effect boundary (spec §13 step 4). A refused command
 * had no effect on the phone or the network.
 */
enum class Refusal {
    /** The app does not hold the Android role the operation needs (default phone app, default SMS app). */
    ROLE_NOT_HELD,
    /** A runtime permission the operation needs is not granted. */
    PERMISSION_MISSING,
    /** The command names a call this process does not know (never "the only call there is"). */
    UNKNOWN_CALL,
    /** The command names a call that has ended: it must not touch a later call. */
    CALL_ENDED,
    /** The call's current state or capabilities do not offer this action. */
    ACTION_NOT_SUPPORTED,
    INVALID_ARGUMENT,
    /** The requested SIM is not active (no silent switch to another paid line, spec §16 "Dual SIM"). */
    SIM_UNAVAILABLE,
    /** Several SIMs are active, no default is set and the command named none. */
    SIM_REQUIRED,
    /** An emergency number: the remote executor never dials it; use the phone's native emergency flow (spec §16). */
    EMERGENCY_NUMBER,
    /** Whether the number is an emergency number could not be checked: refused rather than guessed. */
    EMERGENCY_CHECK_UNAVAILABLE,
    /** A star/hash service code sent as a number to dial: service codes go through the USSD route only. */
    SERVICE_CODE,
    /** A USSD request that is not a service code. */
    NOT_A_SERVICE_CODE,
    /** The caller judged the command too old for its retry horizon (spec §13 "Reject old commands"). */
    STALE_COMMAND,
    /** Same operation id, different intent: a protocol violation, nothing executed (spec §13). */
    INTENT_MISMATCH,
    /** The capability needs a separate consent that has not been given (USSD, spec §16). */
    CONSENT_REQUIRED,
    /** The phone has no telephony service for this (no telephony feature, radio unavailable). */
    TELEPHONY_UNAVAILABLE,
    /** The operation journal cannot be written: no sensitive command runs without duplicate protection. */
    JOURNAL_UNAVAILABLE,
}

/** Why an outcome is unknown: the side effect may or may not have happened, so nothing is repeated automatically. */
enum class UncertainReason {
    /** The process ended between "about to submit" and the platform's answer. */
    INTERRUPTED_DURING_SUBMIT,
    /** The phone restarted while the operation waited for its result callbacks. */
    REBOOTED_BEFORE_RESULT,
    /** No result was observed before the deadline. */
    NO_RESULT_BEFORE_DEADLINE,
    /** The platform threw an unexpected error during submission. */
    PLATFORM_ERROR_DURING_SUBMIT,
}

/** Where a definite failure happened. */
enum class FailurePhase {
    /** The platform refused the request before it was submitted (nothing was sent or dialed). */
    NOT_SUBMITTED,
    /** The SMS sent callback reported an error for at least one segment. */
    SEND,
    /** The SMS delivery report said the message was not delivered. */
    DELIVERY,
    /** The platform answered with a failure (USSD failure code, call ended instead of the expected state). */
    PLATFORM,
    /** The operation was accepted but the process ended before submission; it was not submitted. */
    INTERRUPTED_BEFORE_SUBMIT,
}

data class Failure(val phase: FailurePhase, val code: Int? = null)
