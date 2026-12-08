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
| compileSdk / targetSdk / minSdk | **37.2** (`compileSdk = 37`, `compileSdkMinor = 2`) / 36 / 33 | compile: Compose 1.13.1 AAR metadata requires compileSdk ≥ 37.1, and 37.2 is the latest stable platform (2026-12-04); target: Play requirement (API 36 since 2026-08-31); min: spec §05 provisional | **yes**: APK built in the container and on the owner's Mac (TEST_RESULTS 2026-12-04 #32, #37) |

SDK packages used (2026-12-04): `platforms;android-37.2` (and 37.0), `build-tools;36.0.0` (AGP 9.5.3 default), `platform-tools`. Installed in the container after D12; the owner's Mac already had build-tools 36.0.0/37.0.0, and 37.2 was added there.

## Apple / Swift

| Component | Pinned | Notes | Verified here |
|-----------|--------|-------|---------------|
| Swift toolchain (Linux, package tests) | 6.4.3-RELEASE | swift.org releases API (maps to Xcode 27.2 line, not an Xcode release build); signature verified | yes |
| Swift toolchain (Linux, Xcode 26.6 proxy) | 6.3.3-RELEASE | swift.org maps 6.3.3 → Xcode 26.6 (`xcode_release: true`); signature verified; fresh build 0 warnings, 24 tests pass | yes (Linux only) |
| Package tools version | **6.2** | swift-protobuf 1.42.1 declares tools-version 6.2 ("Swift 6.2 or later … Xcode 26 or later"); was 6.0 in P00 | yes (Linux 6.3.3 + 6.4.3) |
| iOS deployment target | 17.0 | spec §05 provisional; Xcode 27.x runs/debugs on iOS 17+ | compiled with Xcode 26.4 (simulator + generic device, unsigned) |
| Xcode | **27.2** recommended/pinned; 26.0 is the hard minimum | see table below; `scripts/build-ios.sh` records the version and warns on mismatch. **Xcode 27 runs only on Apple silicon** (SOURCES X14) | Observed on the owner's Mac (Intel): **26.4** (17E192), Swift 6.3. Builds pass with a warning. The pin cannot be met on that Mac |
| XcodeGen | 2.49.0 (latest tag; requires macOS 14 + Swift 6.1 to build) | `scripts/build-ios.sh` warns on mismatch | owner's Mac has 2.46.0: generation and builds pass, with a warning |
| swift-protobuf | 1.42.1 exact (commit e4042831ebb4b6774a88d8c7fa75df6e1b25cd1b, `Package.resolved`) | runtime + protoc-gen-swift for committed generated code; build-ios.sh compares Xcode's resolved revision | yes (Linux) |
| protoc for Swift/Python codegen | libprotoc 36.2 (= Maven `protoc` 4.36.2, same binary Gradle uses) | `scripts/lib.sh find_protoc` | yes |

### Xcode / Swift / macOS compatibility (Apple system-requirements page + release notes, fetched 2026-12-03; SOURCES X11)

| Xcode | Bundled Swift | macOS required | iOS SDK | Runs/debugs on | Linux proxy here |
|-------|---------------|----------------|---------|----------------|------------------|
| 27.2 (pinned) | 6.4 | Tahoe 26.6+, **Apple silicon only** | 27.2 | iOS 17+ | 6.4.3 (6.4.2 is the release swift.org marks as Xcode 27.2) |
| 26.4 (observed, owner's Intel Mac) | 6.3 | Tahoe 26.2+ | 26.4 | **not the connected iPhone19,7**: its developer disk image has no variant for that model (TEST_RESULTS #39) | 6.3.3 |
| 26.6 (floor check) | 6.3 | Tahoe 26.2–26.x | 26.5 | iOS 15+ | 6.3.3 |
| 26.0 (absolute minimum for swift-protobuf 1.42.1) | 6.2 | Sequoia 15.6–Tahoe 26.x | 26 | iOS 15+ | not tested |

Apple: since 2026-04-28 uploads need Xcode 26+/iOS 26 SDK; from April 2027 the iOS 27 SDK. That means Xcode 27, and so an
**Apple silicon Mac (or a hosted macOS arm64 builder) for every App Store upload from April 2027** (RISKS R19).
Linux Swift is a **compiler/language proxy only**. It does not perform Apple availability or
deployment-target checks, and it has no UIKit/SwiftUI/CoreBluetooth, iOS SDK or Darwin
Foundation. A Linux pass is never reported as an iOS build.

## Python (test-only)

| Component | Pinned | Notes | Verified here |
|-----------|--------|-------|---------------|
| protobuf (official runtime, differential tests only) | 7.36.2, hash-locked (`packages/test-vectors/differential/requirements.txt`) | matches protoc 36.2; installed into `build/differential/venv` with `--require-hashes` | yes |

## Candidates under evaluation
- Rust `snow` **=0.10.3** (exact pin, `packages/secure-session/Cargo.lock`) — candidate A for the secure session
  (ADR-0005, PROPOSED). Spike: host tests (`scripts/test-secure-session.sh`), linked into the development Debug
  builds of both apps since 561d1a4 (debug fixture keys only).
  Toolchain used: rustc 1.97.0 / cargo 1.97.0 (container), cargo-deny 0.22.3 (`cargo install --locked`).
- `zeroize` **=1.9.2** (exact pin, default features off, `alloc`) — wipes the wrapper's own copies of private keys
  and PSKs on drop (ADR-0005 item 5).
- `uniffi` **=0.33.0** (exact pin; proc-macro mode, default features off except `macro-scaffolding`; the
  `uniffi-bindgen` tool behind feature `bindgen`). Bindings: `scripts/generate-secure-bindings.sh [--check]`.
- JNA **5.19.1** (`apps/android/gradle/libs.versions.toml`) — the `:securesession` JVM module (Kotlin binding).
- ZXing core **3.5.4** (`apps/android/gradle/libs.versions.toml`, Maven Central, Apache-2.0) — the gateway draws the
  PB1 pairing QR (ADR-0007, PROPOSED; encoder only, error correction M). Verified 2026-12-04: resolves, compiles.
- EdDSA-Java **0.3.0** (`net.i2p.crypto:eddsa`, `libs.versions.toml`, Maven Central, CC0) — edwards25519 group
  arithmetic for the `:selfadb` SPAKE2 port (WS-SELFADB S2). Verified 2026-12-08: resolves, compiles, the port pairs
  with the real platform-tools adb 1.0.41 (37.0.3) and matches `scripts/selfadb/spake2_reference.py`.
- Bouncy Castle **1.87** (`bctls-jdk18on`, `bcpkix-jdk18on`; `:selfadb` **tests only**) — TLS 1.3 with RFC 8446
  exporters on the JVM (BC JSSE exposes exporters only on JDK 25, so the tests use BC's low-level TLS API).
  Verified 2026-12-08.
- Mac (owner's, x86_64): rustup-installed Rust **1.97.0** (minimal profile) isolated in `~/simist-work/rust`
  (`RUSTUP_HOME`, `CARGO_HOME` there; `--no-modify-path`, no admin rights; rustup-init sha256 compared with the
  `.sha256` file served next to it on static.rust-lang.org, an integrity check only), targets x86_64-apple-darwin,
  aarch64-apple-ios, x86_64-apple-ios, aarch64-linux-android. `scripts/mac/build-secure-xcframework.sh` and
  `scripts/mac/build-secure-android.sh` use it through `CARGO`.
- Mac: Android NDK **r30** (30.0.16248370) isolated in `~/simist-work/android-ndk/android-ndk-r30` (zip SHA-1
  checked against Google's repository2-3.xml): `aarch64-linux-android33-clang` (API 33 = minSdk), link flag
  `-z max-page-size=16384`. The `.so` and the xcframework static libraries were byte-identical across builds from
  different source trees (TEST_RESULTS #95, #98, #101).

## Rules
Never use floating versions. Changing a pin requires updating this file and re-running
`scripts/test-protocol.sh` (and the Android/iOS builds where available).
