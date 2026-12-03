# SIM Companion (working codename)

Use an Android phone's SIM from an iPhone over an authenticated **local** link
(Android = gateway, iPhone = companion). Public name, bundle ids and license: **undecided**.

## Truthful current status (2026-12-03)
- Phase A (foundation) — gate **G0 passed**; G1/G2 **blocked** (no devices).
- Implemented and tested on a Linux host only: LF1 link framing and EV1 envelope validation
  in Kotlin and Swift (39 + 100 shared vectors, fuzz/property tests), protocol constants,
  envelope schema v1.0 (codegen in both languages), capability evaluators.
- Android app and iOS app: **diagnostics-only shells, not built yet** (Android SDK license
  pending owner decision; iOS needs a Mac with Xcode).
- **Pairing, SMS, calls and call audio are not implemented.** Primary documentation says an
  ordinary store Android app cannot capture cellular call audio (see
  `docs/adr/ADR-0006-cellular-audio-research-finding.md`). Full calling is therefore
  unproven and may be unsupported.

## Quick start
```bash
scripts/doctor.sh            # what this host can build/test
scripts/test-protocol.sh     # vectors + Kotlin JVM + Swift package tests
scripts/build-android.sh development debug   # needs Android SDK (exit 3 = BLOCKED)
scripts/build-ios.sh simulator debug         # needs macOS + Xcode 26 + XcodeGen
```
Exit codes: 0 ok · 1 failed · 2 usage · 3 BLOCKED · 4 needs owner.

## Where things are
`docs/STATE.md` (status, next actions) · `docs/BACKLOG.md` · `docs/MASTER_SPEC.txt` ·
`docs/FEASIBILITY.md` · `docs/TEST_RESULTS.md` · `CLAUDE.md` (agent rules).
