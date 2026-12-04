# Test results (execution records only)

Every entry is an actual run. Host = Claude Code cloud container, Ubuntu 24.04 x86_64
(see docs/environment.md). Device results are marked with host M (owner's Mac) from 2026-12-04 on.

## 2026-12-03 — P00 host verification

| # | Command | Commit | Result |
|---|---------|--------|--------|
| 1 | `python3 -I packages/test-vectors/generator/gen_link_framing_vectors.py` | pre-2874b6b | wrote 39 cases; self-check: all encode cases round-trip |
| 2 | `./gradlew :protocol:test :core:test` (apps/android, no ANDROID_HOME) | 2874b6b | BUILD_VERIFIED (JVM modules) + AUTOMATED_TEST_VERIFIED: protocol 47 tests (39 vectors, 4 property, 4 constants), core 11 tests; 0 failures (JUnit XML) |
| 3 | `swift build && swift test` (apps/ios, Swift 6.4.3 Linux) | 75dbbac | BUILD_VERIFIED (SwiftPM, Linux) + AUTOMATED_TEST_VERIFIED: protocol suites 7 tests incl. parameterized `vector(_:)` with 39 cases; core 10 tests; 0 issues |
| 4 | Mutation check: corrupted 2 expected values in the vector JSON | uncommitted, reverted | Kotlin: "47 tests completed, 2 failed"; Swift: 2 issues (`enc-two-units`, `err-first-last-short`). Vectors regenerated; `git status` clean |
| 5 | `scripts/test-protocol.sh` | 75dbbac | exit 0 (freshness OK, Kotlin OK, Swift 7 + 10 tests passed) |
| 6 | `scripts/build-android.sh development debug` | 75dbbac | exit 3 BLOCKED: no Android SDK configured |
| 7 | `scripts/build-android.sh bazaar debug` / `development release` | 75dbbac | exit 3 DEFERRED / exit 4 NEEDS OWNER (as designed) |
| 8 | `scripts/build-ios.sh simulator debug` | 75dbbac | exit 3 BLOCKED: requires macOS with Xcode |
| 9 | `swiftc -parse App/SimCompanion/*.swift` | 75dbbac | syntax parse only (exit 0). **Not compiled/type-checked**: SwiftUI/CoreBluetooth unavailable on Linux |

## 2026-12-03 — WP-B01 envelope layer (EV1)

| # | Command | Commit | Result |
|---|---------|--------|--------|
| 10 | `python3 -I packages/test-vectors/generator/gen_envelope_vectors.py` | a791a3b | wrote 100 cases / 106 steps; reference self-check reproduced every declared outcome; every rejection reason covered |
| 11 | `./gradlew :protocol:test :core:test` | a791a3b | AUTOMATED_TEST_VERIFIED: protocol 153 tests (EnvelopeVectorTest 100, EnvelopeReceiverPropertyTest 5 incl. 20 000 fuzz inputs, ConstantsTest 5, LF1 39+4), core 11; 0 failures (JUnit XML). Includes canonical re-serialization of accepted vectors and invalid-UTF-8 rejection by protobuf-javalite 4.36.2 |
| 12 | Kotlin mutation check: `<=`→`<` in sequence check, duplicate-sim_ref check removed | uncommitted, reverted (cmp verified) | "153 tests completed, 5 failed" |
| 13 | `scripts/generate-swift-proto.sh` then `--check` | this commit | protoc libprotoc 36.2 + protoc-gen-swift 1.42.1 → 1 file; check: up to date |
| 14 | `swift test` (Swift 6.4.3 Linux, swift-protobuf 1.42.1) | this commit | AUTOMATED_TEST_VERIFIED: protocol "14 tests in 5 suites passed" incl. `vector(_:)` 100 envelope cases + 39 LF1 cases, 20 000 fuzz inputs; core "10 tests in 1 suite passed" |
| 15 | Swift mutation check (same two mutations) | uncommitted, reverted (cmp verified) | "14 tests in 5 suites failed … with 8 issues" |
| 16 | `scripts/test-protocol.sh` | this commit | exit 0 (both vector files fresh, Swift codegen fresh, Kotlin and Swift suites pass) |

These are host (L2) results. EV1 is not yet wired behind a secure record layer (WP-B02),
so nothing here is evidence for G1.

Corrections (2026-12-03, later the same day):
- In #13–#16, "this commit" means `ed59a32`.
- The "canonical re-serialization" check in #11 belonged to EV1 revision 1. It was removed in
  revision 2 (#17 onward), because Protobuf serialization is not canonical (SOURCES X10).
- #12 and #15 were manual mutations, reverted and confirmed with `cmp`. From #23 onward the
  scripted worktree mutation test replaces them.

## 2026-12-03 — EV1 revision 2, differential tests, cellular evaluator, toolchain checks

| # | Command | Commit | Result |
|---|---------|--------|--------|
| 17 | `scripts/generate-vectors.sh --check` | fb8b162 | LF1 39 cases up to date. EV1 **114 cases / 120 steps** up to date. The generator asserts that each `wire-*` variant decodes (hand codec) to the same SF1 as its plain equivalent |
| 18 | `scripts/differential-test.sh` | fb8b162 content (run before commit), re-run at 5c989f2 (#24) | **1 278 checks, 0 failures.** Producers: fixture, python, kotlin, swift. Consumers: python, kotlin, swift. 10 fixture-only messages (5 MALFORMED, unknown fields, size limits, future body) were judged identically by all 3 consumers. Fixture bytes differ from the official encoding for the 9 `wire-*` variants, yet SF1 and verdicts are identical. Encodings from python, kotlin and swift were byte-identical for 104/104 messages (**informational only**, not a criterion). Negative control: 3/3 planted divergences detected |
| 19 | `./gradlew :core:test` | f6c4686 | 12 tests, 0 failures, incl. `uplinkInjectionNeverCitesTheCapturePermission` |
| 20 | `swift test` (Swift 6.4.3 Linux) | fb8b162 | "14 tests in 5 suites passed" (protocol) + "10 tests in 1 suite passed" (core) |
| 21 | `swift test --scratch-path <fresh dir>` with **Swift 6.3.3** (Xcode 26.6 compiler proxy) | 5c989f2 | fresh build of swift-protobuf + package: **0 warnings**; "24 tests in 6 suites passed". Linux proxy only: no iOS SDK, no Apple availability checks |
| 22 | `scripts/test-protocol.sh` | fb8b162 content | exit 0 (vectors fresh, Kotlin OK, Swift codegen fresh, Swift tests pass); the differential step was added afterwards, see #29 |
| 23 | `scripts/mutation-smoke.sh --json evidence/host/2026-12-03-5c989f2/mutation-smoke.json` | 5c989f2 | baseline (Kotlin, Swift, vector check) passes in a temporary worktree. **8/8 mutations caught**: K1–K3 Kotlin receiver (sequence `<=`→`<`, close.reason check removed, session check removed); S1–S3 the same in Swift; P1–P2 Python reference. Each revert verified. Main tree `git status` unchanged; worktree removed |
| 24 | `scripts/host-evidence.sh evidence/host/2026-12-03-5c989f2` | 5c989f2 | `summary.json`: Kotlin JUnit **179** tests (EnvelopeVectorTest 114, LinkFramingVectorTest 39, EnvelopeReceiverPropertyTest 5, LinkFramingPropertyTest 4, ConstantsTest 5, AndroidCapabilityEvaluatorTest 12), 0 failures. Swift xunit 24 tests, 0 failures. Differential 1 278 checks, passed. Swift 6.3.3 xunit added to the same directory (24 tests, 0 failures) |
| 25 | `scripts/doctor.sh` | 5c989f2 | Android SDK not configured; `xcodebuild` and `adb` missing; no devices |
| 26 | `scripts/build-android.sh development debug` | 5c989f2 | exit 3 BLOCKED. `/root/android-sdk` holds only cmdline-tools, with no `licenses/` and no platforms (D12) |
| 27 | `scripts/build-ios.sh simulator debug` (revised script with version recording) | this commit | exit 3 BLOCKED on Linux. **The script has never been executed on macOS** |
| 28 | `curl …/platform/frameworks/base/+/refs/heads/main/<file>?format=TEXT` (AudioManager.java, Shell and core AndroidManifest.xml, Call.java) | — | read `getCallUplinkInjectionAudioTrack` (`@SystemApi @TestApi @hide`, `CALL_AUDIO_INTERCEPTION`), the redirect-mode precondition, `CALL_AUDIO_INTERCEPTION` `signature\|privileged\|role`, and the Shell `uses-permission` lines (S36, S37, S40). Documentation evidence, not device evidence |
| 29 | `scripts/test-protocol.sh` (now including the differential step) | this commit (code as 5c989f2) | exit 0: vectors fresh (39; 114/120), Kotlin OK, Swift codegen fresh, Swift 14 + 10 tests, differential 1 278 checks / 0 failures, selftest 3/3 |

### How the counts relate
| Number | Meaning |
|---|---|
| 39 | LF1 framing cases (`link-framing-v1.json`); one JUnit test per case in Kotlin; one parameterized Swift test `vector(_:)` with 39 arguments |
| 100 / 106 | EV1 revision 1: 100 cases = 97 single-step + 3 multi-step (2 + 2 + 5 steps) → **106 step outcomes** |
| 114 / 120 | EV1 revision 2: 114 cases = 111 single-step + the same 3 multi-step cases → **120 step outcomes** |
| 179 (Kotlin) | JUnit test functions: 114 EV1 dynamic tests (all steps of a case run inside one test) + 39 LF1 + 5 + 4 + 5 + 12 core |
| 24 (Swift) | test functions: a parameterized function counts once, whatever its number of cases (114 EV1 + 39 LF1 cases run inside 2 functions) |
| 1 278 | differential checks: 104 messages × 4 producers × 3 consumers + 10 fixture-only messages × 1 producer × 3 consumers |

## 2026-12-04 — first native builds (container and owner's Mac), first device run

Hosts:
- (C) is this cloud container.
- (M) is the owner's Mac, reached through Desktop Commander: Intel x86_64, macOS 26.7.1, Xcode 26.4 (17E192),
  Swift 6.3, XcodeGen 2.46.0, Android Studio JBR, owner's Android SDK.

The Mac source is the GitHub tarball of `f41176a`. Its sha256 is `f4ba302b8350e5b77d35ee1966de3f4f62b76a76ef2d7c60609eb977510f41a3`,
the same on both hosts. It is not a git checkout, so `build-info.txt` shows an empty commit line; the script is fixed
in this commit. Device identifiers, serials and personal device names are not recorded.

| # | Host | Command | Commit | Result |
|---|------|---------|--------|--------|
| 30 | C | `sdkmanager --licenses` (after D12) and `sdkmanager "platforms;android-37.0" "platforms;android-37.2" "build-tools;36.0.0" "platform-tools"` | — | licence hash `24333f8a…` written; packages installed in `/root/android-sdk` |
| 31 | C | `ANDROID_HOME=/root/android-sdk scripts/build-android.sh development debug` | 22b74a3 | **FAIL**, two attempts. Attempt 1: Maven Central HTTP 429 (retried). Attempt 2: `checkDevelopmentDebugAarMetadata`: "Dependency 'androidx.compose.animation:animation-android:1.13.1' requires … compileSdk 37.1 or later" |
| 32 | C | same, after `compileSdkMinor = 2` | f41176a | **BUILD SUCCESSFUL in 43s**. `app-development-debug.apk`: 35 080 051 bytes, sha256 `e93db03f847df188267df421ad443ff3d696511ec003e9ef94dc154a3fb8eb11`, debug certificate SHA-256 `b70ae9ce…c3f4a4` (container debug key). `:app:testDevelopmentDebugUnitTest` NO-SOURCE. **BUILD_VERIFIED (Android `:app`, container)** |
| 33 | M | `swift test` in `apps/ios` with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` | f41176a | exit 0: "Test run with 24 tests in 6 suites passed". This is the **first run of the package on an Apple platform** (macOS, Swift 6.3 / Xcode 26.4) |
| 34 | M | `scripts/build-ios.sh simulator debug` | f41176a | exit 0, `** BUILD SUCCEEDED **`. Warnings: Xcode 26.4 ≠ pinned 27.2; XcodeGen 2.46.0 ≠ pinned 2.49.0; one `appintentsmetadataprocessor` notice. swift-protobuf revision "not recorded by Xcode". **BUILD_VERIFIED (iOS app, simulator, unsigned)**. First execution of the script on macOS |
| 35 | M | `scripts/build-ios.sh device debug` | f41176a | exit 0, `** BUILD SUCCEEDED **` (generic iOS, `CODE_SIGNING_ALLOWED=NO`). **BUILD_VERIFIED (iOS app, device architecture, unsigned)**. Not signed, not installed |
| 36 | M | `sdkmanager --install "platforms;android-37.2"` (owner's SDK, licence hash already present) | — | exit 0. Additive install in the owner's SDK. sdkmanager 10.0 warned about SDK XML v4 |
| 37 | M | `./gradlew --no-daemon :app:assembleDevelopmentDebug` in `apps/android` (JBR from Android Studio, `ANDROID_HOME` = owner's SDK) | f41176a | **BUILD SUCCESSFUL in 2m 41s**, 48 tasks. APK 35 080 051 bytes, sha256 `d9dae1ae86873a27501e8f57a78e87f81d6e2f7217fe1c35c4df251994300366` (Mac debug key, hence a different hash from #32). `aapt2 dump badging`: only `…DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION` is declared. The script was not used, to avoid exporting the container path; it runs the same Gradle task |
| 38 | M | `adb install -r`, then `am start -W`, tap Refresh, `uiautomator dump` × 12 scroll pages | f41176a | Gateway phone: Samsung SM-A185N, Android 17 / API 37, patch 2026-10-05, SoC `s5e8365`, single-SIM config, **SIM slot ABSENT**. Install Success; cold start 1 596 ms. **All 23 rows match DIAG-001 "Expected"** (16 Not implemented, 3 Unavailable, 4 Not applicable). Record: `evidence/EV-DIAG-001-android-1.json`. **DEVICE_VERIFIED for the diagnostics build only**; no feature tested |
| 39 | M | `xcrun devicectl list devices` (JSON) and `xcrun devicectl device info ddiServices` on the wired iPhone | — | iPhone19,7, iOS 27.2.1 (24B156), paired, Developer Mode enabled. **DDI mount FAILED**: CoreDeviceError 12040 / `kAMDMobileImageMounterPersonalizedBundleMissingVariantError` ("The bundle image is missing the requested variant for this device", DDI 17E192). Xcode 26.4 cannot run or debug on this iPhone. Xcode 27 runs only on Apple silicon (SOURCES X14), and this Mac is Intel. Record: `evidence/EV-DIAG-001-ios-1.json` (BLOCKED) |
| 40 | C | `git clone --depth 1 https://github.com/amirwmr/tether` (read-only) and a documentation review | — | see `docs/product/tether-review.md`. Nothing built, run or copied |
| 41 | M | `scripts/doctor.sh` (first run: Xcode wrongly reported missing; the output printed the adb serial and device names) → fixed script (copied to the Mac, sha256 `a4337ae9…aef66`, identical to this commit's) re-run | this commit | exit 0. First run had two defects: (a) `xcodebuild -version \| head -1` under `pipefail` gave a false "[missing] xcodebuild"; (b) serials and device names were printed. Fixed version: `[ok] xcodebuild: Xcode 26.4`; "iOS app build: possible"; Android device `model:SM_A185N`; iPhones listed by OS version only (27.2.1); 22 simulators. **Not committed:** the first run's output |

## 2026-12-04 (continued) — LAB-001 H1, iOS signing attempt, NV1 negotiation

| # | Host | Command | Commit | Result |
|---|------|---------|--------|--------|
| 42 | M | `adb shell dumpsys package com.android.shell` (grant lines), `dumpsys media.audio_policy` (device names), `settings get global …` | 0aa0f00 (no project code) | **LAB-001 H1 PASS** on SM-A185N (Android 17, build CP2A.260605.016): the shell uid holds `CALL_AUDIO_INTERCEPTION`, `CAPTURE_AUDIO_OUTPUT`, `CAPTURE_VOICE_COMMUNICATION_OUTPUT`, `MODIFY_PHONE_STATE`, `MODIFY_AUDIO_ROUTING`, `CONTROL_INCALL_EXPERIENCE` and others. The audio policy exposes `TELEPHONY_TX` / `TELEPHONY_RX` and `incall_music_uplink`. Record: `evidence/EV-LAB-001-H1-android-1.json`. Grants only: H2–H4 need a live consenting call |
| 43 | M | `xcrun devicectl manage ddis --help`, `list preferredDDI` | — | the host DDI is 17E192 (Xcode 26.4). `ddis update` only installs DDIs from a local directory of candidates. There is no Apple download for a single DDI, and `/Library/Developer/DeveloperDiskImages` is root-owned (`sudo` is unavailable). Nothing was installed |
| 44 | M | `xcodebuild … -destination generic/platform=iOS DEVELOPMENT_TEAM=<owner's usual team> -allowProvisioningUpdates build` | f41176a | **FAIL** (exit 65): "No Accounts: Add a new account in Accounts settings" and "No profiles for 'com.example.simcompanion.companion.dev' were found". Xcode has no Apple ID account signed in (`com.apple.dt.Xcode` lists none), so it cannot create a development profile for a new bundle id. No stored key or credential was searched for or used |
| 45 | C | `scripts/generate-vectors.sh --check` | 4ef8215 (tree identical; run just before the commit) | LF1 39, EV1 114/120 and **NV1 25 cases** up to date. The NV1 generator self-checks against a hand-written expectation table and the symmetry property |
| 46 | C | `./gradlew :protocol:test` | 4ef8215 | **197 tests, 0 failures**. New: `NegotiationTest` (25 vector cases × both directions, every reason, unsigned Hello conversion, a 20 000-pair seeded property test) and `ConstantsTest.negotiationRejections`. During development the property test's own threshold first failed (375, then 2 447 agreeing pairs from a role-uniform generator). The generator was changed to mostly opposite roles and the threshold set to >1 500 with all reasons required. No implementation change |
| 47 | C | `swift test` with Swift 6.4.3; `swift test --scratch-path <fresh>` with Swift 6.3.3 | 4ef8215 | 6.4.3: "21 tests in 6 suites passed" + "10 tests in 1 suite passed". 6.3.3 fresh build: "31 tests in 7 suites passed", 0 warnings |
| 48 | C | `scripts/test-protocol.sh` | 4ef8215 | exit 0: vectors fresh, Kotlin OK, Swift codegen fresh, Swift tests pass, differential 1 278 checks / 0 failures, selftest 3/3 detected |
| 49 | C | `scripts/mutation-smoke.sh` | 4ef8215 | **11/11 mutations caught and reverted**, `main_tree_status_unchanged: true`. The suite plants each bug in a throwaway `git worktree` of HEAD; the main tree's `git status --porcelain` is hashed before and after and was identical. New this commit: K4 (Kotlin), S4 (Swift) and P3 (Python generator) each delete the `maxProtocolMajor == hi` filter in the NV1 minor-selection step, and each is caught by `NegotiationTest`/`NegotiationTests`/the vector `--check`. Record: `evidence/host/2026-12-04-4ef8215/mutation-smoke.json`. A first run read `main_tree_status_unchanged: false` only because doc edits were added to the working tree while it ran; this run was made with a quiet tree and the result is clean |
| 50 | C | B02 desk research: web searches for the Trail of Bits `snow` audit scope, the `snow` advisories, and TLS 1.3 external-PSK support on Android/iOS | — (no project code) | Confirmed the audit scope (2024-01 ToB, ~4 eng-weeks, 10 findings, remediated) and both advisories (RUSTSEC-2024-0011 fixed 0.9.5; RUSTSEC-2026-0626 fixed ≥0.10.2) — consistent with SOURCES X06. Found no dependable TLS 1.3 external-PSK path on both platforms (SOURCES X15). Recorded in ADR-0005 rev 3 (recommend candidate A). **Blocked hosts:** `rustsec.org` (DNS/not allowed) and `api.osv.dev` (proxy 403) are unreachable from this container; GitHub global `/advisories` is repo-scoped off. The advisory-scan CI step (checklist item 1) must run where those are allowed. No credential searched for or used |

| 51 | C | `./gradlew :protocol:test`, `swift test`, `scripts/test-protocol.sh` | this commit | **LK1 link lifecycle state machine** added (Kotlin + Swift), pure/deterministic with the session-epoch anti-stale guard. Kotlin `:protocol` **210 tests, 0 failures** (new `LinkStateMachineTest` 12, `ConstantsTest.link`). Swift `SimCompanionProtocol` **33 tests** incl. `LinkStateMachineTests` 12 and the `link` constants-parity assertions; `SimCompanionCore` 10. `test-protocol.sh` **exit 0**: vectors fresh (LF1 39 / EV1 114·120 / NV1 25), Swift codegen fresh, differential 1 278 checks / 0 failures, selftest 3/3. `constants.json` gained a `link` section (states, phases, timeouts, reconnect) asserted for parity in both languages. Doc: `packages/protocol/LINK.md` |

| 52 | C | `./gradlew :protocol:test`, `swift test`, `scripts/test-protocol.sh` | d1cdc1a | **UnitTransport + RecordLink data plane** (Kotlin + Swift). Kotlin `:protocol` **218 tests, 0 failures** (new `RecordLinkTest` 8). Swift **41 tests in 8 suites** (new `RecordLinkTests` 8) + Core 10. `test-protocol.sh` **exit 0** (vectors fresh, Swift codegen fresh, differential 1 278 / 0, selftest 3/3). While writing it a desync bug was found and fixed before commit: advancing the record sequence before `encode` validated the record would break the link after a rejected record; regression test added in both languages |
| 53 | C | manual mutation check in throwaway `git worktree`s of d1cdc1a: K5 (`./gradlew :protocol:test --tests '*RecordLinkTest*'`) and S5 (`swift test --filter RecordLinkTests`) | d1cdc1a | Both mutants **compile** (`compileKotlin` ran; Swift "Build complete!") and **only** `rejectedRecordDoesNotDesyncTheSequence` fails (Kotlin: 8 run, 1 failed; Swift: 3 expectation failures — an LF1 error at the receiver and 1 record instead of 2). So K5/S5 are caught by the regression assertion, not by a compile error. A first draft of S5 had `\&` inside bash double quotes, which would have made the mutant fail to compile; fixed before any run |
| 54 | C | `scripts/mutation-smoke.sh` | d1cdc1a | **13/13 mutations caught and reverted**, `main_tree_status_unchanged: true`, exit 0. New: K5 (Kotlin) and S5 (Swift) reintroduce the RecordLink sequence-desync bug. Record: `evidence/host/2026-12-04-d1cdc1a/mutation-smoke.json` |

## 2026-12-04 (continued) — signed iOS install, GATT adapters, LT1 link test setup

| # | Host | Command | Commit | Result |
|---|------|---------|--------|--------|
| 55 | M | `xcodebuild … -destination generic/platform=iOS DEVELOPMENT_TEAM=<owner's usual team> -allowProvisioningUpdates build` | 9a62168 | **BUILD SUCCEEDED** (exit 0). Xcode-managed signing: "Apple Development" identity of the owner's account and the team's wildcard "iOS Team Provisioning Profile". The Apple ID the owner added to Xcode resolved #44. The team id is passed on the command line only and is not recorded |
| 56 | M | `xcrun devicectl device install app --device <wired iPhone> SimCompanion.app` | 9a62168 | **FAIL** (exit 1): "Error mounting image: 0xe800010f (kAMDMobileImageMounterPersonalizedBundleMissingVariantError)", variant DeveloperDiskImage, boardID 18, chipID 33120. CoreDevice mounts the developer disk image before it installs, so Xcode 26.4 cannot install on this iPhone either (R19) |
| 57 | M | `HOMEBREW_NO_AUTO_UPDATE=1 brew install --dry-run ideviceinstaller` | — | "Would upgrade 12 dependencies" (openssl@4, cmake, libimobiledevice, libplist, …). **Not run**: it would change the owner's Homebrew packages |
| 58 | M | `clang -O2 -Wall … scripts/mac/sc-ios-install.c -limobiledevice-1.0 -lplist-2.0` against the owner's existing Homebrew libimobiledevice 1.4.0_1 / libplist 2.8.0 (source sha256 `451cab56…ee29`); `sc-ios-install install SimCompanion-9a62168.ipa` (sha256 `c8cfd5f5…2ee7`, 1 494 467 bytes); `sc-ios-install verify com.example.simcompanion.companion.dev` | 9a62168 | Compiled without warnings. Install: AFC upload of 1 494 467 bytes, then installation_proxy statuses CreatingStagingDirectory … InstallComplete (100%), "Complete", exit 0. Verify: `com.example.simcompanion.companion.dev` 0.0.1 (1), ApplicationType User, SignerIdentity present. **First install of the signed iOS app on the iPhone.** The lockdown installation service needs no developer disk image. Launching still does, so the app is opened by hand on the phone. Nothing was installed on the Mac |
| 59 | C | `swift test` (6.4.3); `./gradlew :protocol:test`; `scripts/build-android.sh development debug`; `:app:lintDevelopmentDebug`; `:app:compileDevelopmentDebugKotlin --rerun-tasks` | 91fc61f | Swift **55 tests in 10 suites** (new: `LinkProbeTests` 9 cases incl. MTU 20/182/512, `BoundedUnitQueueTests` 5) + Core 10. Kotlin `:protocol` **226 tests, 0 failures** (new: `BoundedUnitQueueTest` 5, `LinkEchoResponderTest` 3). APK BUILD SUCCESSFUL (35 592 034 bytes). Lint **0 errors**, 5 warnings (4 pre-existing; 1 new `PluralsCandidate` on the test-screen status string). No Kotlin compiler warnings |
| 60 | M | signed device build as #55, then `sc-ios-install install` + `verify` | 91fc61f → a3a20d3 | 91fc61f: **FAIL** (exit 65), 4 errors "static property … is not concurrency-safe because non-'Sendable' type 'CBUUID'". Fixed in a3a20d3 (computed properties); the Mac copy was patched identically (`BLECentralTransport.swift` sha256 `47c253ee…`, equal on both sides). a3a20d3: **BUILD SUCCEEDED**, no warnings from project sources; ipa `e1bec547…` installed ("Complete") and verified |
| 61 | M | `./gradlew --no-daemon :app:assembleDevelopmentDebug` (Android Studio JBR, owner's SDK); `adb install -r`; `pm grant … BLUETOOTH_ADVERTISE` / `BLUETOOTH_CONNECT`; `am start -W … --ez sc_link_test true`; `logcat -s SCLinkTest` | 91fc61f | BUILD SUCCESSFUL in 41 s, 48 tasks; APK 35 232 902 bytes, sha256 `c553c4fe…20d6`. Install Success; both permissions `granted=true`; Status ok, TotalTime 1 252 ms. Log: "start: GATT server, unauthenticated link test" (10:37:17.807), "advertising service" (10:37:18.518). **The GATT server opened and BLE advertising started on the gateway phone.** No central had connected when this was recorded |
| 62 | M | a CoreBluetooth central built as a command-line tool on the Mac, run for 8 s | — | No state callback; `CBManager.authorization` = notDetermined. A command-line process here needs the owner to grant the macOS Bluetooth permission, so the Mac was **not** used as a stand-in central. The tool was deleted |
| 63 | C | `scripts/test-protocol.sh` | 56ada88 | exit 0: vectors fresh, Swift codegen fresh, Swift 55 + 10 tests, Kotlin OK, differential 1 278 checks / 0 failures, selftest 3/3 detected |
| 64 | C | `scripts/mutation-smoke.sh` | 56ada88 | **16/16 mutations caught and reverted**, `main_tree_status_unchanged: true`, exit 0. New: S6 (`LinkProbe` accepts an echo without comparing its bytes), S7 and K6 (`BoundedUnitQueue` byte limit not enforced). Record: `evidence/host/2026-12-04-56ada88/mutation-smoke.json` |
| 65 | M | DiagnosticsView `DIAG1` log lines (patched identically on the Mac: sha256 `fe31ebe8…` on both sides); signed build; `sc-ios-install install` + `verify`; `scripts/mac/capture-lt1.sh 180` | a3a20d3 + this change | BUILD SUCCEEDED; ipa `451f17f9…` installed and verified. Capture running for 180 min: Android tag `SCLinkTest`; iPhone `SimCompanion` process lines with `LT1 ` / `DIAG1 ` only. Waiting for the app to be opened on the iPhone |
| 66 | M | **LT1 device run**: gateway app advertising (#61); the owner opened SIM Companion (dev) on the iPhone, allowed Bluetooth and pressed Start; logs from `scripts/mac/capture-lt1.sh` | e062fb5 (both installed builds match this tree) | **PASS, 2 runs, 13/13 steps each** over a real BLE GATT link between the iPhone19,7 and the SM-A185N. ATT MTU 517, LF1 unit 512 bytes on both sides. Each run: 90 031 bytes each way, records 1 B to 65 536 B on all three channels and a 16-record burst; every echo byte-equal and in order; the gateway's echoed byte count equals the iPhone's. Connect to READY ≈1.5 s; small-record round trip 59–90 ms; 65 536 B round trip 1.80 s and 1.75 s. Run 2 followed a Start press on the iPhone: the gateway re-advertised within 0.1 s and accepted a fresh session. **Unauthenticated, synthetic data: transport evidence only, not G1.** Record: `evidence/EV-B03-LT1-1.json` (logs hashed, equal to the Mac's copies). No `DIAG1` lines yet: the Diagnostics tab was not opened |

## Not executed (with reason)
- DIAG-001 iOS rows: the app runs on the iPhone (#66), but its Diagnostics tab has not been opened, so no `DIAG1`
  lines exist yet. The app cannot be launched from the Mac (no developer disk image for this iPhone in Xcode 26.4,
  #56, R19); it is opened by hand. Debugging with Xcode stays impossible on this Mac.
- SMS / call tests of any kind: no SIM in the gateway phone, and SMS/call code is not implemented (C01/C02).
- LAB-001 H2–H4: need a live consenting call (no SIM in the gateway phone; the owner keeps it without a SIM for now).
- E-MEDIA-0: needs the third handset / consenting remote line, plus C03 code.
- Android `:app` unit tests: none exist yet (NO-SOURCE).
