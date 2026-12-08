package com.example.simcompanion.gateway.telephony.ui

import android.annotation.SuppressLint
import android.app.role.RoleManager
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.telecom.TelecomManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import com.example.simcompanion.gateway.telephony.common.TelephonyRole
import com.example.simcompanion.gateway.telephony.telephonyGraph
import com.example.simcompanion.gateway.ui.theme.ShellType

/**
 * The dial pad the default-phone-app role requires (ACTION_DIAL, tel: links). Development UI: plain, no final design
 * (the final UI is gated, spec §07). A call dialed here is the phone user's own: it goes straight to Telecom, which
 * also routes emergency numbers (the remote executor never dials those).
 */
class DialerActivity : ComponentActivity() {
    private var number by mutableStateOf("")
    private var selectedSub by mutableStateOf<Int?>(null)
    private var message by mutableStateOf<String?>(null)
    private var refreshTick by mutableIntStateOf(0)

    private val requestRole = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { refreshTick++ }
    private val requestPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        refreshTick++
        telephonyGraph().deviceStatus.watch()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        takeNumber(intent)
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
        takeNumber(intent)
    }

    override fun onResume() {
        super.onResume()
        refreshTick++
    }

    private fun takeNumber(i: Intent?) {
        val d = i?.data ?: return
        if (d.scheme == "tel") number = d.schemeSpecificPart.orEmpty()
    }

    @androidx.compose.runtime.Composable
    private fun Screen() {
        val g = telephonyGraph()
        @Suppress("UNUSED_VARIABLE") val tick = refreshTick
        val status = g.deviceStatus.snapshot()
        Column(
            Modifier.safeDrawingPadding().padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Text(stringResource(R.string.telephony_dialer_title), style = MaterialTheme.typography.headlineSmall,
                modifier = Modifier.semantics { heading() })
            Text(stringResource(R.string.telephony_dev_notice), style = MaterialTheme.typography.bodySmall)
            val dialer = TelephonyRole.DIALER in status.rolesHeld
            Text(stringResource(if (dialer) R.string.telephony_role_dialer_held else R.string.telephony_role_dialer_not_held))
            if (!dialer) OutlinedButton(onClick = ::askRole) { Text(stringResource(R.string.telephony_role_request)) }
            val missing = TelephonyPermission.entries.filter { it !in status.permissionsGranted }
            if (missing.isNotEmpty()) {
                OutlinedButton(onClick = { requestPermissions.launch(missing.map { it.androidName }.toTypedArray()) }) {
                    Text(stringResource(R.string.telephony_permissions_grant, missing.size))
                }
            }
            OutlinedTextField(
                value = number, onValueChange = { number = it }, singleLine = true,
                label = { Text(stringResource(R.string.telephony_dialer_number_label)) },
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone),
                modifier = Modifier.fillMaxWidth(),
            )
            if (status.sims.size > 1) {
                for (sim in status.sims) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        RadioButton(selected = selectedSub == sim.subscriptionId, onClick = { selectedSub = sim.subscriptionId })
                        Text(sim.displayName ?: stringResource(R.string.telephony_sim_label, sim.slotIndex + 1))
                    }
                }
            }
            if (status.sims.isEmpty()) Text(stringResource(R.string.telephony_no_sim))
            Button(onClick = ::dial, enabled = number.any(Char::isDigit)) { Text(stringResource(R.string.telephony_dialer_call)) }
            message?.let { Text(it, color = MaterialTheme.colorScheme.error) }
        }
    }

    private fun askRole() {
        val rm = getSystemService(RoleManager::class.java) ?: return
        if (rm.isRoleAvailable(RoleManager.ROLE_DIALER)) requestRole.launch(rm.createRequestRoleIntent(RoleManager.ROLE_DIALER))
    }

    @SuppressLint("MissingPermission") // checked just before
    private fun dial() {
        val g = telephonyGraph()
        if (!g.access.granted(TelephonyPermission.CALL_PHONE)) {
            message = getString(R.string.telephony_permission_needed)
            return
        }
        val extras = Bundle()
        selectedSub?.let { g.sims.accountFor(it) }?.let { extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, it) }
        message = runCatching {
            getSystemService(TelecomManager::class.java)!!.placeCall(Uri.fromParts("tel", number.trim(), null), extras)
        }.fold({ null }, { getString(R.string.telephony_dial_failed) })
    }
}
