# Test results (execution records only)

Every entry is an actual run. Host = Claude Code cloud container, Ubuntu 24.04 x86_64
(see docs/environment.md). No device results exist.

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

## Not executed (with reason)
- Android `:app` assemble / unit tests: Android SDK packages are not installed (license acceptance is an owner decision, D12).
- iOS app build, simulator or device runs: no macOS/Xcode.
- Any L4/L5 physical test: no devices.
- E-MEDIA-0 and LAB-001: no devices; LAB-001 also needs D04.
