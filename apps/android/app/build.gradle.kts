import java.util.Properties

// Android gateway app — diagnostics shell (WP-A04) plus the development-only BLE link test (B03).
// Telephony adapters (WS-T, C01/C02) exist under gateway/telephony but are not wired to the link yet; no audio code
// path exists. Capability rows report NOT_IMPLEMENTED/UNAVAILABLE honestly.
plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
}

// Product distribution channels (spec §25) and, per channel, whether it carries the self-ADB call-audio route (owner
// decision D40; docs/lab/CALL-AUDIO-2-product-route.md §6, component 8). Single source: app/channels.properties, which
// scripts/check-lab-isolation.sh checks each built variant against. `-Psc.selfadb.off=a,b` drops the route from those
// channels for one build (the check's negative control proves the drop leaves nothing of it behind).
val productChannels: Map<String, Boolean> = run {
    val allowed = setOf("direct", "googleplay", "bazaar", "myket")
    val props = Properties()
    file("channels.properties").inputStream().use { props.load(it) }
    val off = (findProperty("sc.selfadb.off") as String?).orEmpty().split(',').map { it.trim() }.filter { it.isNotEmpty() }.toSet()
    val channels = props.stringPropertyNames().sorted().associateWith { ch ->
        if (ch !in allowed) throw GradleException("app/channels.properties: unknown channel '$ch' (spec §25: $allowed)")
        when (val v = props.getProperty(ch).trim()) {
            "selfadb" -> ch !in off
            "plain" -> false
            else -> throw GradleException("app/channels.properties: $ch=$v (expected selfadb or plain)")
        }
    }
    val unknown = off - channels.keys
    if (unknown.isNotEmpty()) throw GradleException("-Psc.selfadb.off names unknown channels: $unknown")
    channels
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
        // A product channel build (direct, googleplay, bazaar, myket); false for development and lab.
        buildConfigField("boolean", "PRODUCT", "false")
        // The self-ADB call-audio route is packed into this build (app/channels.properties; D40).
        buildConfigField("boolean", "CALL_AUDIO_SELFADB", "false")
    }

    // Distribution channels (spec §25): development, lab (LAB-001, debug only) and the product channels of
    // app/channels.properties (WS-SELFADB S5, D40). No billing SDK or placeholder adapter is compiled into any artifact:
    // billing waits for its gate (spec §07 Phase F).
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
        // The product channels. They share the placeholder application id (no suffix) until D01 and the
        // package/signing ADR spec §25 asks for before any store registration; release signing stays owner-controlled
        // and unconfigured (spec §32), so their release APKs are unsigned.
        for ((channel, selfAdb) in productChannels) {
            create(channel) {
                dimension = "channel"
                versionNameSuffix = "-$channel"
                buildConfigField("boolean", "PRODUCT", "true")
                buildConfigField("boolean", "CALL_AUDIO_SELFADB", selfAdb.toString())
            }
        }
    }

    // Product source sets: src/product for every channel; src/productSelfadb (the route's glue to :callaudio, its
    // screens and strings) or src/productPlain (no route) by the channel's flag. Exactly one FlavorCallAudioPorts per
    // variant. A source set has one manifest: the channel's own is src/product's (the shell as the app, MainActivity
    // removed, the link service; WS-SELFADB S6), so the route's manifest (the pairing-code receiver) goes on the
    // channel's debug and release source sets.
    for ((channel, selfAdb) in productChannels) {
        sourceSets.getByName(channel) {
            manifest.srcFile("src/product/AndroidManifest.xml")
            kotlin.srcDir("src/product/kotlin")
            res.srcDir("src/product/res")
            kotlin.srcDir(if (selfAdb) "src/productSelfadb/kotlin" else "src/productPlain/kotlin")
            if (selfAdb) res.srcDir("src/productSelfadb/res")
        }
        if (selfAdb) {
            for (buildType in listOf("Debug", "Release")) {
                sourceSets.maybeCreate("$channel$buildType").manifest.srcFile("src/productSelfadb/AndroidManifest.xml")
            }
        }
        // Host tests of that glue run in the channel's unit tests (CI: testDirectDebugUnitTest).
        if (selfAdb) sourceSets.getByName("test${channel.replaceFirstChar { it.uppercase() }}").kotlin.srcDir("src/testProductSelfadb/kotlin")
    }

    // The `lab` flavor is debug-only: refuse to produce any release variant of it (LAB-001 Isolation: never a store
    // build, debug signing only). development/production release variants are unaffected.
    androidComponents {
        beforeVariants(selector().all()) { variant ->
            if (variant.productFlavors.any { it.second == "lab" } && variant.buildType == "release") {
                variant.enable = false
            }
        }
        // The gateway shell's "Legal notices" page, wherever the shell is (developmentDebug and every product channel
        // build, WS-SELFADB S6): the repository's THIRD_PARTY_NOTICES, copied as is into generated assets
        // (licences/THIRD_PARTY_NOTICES.txt).
        onVariants(selector().all()) { variant ->
            val flavor = variant.productFlavors.single().second
            val product = flavor in productChannels.keys
            if (!product && !(flavor == "development" && variant.buildType == "debug")) return@onVariants
            val copy = project.tasks.register<ThirdPartyNoticesAsset>("${variant.name}ThirdPartyNoticesAsset") {
                notices.set(rootProject.layout.projectDirectory.file("../../THIRD_PARTY_NOTICES"))
            }
            variant.sources.assets?.addGeneratedSourceDirectory(copy, ThirdPartyNoticesAsset::outputDir)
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
    // BAT-1 battery-run history (docs/lab/BAT-1-design.md 3.5): debug variants only (src/debug wires it; src/release has
    // a factory that returns null), so no release variant has it on its classpath (scripts/mac/check-release-clean.sh).
    debugImplementation(project(":synthrun"))

    // LAB-001: the shell-uid helper classes, packed only into the `.lab` flavor (never development/production). The
    // lab app does not call them in-process (they run as the shell uid via app_process); it needs HelperAuth/Frames to
    // talk to the running helper over the loopback socket, and the classes must be in the APK dex for app_process.
    "labImplementation"(project(":labhelper"))

    // WS-SELFADB S5 (D40): the self-ADB call-audio route, only in the product channels app/channels.properties marks
    // `selfadb` (it carries app_process and the helper; scripts/check-lab-isolation.sh keeps it out of every other
    // variant and requires it in these).
    for ((channel, selfAdb) in productChannels) {
        if (selfAdb) add("${channel}Implementation", project(":callaudio"))
    }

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

/** Copies the repository's THIRD_PARTY_NOTICES into an assets directory, as licences/THIRD_PARTY_NOTICES.txt. */
abstract class ThirdPartyNoticesAsset : DefaultTask() {
    @get:InputFile
    @get:PathSensitive(PathSensitivity.NONE)
    abstract val notices: RegularFileProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun copy() {
        val dir = outputDir.get().asFile.resolve("licences")
        dir.deleteRecursively()
        dir.mkdirs()
        notices.get().asFile.copyTo(dir.resolve("THIRD_PARTY_NOTICES.txt"), overwrite = true)
    }
}
