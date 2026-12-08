// WS-SELFADB S3 (D39, docs/lab/CALL-AUDIO-2-product-route.md §4 item 5): the PRODUCT call-audio helper.
//
// Its classes run as the shell uid (2000), started by the gateway app itself over its own paired Wireless-debugging
// adb connection:   exec:export CLASSPATH='<base.apk>'; exec app_process / --nice-name=… ProductHelperMain 1
// (built and validated by :selfadb's HelperLaunch). It speaks :selfadb's HelperWire on stdin/stdout; there is no
// socket, no token and no probe/selftest command (those stay in the lab helper, which keeps its own copy and its
// USB-only entry point). The session logic is :selfadb's HelperSession (host-tested); this module adds only the
// Android audio routes (AndroidHelperAudio) and the shell environment (ShellEnv).
//
// Not packed into any app variant yet: S5 adds it to the chosen product flavour only, never `development` or `lab`
// (scripts/check-lab-isolation.sh keeps `app_process` and the hidden call-audio names out of development).
plugins {
    id("com.android.library")
}

android {
    namespace = "com.example.simcompanion.prodhelper"
    compileSdk = 37
    compileSdkMinor = 2
    defaultConfig { minSdk = 33 }
    // The hidden telephony-audio APIs are reached by reflection (as in the lab helper); NewApi fires on them.
    lint {
        abortOnError = true
        disable += "NewApi"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation(project(":selfadb"))
}
