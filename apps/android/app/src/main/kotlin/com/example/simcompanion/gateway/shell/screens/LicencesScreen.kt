package com.example.simcompanion.gateway.shell.screens

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.LayoutDirection
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.components.ShellBackground
import com.example.simcompanion.gateway.ui.components.ShellCard
import com.example.simcompanion.gateway.ui.theme.ShellColors
import com.example.simcompanion.gateway.ui.theme.ShellSpace

/** Where the build puts the repository's THIRD_PARTY_NOTICES (generated assets, developmentDebug only). */
internal const val LICENCES_ASSET = "licences/THIRD_PARTY_NOTICES.txt"

/**
 * Open-source licences: the repository's THIRD_PARTY_NOTICES as the build copied it, in English and left to right in
 * every language (licence texts are not translated). Without the asset (another variant) the page stays empty.
 */
@Composable
fun LicencesScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val text = remember {
        runCatching { context.assets.open(LICENCES_ASSET).bufferedReader().use { it.readText() } }.getOrDefault("")
    }
    ShellPage(title = stringResource(R.string.shell_settings_licences), onBack = onBack) {
        ShellCard {
            CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
                Text(
                    text,
                    style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                    color = ShellColors.TextSecondary,
                )
            }
        }
    }
}

/**
 * Diagnostics inside the shell: a top bar with Back and the title over the existing development DiagnosticsScreen,
 * which [content] draws unchanged (it scrolls itself, so this page does not).
 */
@Composable
fun DiagnosticsPage(onBack: () -> Unit, content: @Composable () -> Unit) {
    ShellBackground {
        Column(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing)) {
            Row(
                Modifier.fillMaxWidth().heightIn(min = ShellSpace.rowMin).padding(horizontal = ShellSpace.grid),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                TopBarIcon(R.drawable.ic_shell_back, stringResource(R.string.shell_back), onBack)
                Text(
                    stringResource(R.string.shell_settings_diagnostics),
                    style = MaterialTheme.typography.titleLarge,
                    color = ShellColors.TextPrimary,
                    modifier = Modifier.semantics { heading() },
                )
            }
            Box(Modifier.weight(1f).fillMaxWidth()) { content() }
        }
    }
}
