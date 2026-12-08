// WS-SELFADB S2 (docs/lab/CALL-AUDIO-2-product-route.md): the gateway's own ADB pairing + connect client, pure JVM so
// the protocol is tested on any host. Production code: AOSP's adb pairing protocol (SPAKE2 ported from BoringSSL,
// Apache-2.0) over a TLS channel the caller supplies; the Android TLS adapter lives in :app.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

dependencies {
    // Edwards25519 group arithmetic (a ref10 port, CC0). Only its math/spec classes are used.
    implementation(libs.eddsa)
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
    // Test-only TLS 1.3 with RFC 8446 exporters (the JDK's own JSSE exposes none on JDK 17/21). Never shipped.
    testImplementation(libs.bouncycastle.bctls)
    testImplementation(libs.bouncycastle.bcpkix)
}

// `test` runs everywhere. `interopTest` drives the real Android platform-tools `adb` (pair + connect) against this
// module's pairing server and a fake adbd; it FAILS (never skips) when no adb binary is found.
tasks.test {
    useJUnitPlatform { excludeTags("interop") }
    testLogging {
        events("failed")
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

val interopTest by tasks.registering(Test::class) {
    description = "Interop with the real platform-tools adb (adb pair / adb connect / adb exec-out)."
    group = "verification"
    testClassesDirs = sourceSets["test"].output.classesDirs
    classpath = sourceSets["test"].runtimeClasspath
    useJUnitPlatform { includeTags("interop") }
    val sdk = System.getenv("ANDROID_HOME") ?: System.getenv("ANDROID_SDK_ROOT")
    val adb = System.getenv("SC_ADB") ?: sdk?.let { "$it/platform-tools/adb" }
    if (adb != null) systemProperty("sc.adb", adb)
    outputs.upToDateWhen { false }
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}
