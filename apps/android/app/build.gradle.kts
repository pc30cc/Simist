// Android gateway app — diagnostics shell (WP-A04) plus the development-only BLE link test (B03).
// No pairing, SMS, telephony or audio code paths exist yet; capability rows report
// NOT_IMPLEMENTED/UNAVAILABLE honestly.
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
}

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
}
