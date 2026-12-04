# Project state

## Summary
- **Phase:**
  - Phase A is complete (G0 passed).
  - B01 is accepted only for its bounded host-side parts (LF1, EV1 validation).
  - Hello/version negotiation (B01b, NV1) is implemented and host-tested in both languages (2026-12-04).
  - B02: the library decision is recorded (ADR-0005 rev 3 recommends `snow` ≥ 0.10.2; status **PROPOSED**). The
    spike runs end to end (2026-12-04): `packages/secure-session` (Rust wrapper over `snow` =0.10.3, XKpsk3 pairing,
    KK reconnect, fail-closed; TR #90), UniFFI 0.33.0 bindings for Kotlin (JNA) and Swift with the published vectors
    replayed through both (TR #91–#93), the Android `.so` (16 KB pages) and the iOS xcframework built on the Mac with
    isolated toolchains (TR #93, #95), and `NoiseLinkAuthenticator` in the LK1 handshake slot of both apps (TR #94,
    #95). **First authenticated LK1 sessions between the two phones** over debug fixture keys (TR #96,
    `evidence/EV-B02-LK1N-1.json`): pairing, KK reconnect and a refused RECONNECT passed; the run also found that
    the gateway stopped advertising after a refused handshake (fixed in d8b73ea, TR #97). Run 2 (TR #98,
    `EV-B02-LK1N-2.json`) confirmed that fix and found two defects: with a wrong PSK the companion pinned the
    gateway before key confirmation (XKpsk3's initiator writes the PSK message and cannot know whether it was
    accepted), and the gateway advertised again only at its discovery timeout after a refusal. Both fixed in
    80e53c4 (the initiator pins only when the peer's first record opens; TR #100) and **run 3 passed all six cases**
    (TR #101, `EV-B02-LK1N-3.json`). These are **not G1 evidence**: there is no product pairing (QR, single-use
    PSK) and keys live in memory only (ADR-0005 items 3 and 6).
  - B03: the host slices are implemented and host-tested (LK1 link state machine; `UnitTransport`/`RecordLink`
    data plane; `BoundedUnitQueue` backpressure; the LT1 link probe). The GATT adapters are implemented: the
    Android GATT server and the iOS central are built and installed, and the **LT1 link test PASSED on the two
    real phones** (3 runs × 13/13 steps, ATT MTU 517, records up to 65 536 B; `evidence/EV-B03-LT1-1.json`,
    `EV-B03-LT1-2.json`). It is an unauthenticated transport test with synthetic data, not G1 evidence.
  - Device findings fixed the same day: (1) Android froze the gateway app when it was off screen and its Bluetooth
    callbacks arrived 70 s late (TR #68); the link test now runs in a `connectedDevice` foreground service, stays
    unfrozen in the background (#70) and handles a disconnect there within 14–18 ms (#72, #74). A 40-cycle soak
    with a new connection per cycle passed 40/40 while the gateway was off screen, behind the lock screen and with
    the screen off (#78, `evidence/EV-B03-LT1-3.json`). (2) The iOS Diagnostics screen showed a launch-time Bluetooth state (#67);
    fixed, and the re-check PASSED: all 23 iOS rows as expected (#77, `evidence/EV-DIAG-001-ios-3.json`).
  - **LK1 development session on the phones (2026-12-04):** `LinkDriver` (Kotlin + Swift) runs the LK1 lifecycle
    over GATT in both apps: discovery, connection, the handshake slot, NV1, READY, reconnect pacing, liveness
    (heartbeat / silence → DEGRADED) and capability reports. The handshake slot holds `DevelopmentNoAuthentication`,
    so these sessions are **unauthenticated transport tests, never G1 evidence**. iPhone17,2 ↔ SM-A185N: READY with
    NV1 1.0, Ping/Pong, capability reports exchanged (gateway 19 reports, iPhone 10); reconnect PASS after iPhone
    relaunches (×6) and after gateway force-stops of 15 s (×3) and 120 s (×1). The force-stop cases first FAILED
    (the LE link outlived the gateway process, TR #82) and pass since the fix (2cae74e, TR #86;
    `evidence/EV-B03-LK1-1.json`, `EV-B03-LK1-2.json`). Liveness with a hung (SIGSTOP) gateway PASS (TR #87); the gateway's false DEGRADED after
    its own pause was fixed in c61b450 and re-checked on the phones (TR #88, `EV-B03-LK1-3.json`). The session stays READY with the
    gateway app in the background for 180 s (TR #89).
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
  - Latest host results (2026-12-04, TR #100): Kotlin `:protocol` 269 + `:securesession` 15 + `:core` 12 tests
    (container), Swift 111 tests in 15 suites (container `/root/swift-6.3.3`, and on the Mac TR #101),
    `test-protocol.sh` exit 0 (differential 1 278 / 0), mutation smoke 20/20 (TR #100), Rust 11 + cargo-deny
    (TR #90–#92). Before: TR #97: Kotlin 267, Swift 109. TR #88: Kotlin 271, Swift 100 in 14 suites (Mac). Earlier: Kotlin `:protocol` 226 tests, Swift 55 + 10, differential 1 278 / 0,
    mutation smoke ****16/16**** (`evidence/host/2026-12-04-56ada88/`); TEST_RESULTS #59, #63, #64.
- **Repository:** `origin` = github.com/pc30cc/Simist (**private**), branch `main`, pushed (D13 done).
  Licence still undecided (D11).
- **Hosts:**
  - **Claude Code cloud container (Linux):** Android SDK installed after the owner accepted the licence (D12):
    platforms 37.0/37.2, build-tools 36.0.0.
  - **Owner's Mac via Desktop Commander:** Intel, macOS 26.7.1, Xcode 26.4, XcodeGen 2.46.0, owner's Android SDK.
    Isolated in `~/simist-work` (no admin rights, TR #93): Rust 1.97.0 (`rust/`), Android NDK r30 (`android-ndk/`).
    See `docs/environment.md`.
  - **Phones** connected to that Mac:
    - Samsung SM-A185N, Android 17, **no SIM**;
    - iPhone19,7, iOS 27.2.1 (install through `sc-ios-install`; launch by hand, R19);
    - iPhone17,2, iOS 27.2.1 (install, launch and log capture from the Mac work, TR #79).

## Status by category (as of this commit)

| Category | Items |
|---|---|
| **Implemented and host-tested** (AUTOMATED_TEST_VERIFIED) | LF1 framing (Kotlin, Swift); EV1 envelope validation rev 2 (vectors, fuzz, differential vs the official Python runtime, mutation smoke); constants parity; envelope.proto v1.0 codegen; Android and iOS capability evaluators. **Swift package also passes on macOS (Swift 6.3, 24 tests)** |
| **Native builds** (BUILD_VERIFIED) | Android `:app` APK with the GATT server and link test: container and owner's Mac (#59, #61). iOS app with the CoreBluetooth central: **signed** generic-device Debug build with the owner's team (#55, #60, #65) |
| **On a real device** (DEVICE_VERIFIED, diagnostics only) | DIAG-001 Android: installed on SM-A185N; all 23 capability rows match the documented expectation (`evidence/EV-DIAG-001-android-1.json`). This proves the app runs and reports honestly. It tests no feature |
| **On real devices** (DEVICE_VERIFIED, transport only) | **LT1 BLE GATT link test PASS** between the iPhone19,7 and the SM-A185N: 3 runs (TR #66, #71), 13/13 steps each, ATT MTU 517 / 512-byte units, 90 031 bytes each way per run, records up to 65 536 B on all channels, byte-equal echoes in order (TR #66, `evidence/EV-B03-LT1-1.json`). **Unauthenticated, synthetic data: not G1 evidence.** The signed iOS app was installed through the lockdown installation service (#58) and opened by hand; it cannot be launched or debugged from this Mac (R19). Gateway in the background: foreground service keeps it unfrozen (#70); a background reconnect is not yet observed. DIAG-001 iOS: **FAIL** on first observation (stale Bluetooth state, #67), fixed build installed, re-check pending |
| **Implemented and host-tested, new** | NV1 version negotiation (Kotlin + Swift): 25 golden vectors, property tests, mutation smoke. LK1 link lifecycle state machine (Kotlin + Swift): pure/deterministic, session-epoch anti-stale guard, 12 tests each + constants parity. `UnitTransport` + `RecordLink` LF1 data plane (Kotlin + Swift): 8 tests each over an in-memory loopback. Mutation smoke 13/13 (`packages/protocol/LINK.md`; TR #51–#54) |
| **Lab measurement** | LAB-001 H1 PASS: the gateway phone's shell uid holds `CALL_AUDIO_INTERCEPTION` and `CAPTURE_AUDIO_OUTPUT`, and the telephony TX/RX audio paths exist (`evidence/EV-LAB-001-H1-android-1.json`). Grants only, no call tested |
| **Incomplete implementation** | Secure session / pairing (B02: **ADR-0005 rev 3** recommends candidate A, `snow` ≥ 0.10.2, PROPOSED; the spike runs on the phones with debug fixture keys and passed all six device cases, TR #90–#101; pairing/QR, key storage, explicit session close and zeroization, CI builds and the licence review R22 are open). BLE transport (B03: the LK1 state machine, the `UnitTransport`/`RecordLink` data plane, `BoundedUnitQueue` backpressure and the GATT device adapters are done, and the unauthenticated GATT transport passed LT1 on the phones; the LK1 driver over GATT with reconnect pacing and liveness is built and was run on the phones, unauthenticated
(TR #82, #86); authentication (B02) and L2CAP CoC are pending). Reconnect (B04). SMS / calls / media (C01–C03) |
| **Physical tests still blocked** | Every G1/G2 test. SMS/calls need a SIM in the gateway phone. E-MEDIA-0 needs a consenting third line. LAB-001 needs D04 |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | BLOCKED. Missing: the product side of B02: pairing (QR, single-use PSK; ADR-0005 item 3), key storage (item 6) and ADR-0005 acceptance. The LK1 link now authenticates over the Noise handshake between the real phones, but only with debug fixture keys (TR #96, #98, #101), which is not G1 evidence; the transport and lifecycle work on the phones (LT1 TR #66; LK1 TR #86–#89) |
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
   - Nothing is needed for the current link work: keep both phones connected to the Mac. The screens were not
     locked or turned off (your instruction); a locked-screen / Doze run of the LK1 session needs your go-ahead.
   - A SIM in the gateway phone, when you decide. Until then SMS/call/audio code is built and host-tested only.
2. **Next tasks (BACKLOG "Plan"):**
   - **B03 BLE link (in progress)**: the GATT adapters and the LK1 driver over GATT are done and run on the phones
     (unauthenticated; TR #82, #86–#89). Next: a locked-screen / Doze run and range check (B04, R20; needs the
     owner's go-ahead to lock the screens), then L2CAP CoC;
   - **B02 (spike passed on the phones, TR #90–#101)**: next the pairing design (ADR-0005 item 3: who shows the
     QR, single-use PSK with expiry, prologue contents, the companion's fallback from RECONNECT to PAIRING when
     the gateway lost its pin, and a refusal signal so the companion need not wait for its 5–15 s timeouts, R23),
     key storage (item 6: Android Keystore, iOS Keychain), explicit session close and zeroization (item 5),
     trimming the JNA ABIs and R8 rules, and the builds as CI jobs;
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
