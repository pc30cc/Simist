// BAT-1 battery-run tooling (docs/lab/BAT-1-design.md section 3.5): pure Kotlin/JVM, like :core. The gateway's debug
// history of typed records (RunHistory, GatewayLineTap, the power record) with its file store; tested without an Android
// SDK, and the timed series (SeriesPlan, SeriesState, SyntheticSeries; design sections 3.1-3.3, owner decision D26)
// behind ports for its clock, alarm, link, state file and timer. The app takes it through `debugImplementation` only, so
// no release variant has it on its classpath.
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
