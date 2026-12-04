package com.example.simcompanion.gateway.lab

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp

/**
 * The LAB-001 lab screen (lab flavor only). It connects to a shell-uid helper that the tester's computer has already
 * started over USB (it never launches the helper itself), then drives the read-only probe (H2) and the synthetic-phrase
 * self-test (H3/H4). The port and token are supplied by the tester's computer as intent extras
 * (`--ei sc_lab_port`, `--es sc_lab_token`) or typed in by hand.
 */
class LabActivity : ComponentActivity() {
    companion object {
        const val EXTRA_PORT = "sc_lab_port"
        const val EXTRA_TOKEN = "sc_lab_token"
    }

    private var bridge: HelperBridge? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val initialPort = intent.getIntExtra(EXTRA_PORT, 0).takeIf { it > 0 }?.toString() ?: ""
        val initialToken = intent.getStringExtra(EXTRA_TOKEN) ?: ""
        setContent {
            MaterialTheme {
                Surface(Modifier.fillMaxSize()) {
                    LabScreen(initialPort, initialToken)
                }
            }
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        LabBridgeHolder.clear(bridge)
        bridge?.close()
    }

    @androidx.compose.runtime.Composable
    private fun LabScreen(initialPort: String, initialToken: String) {
        var port by remember { mutableStateOf(initialPort) }
        var token by remember { mutableStateOf(initialToken) }
        var status by remember { mutableStateOf("LAB-001 — not connected") }
        var info by remember { mutableStateOf("") }

        fun refresh() {
            val b = bridge
            status = "state: ${b?.state ?: LabCallAudioPort.State.DISCONNECTED}  hello: ${b?.hello ?: "—"}"
            info = b?.lastInfo?.toString(2) ?: ""
        }

        Column(
            Modifier.fillMaxSize().padding(16.dp).verticalScroll(rememberScrollState()),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text("SIM Companion — Call-audio lab (LAB-001)", style = MaterialTheme.typography.titleMedium)
            Text(
                "Research build, isolated from production (D04). The helper is started from your computer over USB; " +
                    "enter the port and token it printed, or pass them as intent extras.",
                style = MaterialTheme.typography.bodySmall,
            )
            OutlinedTextField(port, { port = it }, label = { Text("helper port (127.0.0.1)") })
            OutlinedTextField(token, { token = it }, label = { Text("one-shot token") })

            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = {
                    val p = port.toIntOrNull()
                    if (p == null || token.isBlank()) { status = "enter a port and token first"; return@Button }
                    LabBridgeHolder.clear(bridge)
                    bridge?.close()
                    val b = HelperBridge(p, token.trim())
                    b.onStateChange = { refresh() }
                    bridge = b
                    val ok = b.connect()
                    // The call media glue (WS-G) takes its call audio port from the connected bridge.
                    if (ok) LabBridgeHolder.set(b)
                    status = if (ok) "connected" else "could not connect (is the helper running on USB?)"
                    refresh()
                }) { Text("Connect") }
                Button(onClick = { bridge?.probe(); status = "probe requested"; }) { Text("Probe (H2)") }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { bridge?.selfTest(4); status = "self-test requested (H3/H4)"; }) { Text("Self-test") }
                Button(onClick = { bridge?.start(); status = "bridge start requested"; refresh() }) { Text("Start") }
                Button(onClick = { bridge?.stop(); status = "bridge stopped"; refresh() }) { Text("Stop") }
            }
            Button(onClick = { refresh() }) { Text("Refresh") }

            Text(status, style = MaterialTheme.typography.bodyMedium)
            if (info.isNotBlank()) Text(info, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
        }
    }
}
