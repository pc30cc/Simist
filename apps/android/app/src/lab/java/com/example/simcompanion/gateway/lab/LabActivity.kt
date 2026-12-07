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
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The LAB-001 lab screen (lab flavor only). It connects to a shell-uid helper that the tester's computer has already
 * started over USB (it never launches the helper itself), then drives the read-only probe (H2) and the synthetic-phrase
 * self-test (H3/H4). The port and token are supplied by the tester's computer as intent extras
 * (`--ei sc_lab_port`, `--es sc_lab_token`) or typed in by hand. `--ez sc_lab_trim_backlog true` lets the helper's
 * capture backlog guard trim; without it the guard only measures (audio r2 U5 review round 1), so a run with and a run
 * without trimming can be compared.
 *
 * Every bridge action touches the loopback socket (connect, then the HELLO wait; START/STOP/PROBE writes), so it runs
 * on one background thread and posts its result to the screen (audio r2 U2): on the main thread Android refuses
 * network I/O, even to 127.0.0.1.
 */
class LabActivity : ComponentActivity() {
    companion object {
        const val EXTRA_PORT = "sc_lab_port"
        const val EXTRA_TOKEN = "sc_lab_token"
        const val EXTRA_TRIM_BACKLOG = "sc_lab_trim_backlog"
    }

    @Volatile private var bridge: HelperBridge? = null
    /** From [EXTRA_TRIM_BACKLOG] at launch; false (measure only) unless the tester's computer asks. */
    private var trimBacklog = false
    /** One thread, so actions run in the order tapped; never the main thread. */
    private val io: ExecutorService = Executors.newSingleThreadExecutor { r -> Thread(r, "lab-bridge-io") }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val initialPort = intent.getIntExtra(EXTRA_PORT, 0).takeIf { it > 0 }?.toString() ?: ""
        val initialToken = intent.getStringExtra(EXTRA_TOKEN) ?: ""
        trimBacklog = intent.getBooleanExtra(EXTRA_TRIM_BACKLOG, false)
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
        val b = bridge
        LabBridgeHolder.clear(b)
        // After a Connect still queued or running (it may set the holder again), never on the main thread.
        io.execute { LabBridgeHolder.clear(b); b?.close() }
        io.shutdown()
    }

    @androidx.compose.runtime.Composable
    private fun LabScreen(initialPort: String, initialToken: String) {
        var port by remember { mutableStateOf(initialPort) }
        var token by remember { mutableStateOf(initialToken) }
        var status by remember { mutableStateOf("LAB-001 — not connected") }
        var info by remember { mutableStateOf("") }
        var connecting by remember { mutableStateOf(false) }

        fun refresh() {
            val b = bridge
            status = "state: ${b?.state ?: LabCallAudioPort.State.DISCONNECTED}  hello: ${b?.hello ?: "—"}"
            info = b?.lastInfo?.toString(2) ?: ""
        }

        /** Runs [action] on the bridge thread, then shows [done] and the bridge's state on the screen. */
        fun onBridgeThread(done: String, action: () -> Unit) {
            runCatching {
                io.execute {
                    action()
                    runOnUiThread { refresh(); status = "$done — $status" }
                }
            }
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
                Button(enabled = !connecting, onClick = {
                    val p = port.toIntOrNull()
                    if (p == null || token.isBlank()) { status = "enter a port and token first"; return@Button }
                    val old = bridge
                    val b = HelperBridge(p, token.trim(), trimBacklog = trimBacklog)
                    b.onStateChange = { runOnUiThread { refresh() } }
                    bridge = b
                    connecting = true
                    status = "connecting…"
                    runCatching {
                        io.execute {
                            LabBridgeHolder.clear(old)
                            old?.close()
                            val ok = b.connect()
                            // The call media glue (WS-G) takes its call audio port from the connected bridge; setting it
                            // also offers MEDIA to a call that is already ACTIVE (audio r2 U2).
                            if (ok) LabBridgeHolder.set(b)
                            runOnUiThread {
                                connecting = false
                                refresh()
                                status = if (ok) "CONNECTED — $status" else "could not connect (is the helper running on USB?) — $status"
                            }
                        }
                    }.onFailure { connecting = false }
                }) { Text("Connect") }
                Button(onClick = { onBridgeThread("probe requested") { bridge?.probe() } }) { Text("Probe (H2)") }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Button(onClick = { onBridgeThread("self-test requested (H3/H4)") { bridge?.selfTest(4) } }) { Text("Self-test") }
                Button(onClick = { onBridgeThread("bridge start requested") { bridge?.start() } }) { Text("Start") }
                Button(onClick = { onBridgeThread("bridge stopped") { bridge?.stop() } }) { Text("Stop") }
            }
            Button(onClick = { refresh() }) { Text("Refresh") }

            Text(status, style = MaterialTheme.typography.bodyMedium)
            if (info.isNotBlank()) Text(info, style = MaterialTheme.typography.bodySmall, fontFamily = FontFamily.Monospace)
        }
    }
}
