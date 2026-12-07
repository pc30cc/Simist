package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.theme.ShellSpace
import com.example.simcompanion.gateway.ui.theme.ShellSurfaces

/**
 * One page of the gateway shell (D37: a standard Material 3 page, as Android's own apps and setup draw one): a
 * [Scaffold] edge to edge on the scheme's page surface, a small [TopAppBar] with Back (when [onBack] is set; the arrow
 * mirrors in right-to-left languages) and [actions], pinned, that takes a tone once the page scrolls under it; on a
 * numbered setup step a linear progress indicator under it ([GatewaySetupFlow.progress]) and the "Setup n of 5" label;
 * the page title as the headline at the top of the scrolling [content] (the page's one heading for TalkBack; the top
 * bar carries no title, so the title is never shown twice and wraps freely at any font size), and a bottom bar with the
 * page's buttons: [primary] at the end, [secondary] at the start, as Android's setup places Next and Skip. Insets: the
 * bars draw behind the status and navigation bars and keep their content out of them (safe drawing); the content
 * scrolls under both bars.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ShellPage(
    title: String,
    onBack: (() -> Unit)?,
    modifier: Modifier = Modifier,
    step: Int = 0,
    actions: @Composable RowScope.() -> Unit = {},
    primary: (@Composable () -> Unit)? = null,
    secondary: (@Composable () -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    val scheme = MaterialTheme.colorScheme
    val page = ShellSurfaces.page(scheme)
    val scroll = TopAppBarDefaults.pinnedScrollBehavior()
    Scaffold(
        modifier = modifier.nestedScroll(scroll.nestedScrollConnection),
        containerColor = page,
        topBar = {
            Column {
                TopAppBar(
                    title = {},
                    navigationIcon = {
                        if (onBack != null) TopBarIcon(R.drawable.ic_shell_back, stringResource(R.string.shell_back), onBack)
                    },
                    actions = actions,
                    colors = TopAppBarDefaults.topAppBarColors(
                        containerColor = page,
                        scrolledContainerColor = ShellSurfaces.scrolledBar(scheme),
                    ),
                    scrollBehavior = scroll,
                )
                GatewaySetupFlow.progress(step)?.let { fraction ->
                    // The label below says the same in words; the bar itself is not read out a second time.
                    LinearProgressIndicator(
                        progress = { fraction },
                        modifier = Modifier.fillMaxWidth().padding(horizontal = ShellSpace.margin).clearAndSetSemantics {},
                    )
                }
            }
        },
        bottomBar = { if (primary != null || secondary != null) ShellBottomBar(page, primary, secondary) },
    ) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .consumeWindowInsets(padding)
                .verticalScroll(rememberScrollState())
                .padding(padding)
                .padding(horizontal = ShellSpace.margin, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            if (step > 0) StepLabel(step)
            Text(
                title,
                style = MaterialTheme.typography.headlineMedium,
                color = scheme.onSurface,
                modifier = Modifier.semantics { heading() },
            )
            content()
            Spacer(Modifier.height(8.dp))
        }
    }
}

/**
 * The page's buttons at the bottom, above the navigation bar: [secondary] at the start and [primary] at the end (both
 * at the end side when there is only one), each with at most half the row, so a long label wraps instead of pushing the
 * other button off the screen.
 */
@Composable
private fun ShellBottomBar(color: Color, primary: (@Composable () -> Unit)?, secondary: (@Composable () -> Unit)?) {
    Surface(color = color) {
        Row(
            Modifier
                .fillMaxWidth()
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal))
                .padding(horizontal = ShellSpace.margin, vertical = 12.dp),
            horizontalArrangement = if (secondary != null && primary != null) Arrangement.SpaceBetween else Arrangement.End,
            verticalAlignment = Alignment.CenterVertically,
        ) {
            secondary?.let { Box(Modifier.weight(1f, fill = false)) { it() } }
            primary?.let { Box(Modifier.weight(1f, fill = false)) { it() } }
        }
    }
}

/**
 * "Setup 1 of 5" (our wording, COPY-RULES section 9) above the title. TalkBack reads it as a value (its state
 * description), not as a heading or a button. The numbers follow the locale's digits (the string's %1$d and %2$d are
 * formatted in the resources' locale).
 */
@Composable
private fun StepLabel(number: Int) {
    val label = stringResource(R.string.shell_setup_step, number, GatewaySetupFlow.NUMBERED)
    Text(
        label,
        style = MaterialTheme.typography.labelLarge,
        color = MaterialTheme.colorScheme.primary,
        modifier = Modifier.clearAndSetSemantics { stateDescription = label },
    )
}

/**
 * A top bar action: a glyph with its label for TalkBack, a Material IconButton made 48 dp itself (its own container is
 * 40 dp inside a 48 dp touch area), so the button TalkBack and the tests see is the 48 dp target. The bar's own content
 * colour tints it.
 */
@Composable
internal fun TopBarIcon(@DrawableRes icon: Int, label: String, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = Modifier.size(ShellSpace.touchMin)) {
        Icon(painterResource(icon), contentDescription = label)
    }
}

/** Body text on the page (the scheme's secondary text colour). */
@Composable
internal fun BodyText(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MaterialTheme.typography.bodyLarge, color = MaterialTheme.colorScheme.onSurfaceVariant, modifier = modifier)
}

/** The "development preview" line on the shell's first pages (D21: not the final design). */
@Composable
internal fun PreviewNote() {
    Text(
        stringResource(R.string.shell_preview_note),
        style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}
