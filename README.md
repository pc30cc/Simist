# SIM Companion (working codename)

Use an Android phone's SIM from an iPhone over an authenticated **local** link
(Android = gateway, iPhone = companion). Public name, bundle ids and license: **undecided**.

## Truthful current status (2026-12-04)
- Phase A (foundation): gate **G0 passed**. G1/G2 are **blocked** (see `docs/GATES.md`).
- **Implemented and host-tested:**
  - LF1 link framing and EV1 envelope validation (revision 2: parsed-value semantics) in Kotlin and Swift.
    Coverage: 39 + 114 shared vectors, fuzz/property tests, a differential test against the official Python
    protobuf runtime, and a mutation smoke test. The Swift package also passes on macOS (Swift 6.3).
  - Protocol constants and envelope schema v1.0 (codegen in both languages).
  - Capability evaluators.
- **Native builds:**
  - The Android diagnostics APK builds in the container and on the owner's Mac.
  - The iOS app compiles unsigned for the simulator and the device architecture with Xcode 26.4.
- **On a real phone:** the Android diagnostics build was installed and its capability report recorded
  (`evidence/EV-DIAG-001-android-1.json`). It tests no feature. The iOS app is not yet on a device: the signing
  team is undecided, and this Mac's Xcode cannot deploy to the connected iPhone model.
- **Incomplete:**
  - Hello/version negotiation.
  - Authenticated pairing / secure session (ADR-0005 is still a candidate).
  - BLE transport.
- **Pairing, SMS, calls and call audio are not implemented.** No supported production path for genuine
  bidirectional cellular media has been established. See `docs/adr/ADR-0006-cellular-audio-research-finding.md`
  and the third-party review `docs/product/tether-review.md`.

## Quick start
```bash
scripts/doctor.sh            # what this host can build/test
scripts/test-protocol.sh     # vectors + Kotlin JVM + Swift package + differential tests
scripts/mutation-smoke.sh    # planted-bug check in a temporary worktree
scripts/build-android.sh development debug   # needs Android SDK (exit 3 = BLOCKED)
scripts/build-ios.sh simulator debug         # needs macOS + Xcode 27.2 (26.0 min) + XcodeGen 2.49.0
```
Exit codes: 0 ok · 1 failed · 2 usage · 3 BLOCKED · 4 needs owner.

## Where things are
`docs/STATE.md` (status, next actions) · `docs/BACKLOG.md` · `docs/MASTER_SPEC.txt` ·
`docs/FEASIBILITY.md` · `docs/TEST_RESULTS.md` · `CLAUDE.md` (agent rules).
