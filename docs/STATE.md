# Project state

## Summary
- **Phase:**
  - Phase A is complete (G0 passed).
  - B01 is accepted only for its bounded host-side parts (LF1, EV1 validation).
  - Hello/version negotiation (B01b, NV1) is implemented and host-tested in both languages (2026-12-04).
  - B02: the library decision is recorded (ADR-0005 rev 3 recommends `snow` ≥ 0.10.2; status PROPOSED); no
    session code yet — the crypto spike is sequenced after B03.
  - B03: the host slices are implemented and host-tested (LK1 link state machine; `UnitTransport`/`RecordLink`
    data plane). No device transport yet.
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
  - Latest host results (2026-12-04): Kotlin `:protocol` 218 tests, Swift 41 + 10, differential 1 278 / 0,
    mutation smoke **13/13** (`evidence/host/2026-12-04-d1cdc1a/`); TEST_RESULTS #49–#54.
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
| **Blocked on device** | DIAG-001 iOS: the team is now known (the owner's usual team for this iPhone), but Xcode has **no Apple ID account signed in**, so no profile can be created (TR #44). Separately, Xcode 26.4's developer disk image has no variant for iPhone19,7, which limits debug/launch from Xcode (R19). Record: `evidence/EV-DIAG-001-ios-1.json` |
| **Implemented and host-tested, new** | NV1 version negotiation (Kotlin + Swift): 25 golden vectors, property tests, mutation smoke. LK1 link lifecycle state machine (Kotlin + Swift): pure/deterministic, session-epoch anti-stale guard, 12 tests each + constants parity. `UnitTransport` + `RecordLink` LF1 data plane (Kotlin + Swift): 8 tests each over an in-memory loopback. Mutation smoke 13/13 (`packages/protocol/LINK.md`; TR #51–#54) |
| **Lab measurement** | LAB-001 H1 PASS: the gateway phone's shell uid holds `CALL_AUDIO_INTERCEPTION` and `CAPTURE_AUDIO_OUTPUT`, and the telephony TX/RX audio paths exist (`evidence/EV-LAB-001-H1-android-1.json`). Grants only, no call tested |
| **Incomplete implementation** | Secure session / pairing (B02: **ADR-0005 rev 3** recommends candidate A, `snow` ≥ 0.10.2; checklist items 1–2 answered as desk work; the FFI/interop spike is sequenced after B03). BLE transport (B03: the LK1 **state machine** and the `UnitTransport`/`RecordLink` **data plane** are host-done; readiness/backpressure, the driver, and the device adapters — Android GATT server, iOS CoreBluetooth central, then L2CAP CoC — are pending, the device parts on D14). Reconnect (B04). SMS / calls / media (C01–C03) |
| **Physical tests still blocked** | Every G1/G2 test. SMS/calls need a SIM in the gateway phone. E-MEDIA-0 needs a consenting third line. LAB-001 needs D04 |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | BLOCKED. Missing: B02 and B03 implementation; the iOS app on a device (Xcode account, D14) |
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
   - Sign in to Xcode on the Mac (Settings → Accounts) with the Apple ID of your usual team. Alternatively, run
     the app once from Xcode with that team. After that, the iOS install proceeds from the command line.
   - A SIM in the gateway phone, when you decide. Until then SMS/call/audio code is built and host-tested only.
2. **Next tasks (BACKLOG "Plan"):**
   - B02 secure-session **decision done** (ADR-0005 rev 3: candidate A, `snow` ≥ 0.10.2); the crypto
     implementation spike is deferred to after B03 so no Rust/NDK toolchain is added before the link is proven;
   - **B03 BLE link (in progress)**: the LK1 **state machine** and the `UnitTransport`/`RecordLink` **data plane**
     are host-done (`LINK.md`); next the device adapters — GATT first, then L2CAP CoC — with their flow control and
     the driver that wires them to the state machine. The Android GATT server can be built now; running the link
     end to end needs the iOS app on the iPhone (D14);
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
