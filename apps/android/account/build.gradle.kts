// Customer account client (ADR-0013, PROPOSED; owner decision D24 item 9). Pure Kotlin/JVM: the account API's HTTP
// transport (java.net.HttpURLConnection; HTTPS only, outside an explicit development override), token handling
// (refresh rotation, single-flight refresh, 401 handling), bounded timeouts and retries, and the sealed-storage and log
// interfaces the app implements. The ONLY module of the development builds allowed to reference network APIs
// (scripts/check-network-isolation.sh N1; the lab flavor's loopback helper socket is the other, lab-only, exception).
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

/**
 * The customer account service address (ADR-0013 "Transport"; D24: a build setting because the domain can change): the
 * Gradle property `simcompanion.accountBaseUrl`, e.g. -Psimcompanion.accountBaseUrl=https://account.example.com. Empty by
 * default, and then the account screens send nothing anywhere. Checked here so a typo fails the build: empty, or
 * `https://host[:port]` with nothing after it (plain HTTP is never a build setting; a debug build reaches a local server
 * through the development server switch on the account screen). Compiled into this module, not the app, so that only
 * :account turns it into a ServiceEndpoint and no other code can name another address.
 */
val accountBaseUrl: String = providers.gradleProperty("simcompanion.accountBaseUrl").orElse("").get().trim().let { raw ->
    require(raw.isEmpty() || Regex("^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?/?$").matches(raw)) {
        "simcompanion.accountBaseUrl must be empty or an https origin (scheme, host, optional port), got a different value"
    }
    raw.removeSuffix("/")
}

val generateConfiguredService by tasks.registering {
    val value = accountBaseUrl
    val out = layout.buildDirectory.dir("generated/configuredService/kotlin")
    inputs.property("baseUrl", value)
    outputs.dir(out)
    doLast {
        val f = out.get().file("com/example/simcompanion/account/ConfiguredService.kt").asFile
        f.parentFile.mkdirs()
        // The value passed the check above: letters, digits, '.', '-', ':' and '/' only, nothing to escape.
        f.writeText(
            "package com.example.simcompanion.account\n\n" +
                "/** Generated from the Gradle property simcompanion.accountBaseUrl (account/build.gradle.kts). */\n" +
                "internal object ConfiguredService {\n    const val BASE_URL: String = \"" + value + "\"\n}\n",
        )
    }
}

kotlin.sourceSets.named("main") { kotlin.srcDir(generateConfiguredService) }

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
    // The JDK's HttpURLConnection sends a buffered POST a second time when the connection closes before an answer. The
    // app streams its POST bodies (UrlConnectionTransport.PostMode), the tests buffer them (the JDK drops 401 bodies when
    // streaming), so the test JVM turns that resend off. Read once, when the JDK's HTTP client class loads.
    systemProperty("sun.net.http.retryPost", "false")
    // The fake account server in the tests binds 127.0.0.1 only: never a routable address, never a real service.
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
    // scripts/test-protocol.sh runs Gradle with -q: name a failing test and its assertion there too (CI logs).
    testLogging.quiet { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
