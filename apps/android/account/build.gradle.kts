// Customer account client (ADR-0013, PROPOSED; owner decision D24 item 9). Pure Kotlin/JVM: the account API's HTTP
// transport (java.net.HttpURLConnection; HTTPS only, outside an explicit development override), token handling
// (refresh rotation, single-flight refresh, 401 handling), bounded timeouts and retries, and the sealed-storage and log
// interfaces the app implements. The ONLY module allowed to reference network APIs (scripts/check-network-isolation.sh).
// It depends on nothing telephony-, SMS-, contacts-, link-, pairing- or secure-session-related, and nothing depends on it
// except the development debug build's account screens (apps/android/app/src/developmentDebug).
import java.time.Duration

plugins {
    alias(libs.plugins.kotlin.jvm)
}

kotlin {
    compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }
}
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

dependencies {
    // JSON through the JsonElement API (no compiler plugin). Already pinned in the catalogue; shipped only in the
    // development debug build, with this module (THIRD_PARTY_NOTICES).
    implementation(libs.kotlinx.serialization.json)
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.test {
    useJUnitPlatform()
    // Backstop to the per-test timeout (src/test/resources/junit-platform.properties): the whole task ends.
    timeout.set(Duration.ofMinutes(15))
    // The fake account server in the tests binds 127.0.0.1 only: never a routable address, never a real service.
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
    // scripts/test-protocol.sh runs Gradle with -q: name a failing test and its assertion there too (CI logs).
    testLogging.quiet { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
