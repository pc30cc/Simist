package com.example.simcompanion.callaudio

import com.example.simcompanion.selfadb.helper.HelperLaunch

/**
 * The self-ADB call-audio route as packed into this build (WS-SELFADB S5). Its presence in an APK is what
 * app/channels.properties decides per channel; the app reaches it only from src/productSelfadb.
 */
object SelfAdbRoute {
    /** The helper's process name as `ps` shows it (never a name that hides what it is). */
    const val HELPER_NICE_NAME: String = HelperLaunch.NICE_NAME

    /** The class app_process starts off the APK; kept by consumer-rules.pro. */
    const val HELPER_MAIN_CLASS: String = HelperLaunch.MAIN_CLASS
}
