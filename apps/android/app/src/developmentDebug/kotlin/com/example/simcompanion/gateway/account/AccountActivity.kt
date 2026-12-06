package com.example.simcompanion.gateway.account

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.ui.Modifier

/**
 * Customer sign-in, development debug builds only (D21, D24 item 9; ADR-0013, PROPOSED). Not exported: only the
 * gateway's own development screens open it, and it reads no launch extras. The development screens stay the launch
 * default; sign-in unlocks nothing yet. Recents shows no thumbnail of it (an email address, sessions).
 */
class AccountActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setRecentsScreenshotEnabled(false)
        val controller = AccountController.get(AccountGraph.get(applicationContext))
        setContent {
            MaterialTheme(colorScheme = if (isSystemInDarkTheme()) darkColorScheme() else lightColorScheme()) {
                Surface(modifier = Modifier.fillMaxSize()) {
                    Box(modifier = Modifier.fillMaxSize().safeDrawingPadding()) {
                        AccountRoot(controller)
                    }
                }
            }
        }
    }
}
