package com.example.simcompanion.account

/**
 * The account client's log (ADR-0013 "Logging"). A line holds only enum values and numbers: there is no way to pass a
 * string into it, so a token, an email address, a password, an emailed link or a server message cannot reach the log.
 */
enum class AccountEvent {
    REQUEST, RETRY, LOGIN_OK, LOGIN_REFUSED, REFRESH_OK, REFRESH_REJECTED, REFRESH_FAILED, SESSION_ENDED, SIGNED_OUT,
    SIGN_OUT_SERVER_CONFIRMED, SIGN_OUT_SERVER_UNCONFIRMED, SIGNED_OUT_EVERYWHERE, COOLING_DOWN, STORE_UNREADABLE,
    SESSION_RESTORED, STORE_OTHER_SERVER, STORE_FAILED,
}

/** The API operation a line is about. */
enum class AccountOp {
    LEGAL, SIGNUP, VERIFY, VERIFY_RESEND, LOGIN, REFRESH, RESET_START, RESET_FINISH, ME, LOGOUT, LOGOUT_ALL,
    SESSION_REVOKE, DELETION, DELETION_CANCEL,
}

class AccountLogLine(
    val event: AccountEvent,
    val op: AccountOp? = null,
    val status: Int? = null,
    val attempt: Int? = null,
    val failure: TransportException.Kind? = null,
) {
    fun render(): String = buildString {
        append("event=").append(event.name)
        op?.let { append(" op=").append(it.name) }
        status?.let { append(" status=").append(it) }
        attempt?.let { append(" attempt=").append(it) }
        failure?.let { append(" failure=").append(it.name) }
    }

    override fun toString(): String = render()
}

fun interface AccountLogger {
    fun log(line: AccountLogLine)

    companion object {
        val NONE = AccountLogger { }
    }
}
