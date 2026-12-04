// Pure Kotlin/JVM domain module: capability model and evaluation, and the media path (MF1 frames, jitter buffer,
// Opus through Concentus; WS-A). No Android or wire types.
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

val protocolRoot = rootDir.resolve("../../packages/protocol")
val vectorsRoot = rootDir.resolve("../../packages/test-vectors")

dependencies {
    // Opus for the gateway's JVM media pump: Concentus, a pure-Java port of libopus (BSD-3-Clause, THIRD_PARTY_NOTICES).
    implementation(libs.concentus)
    testImplementation(libs.kotlinx.serialization.json)
    testImplementation(project(":protocol")) // only to check enum parity with the wire schema
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.test {
    useJUnitPlatform()
    systemProperty("simcompanion.protocolRoot", protocolRoot.absolutePath)
    systemProperty("simcompanion.vectorsRoot", vectorsRoot.absolutePath)
    inputs.file(protocolRoot.resolve("constants.json"))
    inputs.dir(vectorsRoot.resolve("media"))
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}

// Cross-language Opus tool (scripts/media-cross-test.sh): Concentus encodes the synthetic signal to a fixture, or
// decodes a libopus fixture and prints its correlation score. Test classpath only; never shipped.
// Arguments are passed as -PopusArgs="cmd|path".
tasks.register<JavaExec>("opusTool") {
    group = "verification"
    description = "Encodes or checks the cross-language Opus fixtures"
    dependsOn("testClasses")
    classpath = sourceSets["test"].runtimeClasspath
    mainClass.set("com.example.simcompanion.core.media.OpusCrossTool")
    args((project.findProperty("opusArgs") as String? ?: "").split("|").filter { it.isNotEmpty() })
}
