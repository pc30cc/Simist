# Project state

## Summary
- **Phase:**
  - Phase A is complete (G0 passed).
  - B01 is accepted only for its bounded host-side parts (LF1, EV1 validation).
  - Hello/version negotiation (B01b) is unfinished. B02/B03 are not implemented.
- **Spec:** `docs/MASTER_SPEC.txt`, sha256 `7c63619712f32d53c9436d5e35bece4dc4a231e8fad31e24eb503598b22eea1a`.
- **Last verified commit:** see `git log`.
  - Host evidence: `evidence/host/2026-12-03-5c989f2/` (TEST_RESULTS 2026-12-03 #17–#29). It contains:
    - Kotlin: 179 JUnit tests;
    - Swift: 24 tests (Linux 6.4.3 and 6.3.3);
    - differential: 1 278 checks;
    - mutation smoke: 8/8 caught.
  - Native and device results: TEST_RESULTS 2026-12-04 #30–#41.
- **Repository:** `origin` = github.com/pc30cc/Simist (**private**), branch `main`, pushed (D13 done).
  Licence still undecided (D11).
- **Hosts:**
  - **Claude Code cloud container (Linux):** Android SDK installed after the owner accepted the licence (D12):
    platforms 37.0/37.2, build-tools 36.0.0.
  - **Owner's Mac via Desktop Commander:** Intel, macOS 26.7.1, Xcode 26.4, XcodeGen 2.46.0, owner's Android SDK.
    See `docs/environment.md`.
  - **Phones** connected to that Mac:
    - Samsung SM-A185N, Android 17, **no SIM**;
    - iPhone19,7, iOS 27.2.1.

## Status by category (as of this commit)

| Category | Items |
|---|---|
| **Implemented and host-tested** (AUTOMATED_TEST_VERIFIED) | LF1 framing (Kotlin, Swift); EV1 envelope validation rev 2 (vectors, fuzz, differential vs the official Python runtime, mutation smoke); constants parity; envelope.proto v1.0 codegen; Android and iOS capability evaluators. **Swift package also passes on macOS (Swift 6.3, 24 tests)** |
| **Native builds** (BUILD_VERIFIED) | Android `:app` diagnostics APK: container (#32) and owner's Mac (#37). iOS app: simulator and generic-device Debug builds, **unsigned**, Xcode 26.4 (#34, #35) |
| **On a real device** (DEVICE_VERIFIED, diagnostics only) | DIAG-001 Android: installed on SM-A185N; all 23 capability rows match the documented expectation (`evidence/EV-DIAG-001-android-1.json`). This proves the app runs and reports honestly. It tests no feature |
| **Blocked on device** | DIAG-001 iOS: no signing team (D14), and Xcode 26.4's developer disk image has no variant for iPhone19,7. Xcode 27 needs Apple silicon, and this Mac is Intel (R19). Record: `evidence/EV-DIAG-001-ios-1.json` |
| **Incomplete implementation** | Hello/version negotiation (B01b). Secure session / pairing (B02: ADR-0005 candidates only). BLE transport (B03). Reconnect (B04). SMS / calls / media (C01–C03) |
| **Physical tests still blocked** | Every G1/G2 test. SMS/calls need a SIM in the gateway phone. E-MEDIA-0 needs a consenting third line. LAB-001 needs D04 |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | BLOCKED. Missing: B01b, B02 and B03 implementation; the iOS app on a device (D14) |
| G2-CONTROL | BLOCKED: C01/C02 not implemented; no SIM in the gateway phone |
| G2-MEDIA | BLOCKED: no supported production path (ADR-0006 rev 2). Third-party Tether report noted (X13). LAB-001 needs D04; third line missing |
| G2-LIFECYCLE | BLOCKED: C04 not implemented |
| G3–G7 | not started |

## Capability flags
- All 23 flags: verification = none for features. The Android diagnostics build reported every flag as expected
  on one real phone (EV-DIAG-001-android-1). That is the evaluator's behaviour, not a feature result.
- Downlink capture and uplink injection are evaluated separately (ADR-0006).

## Next actions
1. **Owner:**
   - **D14:** choose the Apple Developer team for local signing, and the iPhone/Mac pair for device runs. Either
     an Apple silicon Mac with Xcode 27.2, or an iPhone model that Xcode 26.4 supports, connected to this Mac.
   - **D02:** a test SIM (consenting line) in the gateway phone; later, the third handset.
   - **D04:** whether LAB-001 may start. Its first step (H1) is one read-only `dumpsys` command on the gateway
     phone.
2. **Smallest executable task without new authorization:** Hello/version negotiation (B01b). That means a pure
   negotiation function in Kotlin and Swift, version-pair golden vectors, and differential coverage.
3. **After D14:**
   - install the signed iOS diagnostics app;
   - record `EV-DIAG-001-ios-2`.
4. **After B01b + B02:** start the B03 BLE slice. Tether's L2CAP-primary / GATT-fallback design is an input to
   evaluate, not to copy (`docs/product/tether-review.md`).

## Resume
- Use Prompt P10 (spec §37).
- Run `scripts/doctor.sh` first: tools installed in this session may be gone. They were:
  - Swift in `/root/swift-6.4.3` and `/root/swift-6.3.3`;
  - the Android SDK in `/root/android-sdk`;
  - the Python venv in `build/differential`.
- On the Mac: work only in `~/simist-work`. Fetch the source as a GitHub tarball of the pushed commit (the Mac's
  git has no access to the private repo). Run builds with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Set `SC_SOURCE_COMMIT` for `build-ios.sh`.
