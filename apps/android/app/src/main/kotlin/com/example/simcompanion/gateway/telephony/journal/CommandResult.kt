package com.example.simcompanion.gateway.telephony.journal

import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.UncertainReason

/**
 * The answer to a sensitive command: the journal state of its operation id. WS-P's wire messages map this onto the
 * command result; [replayed] tells the peer that the id was known and nothing was executed again.
 */
data class CommandResult(
    val operationId: String,
    val kind: OperationKind,
    val state: OperationState,
    val refusal: Refusal? = null,
    val uncertain: UncertainReason? = null,
    val failure: Failure? = null,
    val callId: String? = null,
    val replayed: Boolean = false,
) {
    companion object {
        fun of(entry: JournalEntry, replayed: Boolean = false) = CommandResult(
            operationId = entry.key.operationId, kind = entry.key.kind, state = entry.state, refusal = entry.refusal,
            uncertain = entry.uncertain, failure = entry.failure, callId = entry.callId, replayed = replayed,
        )

        /** A refusal that is not journaled (intent mismatch, journal unavailable): the existing entry, if any, stays. */
        fun refusedUnjournaled(key: OperationKey, refusal: Refusal) =
            CommandResult(key.operationId, key.kind, OperationState.REFUSED, refusal = refusal)
    }
}

/** Who sent a command, which operation it is, and whether the link layer judged it fresh (spec §13 horizon). */
data class CommandContext(val peerId: String, val operationId: String, val fresh: Boolean = true)
