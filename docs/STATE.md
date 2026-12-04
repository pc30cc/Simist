# Project state

## Summary
- **Phase:**
  - Phase A is complete (G0 passed).
  - B01 is accepted only for its bounded host-side parts (LF1, EV1 validation).
  - Hello/version negotiation (B01b, NV1) is implemented and host-tested in both languages (2026-12-04).
  - B02: the library decision is recorded (ADR-0005 rev 3 recommends `snow` ≥ 0.10.2; status PROPOSED); no
    session code yet — the crypto spike is sequenced after B03.
  - B03: the host slices are implemented and host-tested (LK1 link state machine; `UnitTransport`/`RecordLink`
    data plane; `BoundedUnitQueue` backpressure; the LT1 link probe). The GATT adapters are implemented: the
    Android GATT server is built, installed and **advertising on the gateway phone**; the iOS central is built,
    signed and **installed on the iPhone**. The LT1 device run waits for the app to be opened on the iPhone.
  - The owner set the development direction (D04, 2026-12-04): build the full feature set, including the
    debugging-assisted call-audio helper route. It is our own implementation; see BACKLOG "Plan".
- **Spec:** `docs/MASTER_SPEC.txt`, sha256 `7c63619712f32d53c9436d5e35bece4dc4a231e8fad31e24eb503598b22eea1a`.
- **Last verified commit:** see `git log`.
  - Host evidence: `evidence/host/2026-12-03-5c989f2/` (TEST_RESULTS 2026-12-03 #17–#29). It contains:
    - Kotlin: 179 JUnit tests;
    - Swift: 24 tests (Linux 6.4.3 and 6.3.3);
    - differential: 1 278 checks;
    - mutation smoke: 8/8 caught.
  - Native and device results: TEST_RESULTS 2026-12-04 #30–#48.
  - Latest host results (2026-12-04): Kotlin `:protocol` 226 tests, Swift 55 + 10, differential 1 278 / 0,
    mutation smoke ****16/16**** (`evidence/host/2026-12-04-56ada88/`); TEST_RESULTS #59, #63, #64.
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
| **Native builds** (BUILD_VERIFIED) | Android `:app` APK with the GATT server and link test: container and owner's Mac (#59, #61). iOS app with the CoreBluetooth central: **signed** generic-device Debug build with the owner's team (#55, #60, #65) |
| **On a real device** (DEVICE_VERIFIED, diagnostics only) | DIAG-001 Android: installed on SM-A185N; all 23 capability rows match the documented expectation (`evidence/EV-DIAG-001-android-1.json`). This proves the app runs and reports honestly. It tests no feature |
| **On a real device, partial** | iOS: the signed app is **installed** on the iPhone (TR #58, #60, #65) through the lockdown installation service. It cannot be launched from the Mac (no developer disk image for this iPhone in Xcode 26.4, R19); it must be opened by hand. DIAG-001 iOS rows and the LT1 run are recorded from the device log once it is opened. Android: the GATT server opened and **BLE advertising started** on the gateway phone (#61); no central has connected yet |
| **Implemented and host-tested, new** | NV1 version negotiation (Kotlin + Swift): 25 golden vectors, property tests, mutation smoke. LK1 link lifecycle state machine (Kotlin + Swift): pure/deterministic, session-epoch anti-stale guard, 12 tests each + constants parity. `UnitTransport` + `RecordLink` LF1 data plane (Kotlin + Swift): 8 tests each over an in-memory loopback. Mutation smoke 13/13 (`packages/protocol/LINK.md`; TR #51–#54) |
| **Lab measurement** | LAB-001 H1 PASS: the gateway phone's shell uid holds `CALL_AUDIO_INTERCEPTION` and `CAPTURE_AUDIO_OUTPUT`, and the telephony TX/RX audio paths exist (`evidence/EV-LAB-001-H1-android-1.json`). Grants only, no call tested |
| **Incomplete implementation** | Secure session / pairing (B02: **ADR-0005 rev 3** recommends candidate A, `snow` ≥ 0.10.2; checklist items 1–2 answered as desk work; the FFI/interop spike is sequenced after B03). BLE transport (B03: the LK1 **state machine** and the `UnitTransport`/`RecordLink` **data plane** are host-done; readiness/backpressure, the driver, and the device adapters — Android GATT server, iOS CoreBluetooth central, then L2CAP CoC — are pending, the device parts on D14). Reconnect (B04). SMS / calls / media (C01–C03) |
| **Physical tests still blocked** | Every G1/G2 test. SMS/calls need a SIM in the gateway phone. E-MEDIA-0 needs a consenting third line. LAB-001 needs D04 |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | BLOCKED. Missing: B02 (secure session) and the authenticated B03 link; the LT1 device run (transport only, not G1 evidence) waits for the iPhone app to be opened |
| G2-CONTROL | BLOCKED: C01/C02 not implemented; no SIM in the gateway phone |
| G2-MEDIA | BLOCKED: no supported production path (ADR-0006 rev 2). LAB-001 is started and H1 passed on our phone; H2–H4 need a live call; third line missing |
| G2-LIFECYCLE | BLOCKED: C04 not implemented |
| G3–G7 | not started |

## Capability flags
- All 23 flags: verification = none for features. The Android diagnostics build reported every flag as expected
  on one real phone (EV-DIAG-001-android-1). That is the evaluator's behaviour, not a feature result.
- Downlink capture and uplink injection are evaluated separately (ADR-0006).

## Next actions
1. **Owner:**
   - On the iPhone, open **SIM Companion (dev)** once and tap **Allow** for Bluetooth. The link test starts by
     itself; keep the app on screen for about two minutes. Keep the Android phone's app open (it is advertising).
   - A SIM in the gateway phone, when you decide. Until then SMS/call/audio code is built and host-tested only.
2. **Next tasks (BACKLOG "Plan"):**
   - B02 secure-session **decision done** (ADR-0005 rev 3: candidate A, `snow` ≥ 0.10.2); the crypto
     implementation spike is deferred to after B03 so no Rust/NDK toolchain is added before the link is proven;
   - **B03 BLE link (in progress)**: host slices and the **GATT adapters** are done (`LINK.md`); both apps are
     installed. Next: the LT1 device run (one hand launch on the iPhone), then the LK1 driver over GATT, reconnect
     pacing, and L2CAP CoC after GATT control works;
   - the LAB-001 helper probe (no call needed);
   - C02 and C01 code.
## Resume
- Use Prompt P10 (spec §37).
- Run `scripts/doctor.sh` first: tools installed in this session may be gone. They were:
  - Swift in `/root/swift-6.4.3` and `/root/swift-6.3.3`;
  - the Android SDK in `/root/android-sdk`;
  - the Python venv in `build/differential`.
- On the Mac: work only in `~/simist-work`. Fetch the source as a GitHub tarball of the pushed commit (the Mac's
  git has no access to the private repo). Run builds with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Set `SC_SOURCE_COMMIT` for `build-ios.sh`.
- iOS device: signed build with `DEVELOPMENT_TEAM=<owner's usual team> -allowProvisioningUpdates` (command line
  only), package `Payload/SimCompanion.app` as an .ipa, install with `~/simist-work/tools/sc-ios-install install`
  (`scripts/mac/sc-ios-install.c`), check with `… verify com.example.simcompanion.companion.dev`. Read results
  with `scripts/mac/capture-lt1.sh`.
