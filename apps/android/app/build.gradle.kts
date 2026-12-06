// Android gateway app — diagnostics shell (WP-A04) plus the development-only BLE link test (B03).
// Telephony adapters (WS-T, C01/C02) exist under gateway/telephony but are not wired to the link yet; no audio code
// path exists. Capability rows report NOT_IMPLEMENTED/UNAVAILABLE honestly.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

android {
    // PLACEHOLDER identifiers (com.example.*): intentionally non-registrable until owner
    // decision D01 (brand/package). Do not change without ADR-0003 follow-up.
    namespace = "com.example.simcompanion.gateway"
    compileSdk = 37
    // Compose BOM 2026.12.00 (androidx.compose 1.13.1) requires compileSdk >= 37.1 (AAR metadata);
    // 37.2 is the latest stable platform (sdkmanager list, 2026-12-04). Does not change targetSdk.
    compileSdkMinor = 2

    defaultConfig {
        applicationId = "com.example.simcompanion.gateway"
        minSdk = 33        // provisional minimum (spec §05)
        targetSdk = 36     // Play requirement since 2026-08-31 (see docs/SOURCES.md); 37 deferred, see RISKS R-ANDROID17-OTP
        versionCode = 1
        versionName = "0.0.1-p00"
        // The unauthenticated BLE link test (LT1, LINK.md section 8) exists only in development builds.
        buildConfigField("boolean", "LINK_TEST_ENABLED", "false")
        // Customer account service address (ADR-0013, PROPOSED; D24 item 9): a build setting because the domain can
        // change (D24). HTTPS origin only, e.g. -Psimcompanion.accountBaseUrl=https://account.example.com; empty by
        // default, and then the account screens send nothing anywhere. Only development debug builds contain the
        // account client (developmentDebugImplementation below); other builds carry the field and never read it.
        buildConfigField("String", "ACCOUNT_BASE_URL", "\"${accountBaseUrl()}\"")
    }

    // Distribution channels (spec §25). Only `development` exists in P00; store flavors
    // (bazaar, myket, googleplay, direct) are DEFERRED until their work packages start, so no
    // billing SDK or placeholder adapter is compiled into any artifact.
    flavorDimensions += "channel"
    productFlavors {
        create("development") {
            dimension = "channel"
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            buildConfigField("boolean", "LINK_TEST_ENABLED", "true")
        }
        // LAB-001 only (ADR-0006 R9, D04): a separate, isolated flavor for the debugging-assisted call-audio
        // investigation on the owner's test phones. Its own application-id suffix (.lab) so it installs beside the
        // development build; debug signing only (the `lab` + `release` variant is disabled below — no release, never a
        // store build). src/lab/** holds the helper bridge (connect-only, no self-ADB) and the lab screen; the
        // :labhelper classes are packed in through labImplementation so app_process can load them off the APK.
        create("lab") {
            dimension = "channel"
            applicationIdSuffix = ".lab"
            versionNameSuffix = "-lab"
            // The link test runs in lab builds too (WS-G): a call's audio reaches the iPhone over the MEDIA channel of
            // the authenticated session; the lab flavor is debug-only (no release variant).
            buildConfigField("boolean", "LINK_TEST_ENABLED", "true")
        }
    }

    // The `lab` flavor is debug-only: refuse to produce any release variant of it (LAB-001 Isolation: never a store
    // build, debug signing only). development/production release variants are unaffected.
    androidComponents {
        beforeVariants(selector().all()) { variant ->
            if (variant.productFlavors.any { it.second == "lab" } && variant.buildType == "release") {
                variant.enable = false
            }
        }
    }

    buildTypes {
        release {
            // Release signing is owner-controlled and not configured (spec §32).
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    // B02 spike: the Rust secure-session library for arm64-v8a, built on the Mac by
    // scripts/mac/build-secure-android.sh into build/rustJniLibs (never committed). Without it the app
    // still builds; the Noise debug fixture then reports the library as missing.
    sourceSets.getByName("main").jniLibs.srcDir(layout.buildDirectory.dir("rustJniLibs").get().asFile)

    // WS-T telephony adapters: JVM unit tests, Robolectric where the Android framework is needed (content providers,
    // resources). Robolectric reads the merged manifest and resources.
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

// AGP creates flavor+build-type configurations only when a variant asks for them, after this script; the account
// dependency below needs it now (AGP's documented way for a variant-combination dependency).
configurations.maybeCreate("developmentDebugImplementation")

dependencies {
    implementation(project(":core"))
    implementation(project(":protocol"))
    // Kotlin binding of the secure-session library (B02 spike). JNA comes as the Android AAR (with
    // libjnidispatch.so) instead of the JVM jar that :securesession's own tests use.
    implementation(project(":securesession")) { exclude(group = "net.java.dev.jna", module = "jna") }
    implementation(libs.jna) { artifact { type = "aar" } }
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.zxing.core) // gateway pairing QR (ADR-0007); Apache-2.0
    debugImplementation(libs.androidx.compose.ui.tooling)

    // LAB-001: the shell-uid helper classes, packed only into the `.lab` flavor (never development/production). The
    // lab app does not call them in-process (they run as the shell uid via app_process); it needs HelperAuth/Frames to
    // talk to the running helper over the loopback socket, and the classes must be in the APK dex for app_process.
    "labImplementation"(project(":labhelper"))

    // Customer sign-in (ADR-0013, PROPOSED; D21: debug builds only). The only module that may use the network; packed
    // into development debug builds and nothing else. scripts/check-network-isolation.sh checks the built APK.
    "developmentDebugImplementation"(project(":account"))

    // WS-T telephony tests. Pinned here rather than in the shared version catalogue (owned by the coordinator, see
    // docs/workstreams/WS-T.md open questions). Test-only, never shipped.
    testImplementation("junit:junit:4.13.2")             // EPL-1.0
    // nativeruntime-dist-compat (the native SQLite/graphics bundle) is excluded: Maven Central refused it with HTTP 429
    // "per-IP download limit" in the WS-T cloud session; the tests run Robolectric's LEGACY SQLite mode (sqlite4java)
    // instead (src/test/resources/robolectric.properties). See docs/workstreams/WS-T.md.
    testImplementation("org.robolectric:robolectric:4.18.1") { // MIT
        exclude(group = "org.robolectric", module = "nativeruntime-dist-compat")
    }
}

/**
 * `simcompanion.accountBaseUrl` (gradle property), checked here so a typo fails the build instead of shipping: empty, or
 * `https://host[:port]` with nothing after it. Plain HTTP is never a build setting; a debug build reaches a local server
 * through the development server switch on the account screen.
 */
fun accountBaseUrl(): String {
    val raw = (findProperty("simcompanion.accountBaseUrl") as String?)?.trim().orEmpty()
    require(raw.isEmpty() || Regex("^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?$").matches(raw)) {
        "simcompanion.accountBaseUrl must be empty or an https origin (scheme, host, optional port), got a different value"
    }
    return raw.removeSuffix("/")
}
