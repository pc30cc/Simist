package com.example.simcompanion.gateway.account

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.example.simcompanion.account.AccountError
import com.example.simcompanion.account.ServiceEndpoint
import com.example.simcompanion.account.TransportException
import com.example.simcompanion.account.VerifyResult
import com.example.simcompanion.gateway.R
import kotlinx.coroutines.delay

/**
 * The account screens of a development debug build (ADR-0013). Typed fields use `remember`, not `rememberSaveable`:
 * a password or pasted link is never written into the saved instance state.
 */
@Composable
fun AccountRoot(c: AccountController) {
    Column(
        modifier = Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Text(stringResource(R.string.account_title), style = MaterialTheme.typography.headlineSmall, modifier = Modifier.semantics { heading() })
        Text(stringResource(R.string.account_draft_note), style = MaterialTheme.typography.bodySmall)
        ServerLine(c)
        c.notice?.let { NoticeCard(it) }
        if (c.busy) Text(stringResource(R.string.account_busy), style = MaterialTheme.typography.bodySmall)
        when (c.screen) {
            AccountScreen.SIGN_IN -> SignIn(c)
            AccountScreen.SIGN_UP -> SignUp(c)
            AccountScreen.VERIFY -> Verify(c)
            AccountScreen.FORGOT -> Forgot(c)
            AccountScreen.ACCOUNT -> Account(c)
            AccountScreen.DEV_SERVER -> DevServer(c)
        }
    }
}

@Composable
private fun ServerLine(c: AccountController) {
    val e = c.endpoint
    val text = when {
        e == null -> stringResource(R.string.account_not_configured)
        e.isDevelopmentOverride -> stringResource(R.string.account_dev_server_banner, e.origin)
        else -> stringResource(R.string.account_build_server, e.origin)
    }
    Text(text, style = MaterialTheme.typography.bodySmall, color = if (e?.isDevelopmentOverride == true) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun EmailField(value: String, onChange: (String) -> Unit) = OutlinedTextField(
    value = value,
    onValueChange = onChange,
    label = { Text(stringResource(R.string.account_email)) },
    singleLine = true,
    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email, autoCorrectEnabled = false),
    modifier = Modifier.fillMaxWidth(),
)

@Composable
private fun PasswordField(value: String, label: Int, onChange: (String) -> Unit) = OutlinedTextField(
    value = value,
    onValueChange = onChange,
    label = { Text(stringResource(label)) },
    singleLine = true,
    visualTransformation = PasswordVisualTransformation(),
    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false),
    modifier = Modifier.fillMaxWidth(),
)

@Composable
private fun LinkField(value: String, onChange: (String) -> Unit) = OutlinedTextField(
    value = value,
    onValueChange = onChange,
    label = { Text(stringResource(R.string.account_link)) },
    singleLine = true,
    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
    modifier = Modifier.fillMaxWidth(),
)

@Composable
private fun SignIn(c: AccountController) {
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    EmailField(email) { email = it }
    PasswordField(password, R.string.account_password) { password = it }
    Button(onClick = { c.signIn(email, password) }, enabled = !c.busy, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.account_sign_in))
    }
    TextButton(onClick = { c.show(AccountScreen.FORGOT) }) { Text(stringResource(R.string.account_forgot)) }
    TextButton(onClick = { c.show(AccountScreen.SIGN_UP) }) { Text(stringResource(R.string.account_create)) }
    TextButton(onClick = { c.pendingEmail = email.trim(); c.show(AccountScreen.VERIFY) }) { Text(stringResource(R.string.account_have_link)) }
    TextButton(onClick = { c.show(AccountScreen.DEV_SERVER) }) { Text(stringResource(R.string.account_dev_open)) }
}

@Composable
private fun SignUp(c: AccountController) {
    var email by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    val legal = c.legal
    // Accepting is for these versions only: new versions (after a sign-up refused for old ones) need a new tick.
    var accepted by remember(legal) { mutableStateOf(false) }
    val locale = if (LocalConfiguration.current.locales[0].language == "fa") "fa" else "en"
    LaunchedEffect(c.endpoint) { c.loadLegal() }
    EmailField(email) { email = it }
    PasswordField(password, R.string.account_new_password) { password = it }
    if (legal == null) {
        Text(stringResource(R.string.account_legal_loading), style = MaterialTheme.typography.bodySmall)
        OutlinedButton(onClick = { c.loadLegal() }, enabled = !c.busy) { Text(stringResource(R.string.account_legal_retry)) }
    } else {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Checkbox(checked = accepted, onCheckedChange = { accepted = it })
            Text(stringResource(R.string.account_accept_legal, legal.termsVersion, legal.privacyVersion))
        }
    }
    Button(
        onClick = { c.signUp(email, password, locale) },
        enabled = !c.busy && legal != null && accepted,
        modifier = Modifier.fillMaxWidth(),
    ) { Text(stringResource(R.string.account_create)) }
    TextButton(onClick = { c.show(AccountScreen.SIGN_IN) }) { Text(stringResource(R.string.account_back)) }
}

/** Seconds left of a local wait, counted down once a second while the screen shows. */
@Composable
private fun countdown(key: String, read: () -> Long): Long {
    var left by remember(key) { mutableLongStateOf(read()) }
    LaunchedEffect(key) {
        while (true) {
            left = read()
            delay(1_000)
        }
    }
    return left
}

@Composable
private fun Verify(c: AccountController) {
    var email by remember { mutableStateOf(c.pendingEmail) }
    var link by remember { mutableStateOf("") }
    val wait = countdown(email + c.busy) { c.resendWaitSeconds(email) }
    Text(stringResource(R.string.account_verify_title), style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
    Text(stringResource(R.string.account_verify_body))
    EmailField(email) { email = it }
    LinkField(link) { link = it }
    Button(onClick = { c.verify(link) }, enabled = !c.busy && link.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.account_verify))
    }
    OutlinedButton(onClick = { c.resend(email) }, enabled = !c.busy && wait == 0L, modifier = Modifier.fillMaxWidth()) {
        Text(if (wait > 0) stringResource(R.string.account_resend_wait, wait) else stringResource(R.string.account_resend))
    }
    TextButton(onClick = { c.show(if (c.signedIn) AccountScreen.ACCOUNT else AccountScreen.SIGN_IN) }) { Text(stringResource(R.string.account_back)) }
}

@Composable
private fun Forgot(c: AccountController) {
    var email by remember { mutableStateOf("") }
    var link by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    val wait = countdown(email + c.busy) { c.resetWaitSeconds(email) }
    Text(stringResource(R.string.account_forgot_title), style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
    Text(stringResource(R.string.account_forgot_body))
    EmailField(email) { email = it }
    OutlinedButton(onClick = { c.startReset(email) }, enabled = !c.busy && wait == 0L, modifier = Modifier.fillMaxWidth()) {
        Text(if (wait > 0) stringResource(R.string.account_resend_wait, wait) else stringResource(R.string.account_send_reset))
    }
    LinkField(link) { link = it }
    PasswordField(password, R.string.account_new_password) { password = it }
    Button(onClick = { c.finishReset(link, password) }, enabled = !c.busy && link.isNotBlank(), modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.account_set_password))
    }
    TextButton(onClick = { c.show(AccountScreen.SIGN_IN) }) { Text(stringResource(R.string.account_back)) }
}

@Composable
private fun Account(c: AccountController) {
    var deletePassword by remember { mutableStateOf("") }
    val o = c.overview
    if (o == null) {
        OutlinedButton(onClick = { c.loadOverview() }, enabled = !c.busy) { Text(stringResource(R.string.account_refresh)) }
    } else {
        val a = o.account
        Text(stringResource(R.string.account_signed_in_as, a.email), style = MaterialTheme.typography.titleMedium)
        Text(stringResource(if (a.emailVerified) R.string.account_verified_yes else R.string.account_verified_no))
        if (!a.emailVerified) {
            TextButton(onClick = { c.pendingEmail = a.email; c.show(AccountScreen.VERIFY) }) { Text(stringResource(R.string.account_verify_title)) }
        }
        Text(stringResource(if (o.entitled) R.string.account_entitled_yes else R.string.account_entitled_no))
        Text(stringResource(R.string.account_gates_nothing), style = MaterialTheme.typography.bodySmall)
        if (a.deletionRequested) {
            Text(stringResource(R.string.account_deletion_due, a.deletionDueAt ?: "?"), color = MaterialTheme.colorScheme.error)
            OutlinedButton(onClick = { c.cancelDeletion() }, enabled = !c.busy) { Text(stringResource(R.string.account_cancel_deletion)) }
        }
        Text(stringResource(R.string.account_sessions), style = MaterialTheme.typography.titleSmall, modifier = Modifier.semantics { heading() })
        o.sessions.forEach { s ->
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        if (s.current) stringResource(R.string.account_session_this) else stringResource(R.string.account_session_kind, s.kind),
                        style = MaterialTheme.typography.bodyMedium,
                    )
                    Text(stringResource(R.string.account_session_times, s.createdAt, s.lastSeenAt), style = MaterialTheme.typography.bodySmall)
                    if (s.userAgent.isNotBlank()) Text(s.userAgent, style = MaterialTheme.typography.bodySmall)
                    if (!s.current) {
                        TextButton(onClick = { c.revokeSession(s.id) }, enabled = !c.busy) { Text(stringResource(R.string.account_session_end)) }
                    }
                }
            }
        }
        OutlinedButton(onClick = { c.loadOverview() }, enabled = !c.busy) { Text(stringResource(R.string.account_refresh)) }
    }
    Button(onClick = { c.signOut() }, enabled = !c.busy, modifier = Modifier.fillMaxWidth()) { Text(stringResource(R.string.account_sign_out)) }
    OutlinedButton(onClick = { c.signOutEverywhere() }, enabled = !c.busy, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.account_sign_out_everywhere))
    }
    if (o != null && !o.account.deletionRequested) {
        Text(stringResource(R.string.account_delete), style = MaterialTheme.typography.titleSmall, modifier = Modifier.semantics { heading() })
        Text(stringResource(R.string.account_delete_body), style = MaterialTheme.typography.bodySmall)
        PasswordField(deletePassword, R.string.account_password) { deletePassword = it }
        OutlinedButton(
            onClick = { c.requestDeletion(deletePassword); deletePassword = "" },
            enabled = !c.busy && deletePassword.isNotEmpty(),
            modifier = Modifier.fillMaxWidth(),
        ) { Text(stringResource(R.string.account_delete_confirm)) }
    }
}

@Composable
private fun DevServer(c: AccountController) {
    val saved = remember { c.devServer.read() }
    var url by remember { mutableStateOf(saved.url) }
    var enabled by remember { mutableStateOf(saved.enabled) }
    Text(stringResource(R.string.account_dev_title), style = MaterialTheme.typography.titleMedium, modifier = Modifier.semantics { heading() })
    Text(stringResource(R.string.account_dev_body))
    val configured = remember { ServiceEndpoint.configured() }
    Text(
        if (configured == null) stringResource(R.string.account_build_server_none)
        else stringResource(R.string.account_build_server, configured.origin),
        style = MaterialTheme.typography.bodySmall,
    )
    OutlinedTextField(
        value = url,
        onValueChange = { url = it },
        label = { Text(stringResource(R.string.account_dev_url)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false),
        modifier = Modifier.fillMaxWidth(),
        enabled = !c.signedIn,
    )
    Row(verticalAlignment = Alignment.CenterVertically) {
        Switch(checked = enabled, onCheckedChange = { enabled = it }, enabled = !c.signedIn)
        Text(stringResource(R.string.account_dev_use), modifier = Modifier.padding(start = 8.dp))
    }
    if (c.signedIn) Text(stringResource(R.string.account_dev_signed_in), color = MaterialTheme.colorScheme.error)
    Button(onClick = { c.saveDevServer(url, enabled) }, enabled = !c.busy && !c.signedIn, modifier = Modifier.fillMaxWidth()) {
        Text(stringResource(R.string.account_dev_save))
    }
    TextButton(onClick = { c.show(if (c.signedIn) AccountScreen.ACCOUNT else AccountScreen.SIGN_IN) }) { Text(stringResource(R.string.account_back)) }
}

@Composable
private fun NoticeCard(n: Notice) {
    val error = n is Notice.Failed || n == Notice.DevServerInvalid || n == Notice.PasswordRule || n == Notice.EmailRule ||
        n == Notice.StorageFailed || n == Notice.LegalChanged
    Card(modifier = Modifier.fillMaxWidth()) {
        Text(
            noticeText(n),
            modifier = Modifier.padding(12.dp),
            color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
        )
    }
}

@Composable
private fun noticeText(n: Notice): String = when (n) {
    Notice.SignUpSent -> stringResource(R.string.account_signup_sent)
    Notice.ResendSent -> stringResource(R.string.account_resend_sent)
    is Notice.Verified -> stringResource(if (n.result == VerifyResult.EMAIL_CHANGED) R.string.account_email_changed else R.string.account_verified)
    Notice.ResetSent -> stringResource(R.string.account_reset_sent)
    Notice.ResetDone -> stringResource(R.string.account_reset_done)
    is Notice.SignedOut -> stringResource(if (n.serverConfirmed) R.string.account_signed_out else R.string.account_signed_out_unconfirmed)
    Notice.SignedOutEverywhere -> stringResource(R.string.account_signed_out_everywhere)
    Notice.SessionRevoked -> stringResource(R.string.account_session_ended_other)
    is Notice.DeletionRequested -> stringResource(R.string.account_deletion_due, n.dueAt)
    Notice.DeletionCancelled -> stringResource(R.string.account_deletion_cancelled)
    Notice.DevServerSaved -> stringResource(R.string.account_dev_saved)
    Notice.DevServerInvalid -> stringResource(R.string.account_dev_invalid)
    Notice.PasswordRule -> stringResource(R.string.account_err_password_rule)
    Notice.EmailRule -> stringResource(R.string.account_err_email_rule)
    Notice.StorageFailed -> stringResource(R.string.account_err_local)
    Notice.LegalChanged -> stringResource(R.string.account_legal_changed)
    is Notice.Failed -> errorText(n.error)
}

@Composable
private fun errorText(e: AccountError): String = when (e) {
    AccountError.WrongCredentialsOrLocked -> stringResource(R.string.account_err_wrong_credentials)
    AccountError.EmailNotVerified -> stringResource(R.string.account_err_not_verified)
    is AccountError.RateLimited ->
        e.retryAfterSeconds?.let { stringResource(R.string.account_err_rate_limited, it) } ?: stringResource(R.string.account_err_rate_limited_plain)
    is AccountError.CoolingDown -> stringResource(R.string.account_err_cooling, e.waitSeconds)
    is AccountError.Invalid -> e.field?.let { stringResource(R.string.account_err_invalid, it) } ?: stringResource(R.string.account_err_invalid_plain)
    AccountError.LinkInvalid -> stringResource(R.string.account_err_link)
    AccountError.Conflict -> stringResource(R.string.account_err_conflict)
    AccountError.Unauthenticated, AccountError.SessionEnded -> stringResource(R.string.account_err_session_ended)
    AccountError.NotSignedIn -> stringResource(R.string.account_err_not_signed_in)
    AccountError.NotConfigured -> stringResource(R.string.account_not_configured)
    is AccountError.Network -> when (e.kind) {
        TransportException.Kind.TIMEOUT -> stringResource(R.string.account_err_timeout)
        TransportException.Kind.TLS -> stringResource(R.string.account_err_tls)
        else -> stringResource(if (e.sent) R.string.account_err_network_maybe_sent else R.string.account_err_network)
    }
    is AccountError.Server -> stringResource(R.string.account_err_server, e.status)
    is AccountError.Refused -> stringResource(R.string.account_err_refused, e.status)
}
