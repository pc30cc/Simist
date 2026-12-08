package com.example.simcompanion.gateway.shell.screens

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.LayoutDirection
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.ui.theme.ShellSurfaces

/** Where the build puts the repository's THIRD_PARTY_NOTICES (generated assets, developmentDebug only). */
internal const val LICENCES_ASSET = "licences/THIRD_PARTY_NOTICES.txt"

/**
 * Legal notices (owner, 2026-12-08: no "open-source" wording): the repository's THIRD_PARTY_NOTICES as the build copied
 * it, in English and left to right in every language (licence texts are not translated), as plain monospaced text on
 * the page. Without the asset (another variant) the page stays empty.
 */
@Composable
fun LicencesScreen(onBack: () -> Unit) {
    val context = LocalContext.current
    val text = remember {
        runCatching { context.assets.open(LICENCES_ASSET).bufferedReader().use { it.readText() } }.getOrDefault("")
    }
    ShellPage(title = stringResource(R.string.shell_settings_licences), onBack = onBack) {
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Text(
                text,
                style = MaterialTheme.typography.bodySmall.copy(fontFamily = FontFamily.Monospace),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * Diagnostics inside the shell: the shell's top bar with Back (D37: the same small Material 3 top app bar as every
 * shell page) over the existing development DiagnosticsScreen, which [content] draws unchanged under it, with its own
 * title as the page's heading (it scrolls itself, so this page does not; the insets the bar already keeps are consumed,
 * so its own Scaffold adds none twice).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DiagnosticsPage(onBack: () -> Unit, content: @Composable () -> Unit) {
    val page = ShellSurfaces.page(MaterialTheme.colorScheme)
    Scaffold(
        containerColor = page,
        topBar = {
            TopAppBar(
                title = {},
                navigationIcon = { TopBarIcon(R.drawable.ic_shell_back, stringResource(R.string.shell_back), onBack) },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = page),
            )
        },
    ) { padding ->
        Box(Modifier.fillMaxSize().padding(padding).consumeWindowInsets(padding)) { content() }
    }
}
