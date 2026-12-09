// WS-SELFADB S7 device probe (docs/lab/CALL-AUDIO-2-product-route.md §12/§13). A DEBUG-ONLY test app, never shipped and
// never part of :app: it runs the S2/S3 code (:selfadb pairing + connect client, :prodhelper's helper started from
// this APK) on the gateway as an ordinary app uid, driven over USB adb by `am instrument` (self-instrumentation, so the
// process is not frozen while Settings shows the pairing dialog and results come back on the adb command's output).
// It answers the device-only questions the host tests cannot: Conscrypt's exporter with adb's NUL label, NsdManager
// discovery, loopback reachability, our client against the real adbd, app_process from base.apk as shell, the
// WRITE_SECURE_SETTINGS re-enable and the Wi-Fi-loss event order. Release is disabled; nothing here reaches a store.
plugins {
    alias(libs.plugins.android.application)
}

android {
    namespace = "com.example.simcompanion.selfadbprobe"
    compileSdk = 37
    compileSdkMinor = 2

    defaultConfig {
        applicationId = "com.example.simcompanion.selfadbprobe"
        // 34: NsdManager.registerServiceInfoCallback / NsdServiceInfo.hostAddresses (the gateway under test is SDK 37).
        minSdk = 34
        // The product will target 37 (Play rules move on); the probe targets it so Android 17's local-network rules
        // apply to it exactly as they will to the product.
        targetSdk = 37
        versionCode = 1
        versionName = "probe-1"
    }
    lint {
        abortOnError = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

// Debug only: a release variant of a test tool must not exist.
androidComponents {
    beforeVariants(selector().withBuildType("release")) { it.enable = false }
}

dependencies {
    implementation(project(":selfadb"))
    implementation(project(":prodhelper"))
}
