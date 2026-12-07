// BAT-1 battery-run tooling (docs/lab/BAT-1-design.md section 3.5): pure Kotlin/JVM, like :core. The gateway's debug
// history of typed records (RunHistory, GatewayLineTap, the power record) with its file store; tested without an Android
// SDK. The app takes it through `debugImplementation` only, so no release variant has it on its classpath. The timed
// series (SeriesPlan, SyntheticSeries) is NOT here: it waits for the owner's answer to Q1 (design section 13).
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

// The shared keep/drop fixture, also read by the Swift Kit test and the report's self-test.
val fixturesRoot = rootDir.resolve("../../tests/fixtures")

dependencies {
    // Only for the LinkState names (the tap's state vocabulary).
    implementation(project(":protocol"))
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.test {
    useJUnitPlatform()
    systemProperty("simcompanion.fixturesRoot", fixturesRoot.absolutePath)
    inputs.dir(fixturesRoot.resolve("battery-history"))
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}
