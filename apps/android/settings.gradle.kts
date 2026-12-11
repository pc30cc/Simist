pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "sim-companion-android"

// Pure JVM modules: build and test on any host with a JDK (no Android SDK needed).
include(":protocol")
include(":core")
// BAT-1 battery-run tooling (docs/lab/BAT-1-design.md 3.5): the gateway's debug history; `debugImplementation` only.
include(":synthrun")
// Kotlin binding of the Rust secure-session spike (ADR-0005 candidate A, PROPOSED). Its tests build
// the host library with cargo first; nothing else depends on it yet.
include(":securesession")
// WS-SELFADB S2: the gateway's on-device ADB pairing + connect client (protocol only; host-tested with the real adb).
include(":selfadb")

// The Android application needs an Android SDK. It is included only when one is
// configured, and scripts/build-android.sh FAILS (exit 3) instead of silently skipping
// when it is missing. Never report the app as built from a run that excluded it.
val sdkDir: String? = run {
    val local = file("local.properties")
    val fromLocal = if (local.exists()) {
        local.readLines().firstOrNull { it.startsWith("sdk.dir=") }?.substringAfter("sdk.dir=")
    } else null
    fromLocal ?: System.getenv("ANDROID_HOME") ?: System.getenv("ANDROID_SDK_ROOT")
}
if (sdkDir != null && file(sdkDir).isDirectory) {
    include(":app")
    // LAB-001 shell-uid call-audio helper (ADR-0006 R9, docs/lab/LAB-001-*). An Android library whose classes run as
    // the shell uid via app_process; it is packed only into the `.lab` flavor of :app. Needs the Android SDK like :app.
    include(":labhelper")
    // WS-SELFADB S3 (D39): the PRODUCT call-audio helper, started by the app over its own paired adb connection and
    // speaking :selfadb's HelperWire on stdin/stdout. Packed only into the product flavour chosen in S5.
    include(":prodhelper")
    // WS-SELFADB S5 (D40): the product call-audio feature over the self-ADB route (Android side of :selfadb, the lifecycle
    // service, the route's manifest entries). Packed only into the product channels app/channels.properties marks
    // `selfadb`; never development or lab (scripts/check-lab-isolation.sh).
    include(":callaudio")
    // WS-SELFADB S7 device probe: a debug-only test app (never shipped, not part of :app) that runs :selfadb and
    // :prodhelper on the gateway under `am instrument` from USB adb (docs/lab/CALL-AUDIO-2-product-route.md §13).
    include(":selfadbprobe")
} else {
    logger.warn("ANDROID SDK NOT FOUND: ':app' is excluded from this build (Android app build BLOCKED).")
}
