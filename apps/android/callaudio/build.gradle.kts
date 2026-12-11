// WS-SELFADB S5 (D39/D40, docs/lab/CALL-AUDIO-2-product-route.md §4 and §6): the gateway's product call-audio feature
// over the self-ADB route, as an Android library packed ONLY into the product channels that carry it
// (app/channels.properties = selfadb). It holds the Android side of :selfadb: the adb key and connect pin under a
// Keystore-wrapped key, NsdManager discovery of this phone's own adbd, the pairing and connect adapters, the
// Settings.Global facts for the enablement guide, the lifecycle service, and the manifest entries the route needs
// (INTERNET for the loopback socket to adbd, ACCESS_LOCAL_NETWORK, WRITE_SECURE_SETTINGS granted once over adb).
//
// :app reaches it only from its src/productSelfadb source set, so development, lab and `plain` product variants never
// carry it (scripts/check-lab-isolation.sh). Its consumer R8 rules keep the helper's entry point, which app_process
// loads by name from the APK.
plugins {
    // By id, as :labhelper and :prodhelper do: AGP is on the classpath from :app; AGP 9 builds the Kotlin itself.
    id("com.android.library")
}

android {
    namespace = "com.example.simcompanion.callaudio"
    compileSdk = 37
    compileSdkMinor = 2
    defaultConfig {
        minSdk = 33
        consumerProguardFiles("consumer-rules.pro")
    }
    lint {
        abortOnError = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

dependencies {
    api(project(":selfadb"))
    // RecordSealer / BlobStore: the app's Keystore sealer and no-backup file store are passed in by the product flavour.
    api(project(":protocol"))
    // The helper's classes must be in the app's dex: app_process loads ProductHelperMain off base.apk as the shell uid.
    implementation(project(":prodhelper"))
    implementation(libs.androidx.core.ktx)

    testImplementation("junit:junit:4.13.2")             // EPL-1.0
    testImplementation("org.robolectric:robolectric:4.18.1") { // MIT
        exclude(group = "org.robolectric", module = "nativeruntime-dist-compat")
    }
}
