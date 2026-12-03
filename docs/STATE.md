# Project state

- **Phase:** A complete on host scope (G0 passed). B01 is accepted only for its bounded host-side
  parts (LF1, EV1 validation). Hello/version negotiation is unfinished. B02/B03 are not implemented.
- **Spec:** `docs/MASTER_SPEC.txt`, sha256 `7c63619712f32d53c9436d5e35bece4dc4a231e8fad31e24eb503598b22eea1a`.
- **Last verified commit:** see `git log`. Host evidence:
  - `evidence/host/2026-12-03-5c989f2/`:
    - Kotlin: 179 JUnit tests;
    - Swift: 24 tests (6.4.3 and 6.3.3);
    - differential: 1 278 checks;
    - mutation smoke: 8/8 caught.
  - All passing.
  - Details in TEST_RESULTS 2026-12-03 #17–#29.
- **Repository:** local only, branch `main`, **no remote** (ephemeral container, risk R16).
  The owner named the GitHub repository `pc30cc/Simist`. It is **public**, so nothing is pushed until the owner
  decides D11/D13.
- **Host:** Claude Code cloud container (Linux). No Mac, no phones, no attached machine.
  Android SDK packages are not installed (license not accepted).

## Status by category (as of this commit)

| Category | Items |
|---|---|
| **Implemented and host-tested** (AUTOMATED_TEST_VERIFIED, Linux host only) | LF1 framing (Kotlin, Swift; 39 vectors + property); EV1 envelope validation rev 2 (Kotlin, Swift; 114 vectors, 20 000-input fuzz, differential vs official Python runtime, mutation smoke); constants parity; envelope.proto v1.0 codegen (javalite, swift-protobuf, Python for tests); Android and iOS capability evaluators |
| **Incomplete implementation** | Hello/version negotiation (no negotiation function, no version-pair vectors). Secure session / authenticated pairing (WP-B02: candidate only, ADR-0005 checklist open). BLE transport (WP-B03: not started). Reconnect/diagnostics link (B04). SMS/call/media (C01–C03: not started) |
| **Native targets not yet built** | Android `:app` diagnostics APK (never built: SDK license, D12). iOS app (never compiled: no Mac/Xcode; only `swiftc -parse` ran). The SwiftPM package (protocol/core) is built on Linux only, which is not an iOS build |
| **Physical tests blocked by missing hardware** | DIAG-001 on real phones; every G1/G2 test; E-MEDIA-0 (also needs a consenting third line) |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | BLOCKED: authenticated pairing (B02) and BLE transport (B03) **not implemented**; native apps **not built**; **no devices**. Hardware alone would not unblock it |
| G2-CONTROL | BLOCKED: C01/C02 not implemented; devices; documented route CONDITIONAL |
| G2-MEDIA | BLOCKED: no supported production path established (ADR-0006 rev 2); devices; D04 |
| G2-LIFECYCLE | BLOCKED: C04 not implemented; devices |
| G3–G7 | not started |

## Capability flags
- All 23 flags: verification = none. Documentation status is in FEASIBILITY.md.
- Downlink capture and uplink injection are evaluated separately (ADR-0006).

## Next actions
1. Owner:
   - D12: Android SDK license in this container, or build locally.
   - D02 + an attached machine: Mac and phones.
   - D11/D13: Simist visibility (make it private, or explicitly authorize a public push).
   - D04: only if LAB-001 is wanted.
2. Smallest executable task without new authorization: Hello/version negotiation (B01b).
   That means a pure negotiation function in Kotlin and Swift, version-pair golden vectors
   (supported, minor-skew, major-mismatch), and differential coverage.
3. After D12: run `scripts/build-android.sh development debug` and record the first APK.
   After a Mac is attached: run `scripts/build-ios.sh simulator debug`.

## Resume
Use Prompt P10 (spec §37). Run `scripts/doctor.sh` first: tools installed in this session
may be gone. These were Swift in `/root/swift-6.4.3` and `/root/swift-6.3.3`, Android
cmdline-tools in `/root/android-sdk`, and the Python venv in `build/differential`.
