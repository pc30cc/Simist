package com.example.simcompanion.gateway.callaudio

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.example.simcompanion.callaudio.CallAudioRuntime
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.media.CallAudioSetupUi
import com.example.simcompanion.gateway.shell.model.StatusTone
import com.example.simcompanion.gateway.shell.screens.BodyText
import com.example.simcompanion.gateway.shell.screens.ShellPage
import com.example.simcompanion.gateway.ui.components.SectionHeader
import com.example.simcompanion.gateway.ui.components.ShellButton
import com.example.simcompanion.gateway.ui.components.ShellButtonStyle
import com.example.simcompanion.gateway.ui.components.ShellGroup
import com.example.simcompanion.gateway.ui.components.ShellRow
import com.example.simcompanion.gateway.ui.components.StatusLabel
import com.example.simcompanion.selfadb.enable.EnableGuide

/**
 * The call-audio screens of a build that carries the route (WS-SELFADB S5-d; [CallAudioSetupUi]): the row on Welcome
 * and Home, and the page it opens, over the process's route ([RouteModel]). Both hold the route while shown, so it
 * connects while the person looks at it (and while the link service runs, which holds it too).
 */
object CallAudioShellUi : CallAudioSetupUi {
    @Composable
    override fun HomeRow(onOpen: () -> Unit) {
        val context = LocalContext.current
        val model = remember { RouteModel(context) }
        CallAudioRow(model, onOpen)
    }

    @Composable
    override fun Page(onBack: () -> Unit) {
        val context = LocalContext.current
        val model = remember { RouteModel(context) }
        // The system's permission dialog; what follows it (the notification, then Settings) runs whatever the answer.
        var afterAsk by remember { mutableStateOf<(() -> Unit)?>(null) }
        val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
            afterAsk?.invoke()
            afterAsk = null
        }
        CallAudioPage(model, onBack) { permissions, then ->
            afterAsk = then
            ask.launch(permissions.toTypedArray())
        }
    }
}

/** Holds the route while shown and follows its state; the switches are read again whenever the screen comes back. */
@Composable
private fun rememberRouteState(model: CallAudioPageModel): Pair<CallAudioRuntime.Snapshot, EnableGuide.SetupFacts> {
    var snapshot by remember(model) { mutableStateOf(model.snapshot) }
    var resumes by remember(model) { mutableIntStateOf(0) }
    DisposableEffect(model) {
        val hold = model.hold()
        val watch = model.observe { snapshot = it }
        onDispose {
            watch.close()
            hold.close()
        }
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event -> if (event == Lifecycle.Event.ON_RESUME) resumes++ }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
    val facts = remember(snapshot, resumes) { model.facts() }
    return snapshot to facts
}

/**
 * The call-audio row (Welcome and Home): the title, the "In testing" pill, the status in one line, and the whole row
 * opens the page. Never "Works": G2-MEDIA is open (COPY-RULES section 11).
 */
@Composable
internal fun CallAudioRow(model: CallAudioPageModel, onOpen: () -> Unit) {
    val (snapshot, _) = rememberRouteState(model)
    val status = CallAudioSetupPresenter.status(snapshot.card)
    ShellGroup(1) { _, shapes ->
        ShellRow(
            title = stringResource(R.string.callaudio_title),
            shapes = shapes,
            icon = R.drawable.ic_shell_speaker,
            onClick = onOpen,
        ) {
            StatusLabel(stringResource(CallAudioSetupPresenter.pill), StatusTone.INFO)
            Text(
                stringResource(status.title),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
        }
    }
}

/**
 * The call-audio page: before any pairing, what the route is and what it uses (the disclosure, with Continue), then the
 * checklist and the one next step (each button opens a Settings page; the person turns the switches on), the pairing
 * code box and the notification that takes the code; once paired, the status, the switch that turns Wireless debugging
 * back on after a restart, and Forget pairing (with a confirmation). "How call audio works" stays at the bottom.
 */
@Composable
internal fun CallAudioPage(
    model: CallAudioPageModel,
    onBack: () -> Unit,
    /** Shows the system's dialog for these permissions, then runs the second argument (granted or not). */
    askPermissions: (List<String>, () -> Unit) -> Unit,
) {
    val (snapshot, facts) = rememberRouteState(model)
    val status = CallAudioSetupPresenter.status(snapshot.card)
    val step = CallAudioSetupPresenter.step(facts)
    var understood by rememberSaveable { mutableStateOf(false) }
    val showDisclosureFirst = step != null && !understood
    ShellPage(
        title = stringResource(R.string.callaudio_title),
        onBack = onBack,
        primary = if (showDisclosureFirst) {
            { ShellButton(stringResource(R.string.callaudio_continue), { understood = true }) }
        } else {
            null
        },
    ) {
        StatusCard(status)
        if (showDisclosureFirst) {
            Disclosure()
            return@ShellPage
        }
        if (step != null) {
            // At the pairing step the code box comes first: in a split-screen half beside Settings, it is what shows.
            if (step.codeEntry) {
                NextStep(model, step, askPermissions)
                Checklist(facts)
            } else {
                Checklist(facts)
                NextStep(model, step, askPermissions)
            }
        } else {
            // Wireless debugging is off and 2Tell may not turn it on: the person's own step, on the same page as setup.
            if (status == CallAudioSetupPresenter.Status.OFF_AFTER_RESTART) {
                val action = CallAudioSetupPresenter.Action.OPEN_DEVELOPER_OPTIONS
                ShellButton(stringResource(action.label), { model.open(action.target) }, style = ShellButtonStyle.TONAL)
            }
            AutoReEnable(model, snapshot)
            ForgetPairing(model)
        }
        Disclosure()
    }
}

@Composable
private fun StatusCard(status: CallAudioSetupPresenter.Status) {
    ShellGroup(1) { _, shapes ->
        ShellRow(
            title = stringResource(status.title),
            shapes = shapes,
            icon = R.drawable.ic_shell_speaker,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        ) {
            StatusLabel(stringResource(CallAudioSetupPresenter.pill), StatusTone.INFO)
            Text(
                stringResource(status.body),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Text(
                stringResource(R.string.callaudio_testing_note),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun Checklist(facts: EnableGuide.SetupFacts) {
    val rows = CallAudioSetupPresenter.checklist(facts)
    SectionHeader(stringResource(R.string.callaudio_checklist_header))
    ShellGroup(rows.size) { i, shapes ->
        val row = rows[i]
        ShellRow(stringResource(row.title), shapes) {
            StatusLabel(
                stringResource(CallAudioSetupPresenter.checklistState(row.status)),
                CallAudioSetupPresenter.checklistTone(row.status),
            )
        }
    }
}

@Composable
private fun NextStep(
    model: CallAudioPageModel,
    step: CallAudioSetupPresenter.Step,
    askPermissions: (List<String>, () -> Unit) -> Unit,
) {
    var message by remember { mutableStateOf<Int?>(null) }
    var noNotification by remember { mutableStateOf(false) }
    // The pairing step's button opens Settings beside this page (split screen) and arms the fallback: if Settings covers
    // the page instead (this page stops: the phone had no split screen for it), the code's notification goes up, so the
    // code can be typed over Settings. Not before: on phones that close the pairing code when the notification shade
    // opens, that path fails (S7 F4). Once per press.
    var armed by rememberSaveable { mutableStateOf(false) }
    if (step.codeEntry) {
        val lifecycle = LocalLifecycleOwner.current.lifecycle
        DisposableEffect(lifecycle) {
            val observer = LifecycleEventObserver { _, event ->
                if (event == Lifecycle.Event.ON_STOP && armed) {
                    armed = false
                    noNotification = !model.showCodeNotification()
                }
            }
            lifecycle.addObserver(observer)
            onDispose { lifecycle.removeObserver(observer) }
        }
    }
    SectionHeader(stringResource(R.string.callaudio_next_header))
    ShellGroup(1) { _, shapes ->
        ShellRow(stringResource(step.title), shapes, supporting = stringResource(step.body)) {
            step.action?.let { action ->
                ShellButton(
                    stringResource(action.label),
                    onClick = {
                        // At the pairing step Android first asks for what pairing needs and is not granted yet (S7
                        // F1/F2); then Settings opens beside this page, with the notification armed as the fallback.
                        val go: () -> Unit = {
                            if (action.beside) {
                                armed = step.codeEntry
                                model.openBeside(action.target)
                            } else {
                                model.open(action.target)
                            }
                        }
                        val missing = if (step.codeEntry) model.missingPermissions() else emptyList()
                        if (missing.isEmpty()) go() else askPermissions(missing) { go() }
                    },
                    style = ShellButtonStyle.TONAL,
                )
            }
        }
    }
    if (step.codeEntry) {
        if (noNotification) BodyText(stringResource(R.string.callaudio_no_notification))
        CodeEntry(model) { message = it }
    }
    message?.let { m ->
        Text(
            stringResource(m),
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.error,
            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        )
    }
}

/**
 * The page's own code box, the main way to type the code (S7 F4): with Settings beside 2Tell (split screen, or 2Tell as
 * a pop-up window over Settings), the pairing screen stays open while the code is typed here.
 */
@Composable
private fun CodeEntry(model: CallAudioPageModel, onMessage: (Int?) -> Unit) {
    var typed by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val code = CallAudioSetupPresenter.code(typed)
    BodyText(stringResource(R.string.callaudio_code_split_screen))
    OutlinedTextField(
        value = typed,
        onValueChange = { v -> typed = v.filter { it in '0'..'9' }.take(6) },
        label = { Text(stringResource(R.string.callaudio_code_label)) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.NumberPassword),
        modifier = Modifier.fillMaxWidth(),
    )
    ShellButton(
        stringResource(R.string.callaudio_pair),
        onClick = {
            val c = code ?: return@ShellButton
            busy = true
            onMessage(null)
            model.pair(c) { result ->
                busy = false
                val m = CallAudioSetupPresenter.pairMessage(result)
                onMessage(m)
                if (m == null) typed = ""
            }
        },
        enabled = code != null && !busy,
    )
}

@Composable
private fun AutoReEnable(model: CallAudioPageModel, snapshot: CallAudioRuntime.Snapshot) {
    SectionHeader(stringResource(R.string.callaudio_settings_header))
    ShellGroup(1) { _, shapes ->
        ShellRow(
            stringResource(R.string.callaudio_auto_title),
            shapes,
            supporting = stringResource(CallAudioSetupPresenter.autoReEnableNote(snapshot)),
        ) {
            Row(
                Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.End,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Switch(checked = snapshot.autoReEnable, onCheckedChange = { model.setAutoReEnable(it) })
            }
        }
    }
}

@Composable
private fun ForgetPairing(model: CallAudioPageModel) {
    var asking by remember { mutableStateOf(false) }
    ShellButton(
        stringResource(R.string.callaudio_forget),
        onClick = { asking = true },
        style = ShellButtonStyle.DESTRUCTIVE,
    )
    if (asking) {
        AlertDialog(
            onDismissRequest = { asking = false },
            title = { Text(stringResource(R.string.callaudio_forget_confirm_title)) },
            text = { Text(stringResource(R.string.callaudio_forget_confirm_body)) },
            confirmButton = {
                TextButton(onClick = {
                    asking = false
                    model.unpair()
                }) { Text(stringResource(R.string.callaudio_forget_confirm)) }
            },
            dismissButton = {
                TextButton(onClick = { asking = false }) { Text(stringResource(R.string.callaudio_cancel)) }
            },
        )
    }
}

/** What the route is, what it uses and what it does not do (the disclosure; COPY-RULES section 11). */
@Composable
private fun Disclosure() {
    val items = listOf(
        R.string.callaudio_how_helper,
        R.string.callaudio_how_local,
        R.string.callaudio_how_switch,
        R.string.callaudio_how_paired_devices,
    )
    SectionHeader(stringResource(R.string.callaudio_how_header))
    ShellGroup(items.size) { i, shapes -> ShellRow(stringResource(items[i]), shapes) }
}
