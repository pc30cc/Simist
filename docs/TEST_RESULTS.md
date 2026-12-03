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

## Not executed (with reason)
- Android `:app` assemble / unit tests — Android SDK packages not installed (license acceptance is an owner decision, D12).
- iOS app build, simulator or device runs — no macOS/Xcode.
- Any L4/L5 physical test — no devices.
