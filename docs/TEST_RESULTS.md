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

## Not executed (with reason)
- Android `:app` assemble / unit tests — Android SDK packages not installed (license acceptance is an owner decision, D12).
- iOS app build, simulator or device runs — no macOS/Xcode.
- Any L4/L5 physical test — no devices.
- Envelope protobuf round-trip in Swift — swift-protobuf not yet integrated.
