// LAB-001 shell-uid call-audio helper (ADR-0006 R9, docs/lab/LAB-001-debugging-assisted-call-audio.md).
//
// This module's classes run as the **shell uid** (uid 2000), launched by the TESTER'S COMPUTER with
//   adb shell CLASSPATH=<lab apk> app_process / com.example.simcompanion.lab.helper.HelperMain serve <port> <token> <appUid>
// There is no self-ADB here: this module never turns debugging on and never pairs with the phone's own adbd
// (LAB-001 "Forbidden"; docs/product/2tell-old-comparison.md section 3). The helper is only ever started from a cable.
//
// It is packaged as a normal Android library and ends up inside the `.lab` APK's dex so `app_process` can load it off
// the APK's CLASSPATH. scripts/check-lab-isolation.sh enforces that none of it (and none of the hidden-API names it
// reaches by reflection) ever reaches the `development`/production variants.
//
// Adapted from Tether 1.3.3 (MIT, d1f97d3; same code as 2tell-old b5998b5): android/helper/build.gradle.kts.
// Applied by id (no version): the Android Gradle plugin is already on the build classpath from :app
// (com.android.application, same artifact). AGP 9 has built-in Kotlin support, so no Kotlin plugin is applied here —
// exactly as :app does it. This avoids adding aliases to gradle/libs.versions.toml, which this workstream does not own.
plugins {
    id("com.android.library")
}

android {
    namespace = "com.example.simcompanion.lab.helper"
    compileSdk = 37
    compileSdkMinor = 2
    defaultConfig { minSdk = 33 }
    // app_process loads the dex directly; nothing is "installed", so release/debug build types are irrelevant. Lint's
    // NewApi check fires on the hidden telephony-audio APIs reached by reflection; that is the whole point of the lab.
    lint {
        abortOnError = false
        disable += "NewApi"
    }
    testOptions { unitTests.isReturnDefaultValues = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    // org.json is provided by the Android platform at run time (app_process has it); compileOnly keeps it out of the
    // library and the test stub (unitTests.isReturnDefaultValues) answers it in host tests that do not touch it.
    compileOnly("org.json:json:20250517")
    testImplementation("junit:junit:4.13.2")             // EPL-1.0
    testImplementation("org.json:json:20250517")         // JSON (public domain) — host tests of the pure classes
}
