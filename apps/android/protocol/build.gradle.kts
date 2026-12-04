// Pure Kotlin/JVM protocol module: LF1 framing, constants, generated protobuf lite types.
// Consumed by :app. Builds and tests without an Android SDK.
plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.protobuf)
}

// Compile with the host JDK (21) but emit Java 17 bytecode, which Android consumes.
kotlin {
    compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }
}
java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}
tasks.withType<JavaCompile>().configureEach { options.release.set(17) }

val protocolRoot = rootDir.resolve("../../packages/protocol")
val vectorsRoot = rootDir.resolve("../../packages/test-vectors")

sourceSets {
    main {
        proto {
            srcDir(protocolRoot.resolve("proto"))
        }
    }
}

protobuf {
    protoc {
        artifact = libs.protoc.get().toString()
    }
    generateProtoTasks {
        all().configureEach {
            builtins {
                named("java") { option("lite") }
                create("kotlin") { option("lite") }
            }
        }
    }
}

dependencies {
    api(libs.protobuf.kotlin.lite)
    testImplementation(libs.kotlinx.serialization.json)
    testImplementation(libs.junit.jupiter)
    testRuntimeOnly(libs.junit.platform.launcher)
}

tasks.test {
    useJUnitPlatform()
    systemProperty("simcompanion.protocolRoot", protocolRoot.absolutePath)
    systemProperty("simcompanion.vectorsRoot", vectorsRoot.absolutePath)
    inputs.dir(protocolRoot)
    inputs.dir(vectorsRoot.resolve("framing"))
    inputs.dir(vectorsRoot.resolve("envelope"))
    inputs.dir(vectorsRoot.resolve("catalogue"))
    inputs.dir(vectorsRoot.resolve("negotiation"))
    testLogging { events("failed"); exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL }
}

// Differential-test tool (scripts/differential-test.sh). Test classpath only; never shipped.
// Arguments are passed as -PdiffArgs="cmd|path|path...".
tasks.register<JavaExec>("diffTool") {
    group = "verification"
    description = "Runs the protocol differential-test tool"
    dependsOn("testClasses")
    classpath = sourceSets["test"].runtimeClasspath
    mainClass.set("com.example.simcompanion.protocol.DiffTool")
    args((project.findProperty("diffArgs") as String? ?: "").split("|").filter { it.isNotEmpty() })
}
