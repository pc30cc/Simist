# Toolchain lock

Versions chosen 2026-12-03 from official metadata fetched in this session. "Verified" means
the version was actually used by a successful command recorded in `docs/TEST_RESULTS.md`.

## Android / JVM (`apps/android/gradle/libs.versions.toml`)

| Component | Pinned | Why / source | Verified here |
|-----------|--------|--------------|---------------|
| Gradle wrapper | 9.9.3 (+ sha256) | services.gradle.org `versions/current` (build 2026-11-27); AGP 9.5 needs ≥ 9.6.0 | yes (JVM modules) |
| JDK (build host) | 21 | preinstalled; bytecode target 17 | yes |
| Android Gradle Plugin | 9.5.3 | latest stable in Google Maven metadata; AGP 9.5 compat table: max API 37, Gradle ≥ 9.6.0, Build Tools ≥ 36.0.0, JDK ≥ 17 | **no** (`:app` not built, B-1) |
| Kotlin (KGP) | 2.4.21 | latest 2.4.x patch; AGP built-in Kotlin aligns to declared KGP; 2.5.0 exists but AGP 9.6 default is 2.4.20 → chose the AGP-aligned line | yes (JVM modules) |
| Compose BOM | 2026.12.00 | latest in Google Maven | no |
| activity-compose / core-ktx / lifecycle | 1.13.0 / 1.19.1 / 2.11.1 | latest stable in Google Maven | no |
| protobuf (java/kotlin lite, protoc) | 4.36.2 | latest stable on Maven Central (4.37.0 is RC) | yes (codegen + compile) |
| protobuf Gradle plugin | 0.10.1 | plugins.gradle.org marker metadata | yes |
| kotlinx-serialization-json (tests only) | 1.13.0 | Maven Central | yes |
| JUnit Jupiter | 6.1.3 | Maven Central | yes |
| compileSdk / targetSdk / minSdk | 37 / 36 / 33 | compile: latest stable API (Android 17) supported by AGP 9.5; target: Play requirement (API 36 since 2026-08-31); min: spec §05 provisional | no |

Not yet pinned: Android build-tools/platform packages (install blocked, B-1).

## Apple / Swift

| Component | Pinned | Notes | Verified here |
|-----------|--------|-------|---------------|
| Swift toolchain (Linux, package tests) | 6.4.3-RELEASE | swift.org releases API, newest 2026-11-19; signature verified | yes |
| Package tools version | 6.0 | keeps compatibility with Xcode 26.x toolchains | yes (Linux) |
| iOS deployment target | 17.0 | spec §05 provisional | no (no Xcode) |
| Xcode | 26.x required for App Store uploads | Apple upcoming-requirements (since 2026-04-28) | no |
| XcodeGen | not pinned yet | needed on the Mac to generate the project | no |
| swift-protobuf | 1.42.1 exact (commit e4042831ebb4b6774a88d8c7fa75df6e1b25cd1b, `Package.resolved`) | latest tag (git ls-remote); runtime + protoc-gen-swift for committed generated code | yes (Linux) |
| protoc for Swift codegen | libprotoc 36.2 (= Maven `protoc` 4.36.2, same binary Gradle uses) | `scripts/generate-swift-proto.sh` | yes |

## Candidates under evaluation (not added)
- Rust `snow` ≥ 0.10.3 + `uniffi` 0.33.0 — secure session (ADR-0005, PROPOSED).

## Rules
Never use floating versions. Changing a pin requires updating this file and re-running
`scripts/test-protocol.sh` (and the Android/iOS builds where available).
