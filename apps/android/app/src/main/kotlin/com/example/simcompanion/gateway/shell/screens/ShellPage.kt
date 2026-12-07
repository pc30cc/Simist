package com.example.simcompanion.gateway.shell.screens

import androidx.annotation.DrawableRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.model.GatewaySetupFlow
import com.example.simcompanion.gateway.ui.components.SetupStepChip
import com.example.simcompanion.gateway.ui.components.ShellBackground
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/**
 * One page of the gateway shell: the Nightglass background behind the system bars, a top bar with Back (when [onBack]
 * is set) and [actions], an optional "Setup n of 5" chip, the large title (a heading for TalkBack), the scrolling
 * [content] and the [bottom] buttons. Insets: the safe drawing area (edge to edge; the bars stay transparent).
 */
@Composable
internal fun ShellPage(
    title: String,
    onBack: (() -> Unit)?,
    modifier: Modifier = Modifier,
    step: Int = 0,
    actions: @Composable RowScope.() -> Unit = {},
    bottom: (@Composable ColumnScope.() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit,
) {
    ShellBackground(modifier) {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = ShellSpace.rowMin).padding(horizontal = ShellSpace.grid),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                if (onBack != null) {
                    TopBarIcon(R.drawable.ic_shell_back, stringResource(R.string.shell_back), onBack)
                }
                Spacer(Modifier.weight(1f))
                actions()
            }
            Column(
                Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = ShellSpace.screenMargin),
                verticalArrangement = Arrangement.spacedBy(ShellSpace.cardGap),
            ) {
                if (step > 0) SetupStepChip(step, GatewaySetupFlow.NUMBERED)
                Text(
                    title,
                    style = MaterialTheme.typography.headlineMedium,
                    color = ShellColors.TextPrimary,
                    modifier = Modifier.semantics { heading() },
                )
                content()
                Spacer(Modifier.heightIn(min = ShellSpace.sectionGap))
            }
            if (bottom != null) {
                Column(
                    Modifier.fillMaxWidth().padding(horizontal = ShellSpace.screenMargin, vertical = ShellSpace.cardGap),
                    verticalArrangement = Arrangement.spacedBy(ShellSpace.cardGap),
                    content = bottom,
                )
            }
        }
    }
}

/**
 * A top bar action: a glyph with its label for TalkBack, a Material IconButton made 48 dp itself (its own container is
 * 40 dp inside a 48 dp touch area), so the button TalkBack and the tests see is the 48 dp target.
 */
@Composable
internal fun TopBarIcon(@DrawableRes icon: Int, label: String, onClick: () -> Unit) {
    IconButton(onClick = onClick, modifier = Modifier.size(ShellSpace.touchMin)) {
        Icon(painterResource(icon), contentDescription = label, tint = ShellColors.TextPrimary)
    }
}

/** Body text on the background (secondary colour). */
@Composable
internal fun BodyText(text: String, modifier: Modifier = Modifier) {
    Text(text, style = MaterialTheme.typography.bodyLarge, color = ShellColors.TextSecondary, modifier = modifier)
}

/** The "development preview" line on the shell's first pages (D21: not the final design). */
@Composable
internal fun PreviewNote() {
    Text(
        stringResource(R.string.shell_preview_note),
        style = MaterialTheme.typography.bodySmall,
        color = ShellColors.TextTertiary,
    )
}
