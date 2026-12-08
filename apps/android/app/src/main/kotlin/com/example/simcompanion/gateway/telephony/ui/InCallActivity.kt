package com.example.simcompanion.gateway.telephony.ui

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.telephony.calls.CallAction
import com.example.simcompanion.gateway.telephony.calls.CallCommand
import com.example.simcompanion.gateway.telephony.calls.CallDirection
import com.example.simcompanion.gateway.telephony.calls.CallNotifications
import com.example.simcompanion.gateway.telephony.calls.CallObserver
import com.example.simcompanion.gateway.telephony.calls.CallScreenRules
import com.example.simcompanion.gateway.telephony.calls.CallSnapshot
import com.example.simcompanion.gateway.telephony.calls.CallState
import com.example.simcompanion.gateway.telephony.telephonyGraph
import com.example.simcompanion.gateway.ui.theme.ShellType

/**
 * The in-call screen the default-phone-app role requires (InCallService with IN_CALL_SERVICE_UI). Development UI:
 * plain, final design gated. Buttons are the actions the call offers now; they act locally (the person holding the
 * gateway phone), not through the companion's journal.
 */
class InCallActivity : ComponentActivity() {
    private var calls by mutableStateOf<List<CallSnapshot>>(emptyList())
    private var refusal by mutableStateOf<String?>(null)
    private val observer = CallObserver { runOnUiThread { reload() } }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handle(intent)
        setContent {
            MaterialTheme(
                colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme(),
                // The shell's type scale: Vazirmatn and taller lines in Persian, taller lines in Arabic (ShellType).
                typography = ShellType.forLanguage(LocalConfiguration.current.locales[0].language),
            ) {
                Surface(modifier = Modifier.fillMaxSize()) { Screen() }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    override fun onStart() {
        super.onStart()
        telephonyGraph().callRegistry.addObserver(observer)
        reload()
    }

    override fun onStop() {
        telephonyGraph().callRegistry.removeObserver(observer)
        super.onStop()
    }

    private fun handle(i: Intent?) {
        if (i?.action == CallNotifications.ACTION_ANSWER) {
            i.getStringExtra(CallNotifications.EXTRA_CALL_ID)?.let { act(CallCommand.Answer(it)) }
        }
    }

    private fun reload() {
        calls = CallScreenRules.live(telephonyGraph().callRegistry.list())
    }

    private fun act(cmd: CallCommand) {
        refusal = telephonyGraph().callCommands.local(cmd)?.name
        reload()
    }

    @Composable
    private fun Screen() {
        Column(
            Modifier.safeDrawingPadding().padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(stringResource(R.string.telephony_in_call_title), style = MaterialTheme.typography.headlineSmall,
                modifier = Modifier.semantics { heading() })
            Text(stringResource(R.string.telephony_dev_notice), style = MaterialTheme.typography.bodySmall)
            if (calls.isEmpty()) Text(stringResource(R.string.telephony_no_calls))
            val main = CallScreenRules.main(calls)
            for (c in listOfNotNull(main) + calls.filter { it.callId != main?.callId }) CallCard(c)
            refusal?.let { Text(stringResource(R.string.telephony_refused, it), color = MaterialTheme.colorScheme.error) }
        }
    }

    @Composable
    private fun CallCard(c: CallSnapshot) {
        Card {
            Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(c.number ?: stringResource(R.string.telephony_unknown_caller), style = MaterialTheme.typography.titleMedium)
                Text(stringResource(if (c.direction == CallDirection.INCOMING) R.string.telephony_direction_in
                    else R.string.telephony_direction_out) + " · " + stateLabel(c.state))
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    if (CallAction.ANSWER in c.supportedActions) Button(onClick = { act(CallCommand.Answer(c.callId)) }) {
                        Text(stringResource(R.string.telephony_call_answer))
                    }
                    if (CallAction.REJECT in c.supportedActions) OutlinedButton(onClick = { act(CallCommand.Reject(c.callId)) }) {
                        Text(stringResource(R.string.telephony_call_decline))
                    }
                    if (CallAction.HOLD in c.supportedActions) OutlinedButton(onClick = { act(CallCommand.Hold(c.callId)) }) {
                        Text(stringResource(R.string.telephony_call_hold))
                    }
                    if (CallAction.UNHOLD in c.supportedActions) OutlinedButton(onClick = { act(CallCommand.Unhold(c.callId)) }) {
                        Text(stringResource(R.string.telephony_call_unhold))
                    }
                    if (CallAction.END in c.supportedActions && c.state != CallState.RINGING_IN) {
                        Button(onClick = { act(CallCommand.End(c.callId)) }) { Text(stringResource(R.string.telephony_call_end)) }
                    }
                }
                if (CallAction.DTMF in c.supportedActions) {
                    FlowRow(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        for (d in "123456789*0#") OutlinedButton(onClick = { act(CallCommand.Dtmf(c.callId, d)) }) { Text(d.toString()) }
                    }
                }
            }
        }
    }

    @Composable
    private fun stateLabel(s: CallState): String = stringResource(when (s) {
        CallState.RINGING_IN -> R.string.telephony_state_ringing
        CallState.DIALING -> R.string.telephony_state_dialing
        CallState.CONNECTING -> R.string.telephony_state_connecting
        CallState.ACTIVE -> R.string.telephony_state_active
        CallState.HELD -> R.string.telephony_state_held
        CallState.ENDING, CallState.ENDED, CallState.FAILED -> R.string.telephony_state_ended
        CallState.STATE_UNKNOWN -> R.string.telephony_state_unknown
    })
}
