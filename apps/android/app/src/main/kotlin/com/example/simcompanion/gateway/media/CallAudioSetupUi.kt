package com.example.simcompanion.gateway.media

import androidx.compose.runtime.Composable

/**
 * The call-audio route's screens, for a build that carries the route (WS-SELFADB S5-d; app/channels.properties =
 * selfadb, D40): the shell shows [HomeRow] in place of its "Not yet" call-audio row, and [Page] when that row is
 * opened. The main source set never sees the route itself (it lives in `:callaudio`, packed only into those channels),
 * so the flavor's [CallAudioPortSource.setupUi] supplies both; null in development, lab and plain product channels,
 * where the shell keeps its "Not yet" row (ShellAvailability.callAudio, G2-MEDIA open).
 */
interface CallAudioSetupUi {
    /** The call-audio row of Welcome and Home: the route's status in one line; [onOpen] opens [Page]. */
    @Composable
    fun HomeRow(onOpen: () -> Unit)

    /** Setup, status and the route's settings on one page; [onBack] leaves it. */
    @Composable
    fun Page(onBack: () -> Unit)
}
