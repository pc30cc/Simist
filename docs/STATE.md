# Project state

## Summary
- **Phase:**
  - Phase A is complete (G0 passed).
  - B01 is accepted only for its bounded host-side parts (LF1, EV1 validation).
  - Hello/version negotiation (B01b, NV1) is implemented and host-tested in both languages (2026-12-04).
  - B02: **the owner accepted the design of ADR-0005 (`snow`) and ADR-0007 (one-time QR, 120 s, five attempts, code
    confirmed on both phones) on 2026-12-04** (DECISIONS D15), as the design for further development, not as G1;
    **revision 2 of ADR-0007 (owner, D16) drops the code comparison: QR only.** The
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
    (TR #101, `EV-B02-LK1N-3.json`). These fixture-key runs are **not G1 evidence**.
  - **B02 pairing (2026-12-04; ADR-0007 and `packages/protocol/PAIRING.md`, design ACCEPTED 2026-12-04):** PB1 QR bootstrap (74-byte
    payload: attempt id, gateway static key, fresh PSK; single-use 120 s window closed after five failures; attempt id
    bound into the XKpsk3 prologue; six-digit code from the handshake hash, shown only at READY), stored trust (TR1:
    Android AES-256-GCM under a Keystore key in no-backup storage, data excluded from backup and device transfer; iOS
    Keychain, this device only, cleared on a fresh install), `PairingFlow` (the peer is stored only when the user
    confirms the code), and the pairing UI on both apps (development UI: the gateway's QR with `FLAG_SECURE`, the
    iPhone's camera scanner, code comparison, unpair). Host-tested in both languages (TR #102, #104). On the phones:
    PB1 with a fixture QR, run 1 found the iPhone showing codes for refused handshakes (fixed 250b3ec), run 2 passed
    7/7 (TR #103, #105; `EV-B02-PAIR-1/-2`); the apps' own pairing with the QR read from the gateway's screen and the
    code confirmed by a debug switch (QA-001/QA-002, TR #105, #106, #109, #110; `EV-B02-PAIRQA-*`). QA run 2 found
    that the gateway's unpair and 'Codes differ' left its session answering the iPhone for 41 s (fixed 3fb2653:
    Close(SHUTDOWN), session dropped at once); a pairing by a person was prepared but nobody paired (TR #108), and it
    showed the unpaired iPhone offering an unauthenticated session, which the gateway refused (changed 742d3db: no
    such session once a phone has a pairing). Both changes then passed on the phones: QA run 3 on 3fb2653 9/9 and QA
    run 4 on 742d3db 10/10 (TR #109, #110; the iPhone logs the gateway's Close 35–59 ms after its unpair or rejection,
    no Pong after; a revoked iPhone starts no session). A phone that never paired runs the session without
    authentication only in a debug build and only when asked (522d534); on the phones (TR #112) the iPhone with a
    stored record ignored that opt-in, the gateway without a pairing or the opt-in started nothing (auth gate run
    U1–U4 4/4, `EV-B02-AUTHGATE-1`), and QA run 5 on 522d534 passed 10/10. The gateway's stored key passed its
    restart / reinstall / restore checks (TR #113, `EV-B02-KEYSTORE-1`, K1–K5 5/5: no ALLOW_BACKUP, record in
    `no_backup/`, a reinstall removes it, an old sealed record written back does not open → REPAIR_REQUIRED).
    **A person paired the phones** (TR #114, `EV-B02-PAIRHUMAN-1`): camera scan of the gateway's QR, code 225715
    compared and confirmed on both phones, both PAIRED, and after a restart both reconnected from their stored trust;
    no switch, no QR text from the Mac, no unauthenticated session. The phones are left PAIRED. The automated runs are
    **not G1 evidence**; the person-run pairing is, but G1 also needs the open items of the G1 row. The iPhone's
    reinstall run (TR #115, `EV-B02-IOSREINSTALL-1`): after an uninstall and install the old pairing was gone and a
    person paired again, but the log cannot tell whether the app or iOS removed the Keychain item; the owner asked that
    the app do it and show it (D15).
    **ADR-0007 revision 2 (owner, D16; 0b507cf):** no code to compare and no confirm button: each app stores the
    pairing itself when the PAIRING session reaches READY (key confirmation on both sides); the gateway consumes its
    window atomically, so of two PAIRINGs on one QR only the first can pair and a message 3 after the window closed is
    refused and pins nothing; the debug confirm switches are removed from both apps. What revision 2 gives up (someone
    who sees the QR within its 2 minutes and is in range can pair first; a substituted QR) is in ADR-0007. The iPhone
    binds its Keychain record to a random install id in its own container (excluded from backups) and, once per launch,
    deletes a record that is not this install's and logs it. Both apps are portrait only (8dec43f). Host-tested (TR
    #116), built on the Mac (TR #117, #120) and **run on the phones with the owner on f68ade2**: iPhone reinstall run 2
    J0–J6 **7/7** (TR #121, `EV-B02-IOSREINSTALL-2`: after an uninstall and install the app itself found the old
    Keychain item, deleted it and logged it; the owner paired by the QR alone before and after, no code, no button)
    and the QR-only QA run R0–R8 **9/9** (TR #122, `EV-B02-QRONLY-1`: consumed, expired, cancelled and wrong QRs
    refused and nothing stored; FLAG_SECURE; unpair closes the session; leak check 0). The phones are left unpaired.
  - **Owner decision D19 (2026-12-04) and its work, host side** (DECISIONS D19; TR #127–#131):
    - QR-only pairing stays the product path (no code comparison, no confirm button, no auto-confirm).
    - **CI** on GitHub-hosted standard runners (`.github/workflows/ci.yml`, `docs/CI.md`): host tests, the Android
      debug build with unit tests and lint, the iOS xcframework, the Swift tests on macOS and the unsigned simulator
      build. Run 1 found the simulator build linking x86_64 (fixed c500018); run 2 and later green (TR #127, #128).
      Build and host evidence only, never device evidence.
    - **`snow` key state:** accepted as a limited exception for development and internal tests only, **not fixed**:
      `docs/security/RA-001-snow-key-state.md` (versions, unwiped structures, mitigations, review 2027-01-04 at the
      latest and before any test with outside users, exit condition and fallback, upstream mcginty/snow#203).
    - **Key lifetime (our own copies):**
      - the control session is renewed by Close(SHUTDOWN) and RECONNECT after 1 hour, deferred while the link is in use
        (e6ab944; LINK.md 5.1);
      - the static private keys are read from the Keystore/Keychain record for each handshake and our copy is zeroed
        once the handshake object exists; the pairing objects keep public keys only (6c7285f).
      Neither is a wipe of `snow`'s internal copies (RA-001).
    - **Replay probe** for the phones (0328e9a): a debug build re-sends its last sealed record; host tests show it
      refused and the link reconnecting.
    - **G1 PASSED on 2026-12-04** (GATES.md; integration lead, owner review pending), within RA-001's limit: the full
      G1 run on ab6f0c7 with the owner's QR pairing by camera (TR #143, EV-B02-G1-1) and the run of TR #140.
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
  - **2026-12-06/07, owner decisions D21–D25 and what is on main (host-tested only; nothing below is
    DEVICE_VERIFIED):**
    - D22 (ADR-0010 accepted, recommended options): three iPhone switches, all off by default, merged and host-tested:
      switch 1 ring-only CallKit with `answeredElsewhere`, switch 2 Recents plus `INStartCallIntent` (merged ba10686,
      TR #208, with NF-1: a refused CallKit report becomes a notification, a refused tap goes to the gateway once);
      switch 3 the Contact Provider list in the opt-in `apps/ios/project-contacts.yml` build with one App Group,
      `Contact.stable_id` (salted, per pairing epoch) and the gateway's contacts observer (merged f2b1b47, TR #210).
      The Settings and setup screens for the switches wait for the UI branch. The App Group is not registered (owner).
      Built on the Mac on 51b3f91 with Xcode 26.4 (TR #212: signed default build with the D22 Info.plist keys, unsigned
      contacts build, ContactProvider linked weakly); not on the pinned 27.2, which the Mac does not have.
    - D23 (commercial quality): ADR-0011 (PROPOSED, merged 32d6b13) on the commercial call-audio route: S0 first (SMS
      and call control; voice stays on the Android phone), an HFP accessory evaluation (EVAL-ACC-0), the lab route for
      the lab only; eight owner decisions (kb-fa/04 row 15).
    - Audio r2 (owner request to learn from 2tell-old's iPhone audio, D18 rules): U2 and U8 merged de38078 (TR #209: the
      lab bridge connects, INTERNET in the lab manifest only and checked by `check-lab-isolation.sh`; LAB-001 media and
      G2-MEDIA run tooling); U1, U3, U4 and U6 merged 844fd0a (TR #211: a send queue that drops stale media before
      sealing, engine recovery in one budget, mute before capture, the r2 playout rules prototyped with the trace check
      pinned). **The U6 gate FAILED (13 bounds), so U7 (changing the pinned jitter buffer) is not started.** U5
      (gateway timing, lab only) merged 45531de (TR #214: frame timing figures, a codec warm-up before the MEDIA offer,
      the lab helper's capture backlog guard measuring only unless a lab launch extra asks it to trim). Host only; nothing
      of it has run on a phone. G2-MEDIA stays BLOCKED.
    - D25 (it must feel as if the SIM were in the iPhone): plan `docs/product/NATIVE-FEEL.md` and kb-fa/11 (merged
      28cf965), with honest limits per item.
    - D21 (UI before the core is complete, debug builds only): `claude/ws-u-ui` (30df9c4) was **merged into main on 2026-12-07 (9ecd7d37, owner decision D28)** after a full mutation smoke of the branch head from clean clones (994 of 994 caught, TR #235) and checks on the merged tree (TR #236). The UI is still debug-only (D21): the product preview opens from a debug tab; final UI, store text and full-calling copy stay behind their gates. Since merged: the admin panel (6fbe4dd4, D30, TR #237), the D35 icons with D36/D37 (bc17e384) and NF-3 (4b1c9a30, D38; TR #238), the D34 language removal (`claude/d34-languages` e1ac9743: zh-Hans, id and ur removed from both apps; TR #240, merge TR #241) and NF-3 in the shell with D38 item 3 (`claude/nf3-shell` ba9e593e, TR #242; host and CI only, not on a phone). Then the brand files and their validator (ADR-0014 S1, `claude/brand-s1` 87ff3ff7: the placeholder brand is 2Tell, D36; a guard on today's ids, no app file changed; TR #244, merge TR #245). S2–S5 wait until the owner wants a second brand (D33). **Owner handover 2026-12-08** (kb-fa/14): main cabeffa2 built and installed in place on both phones (TR #246–#247); the owner's findings led to `claude/handover-fixes` (the gateway's development debug icon opens the shell through the alias `shell.ShellLauncher`, MainActivity stays the scripts' explicit target; with a stored pairing the gateway starts the LK1 session after an app update (MY_PACKAGE_REPLACED) and when the shell shows with the link off; TR #248) and `claude/sample-read-marks` (the iPhone sample phone reads in memory; TR #249), both merged as ea0ff2a6 (TR #252). On the phones: the session started by itself after one in-place update of the gateway (TR #251, DEVICE_VERIFIED for that single case); the icon, the shortcut and the sample read marks are not yet confirmed on a phone. The iPhone still opens on the development screens (its Preview tab opens the shell).
    - D24 (web admin and reseller panel, Persian): a separate child session; its API contract (ADR-0012) is on
      `claude/admin-panel`, **merged into main on 2026-12-07 (6fbe4dd4, owner decision D30, TR #237)** after three coordinator review rounds; deployed to the 2Tell Coolify project only, and since 2026-12-07 automatically from main by a server timer when panel paths change (pg_dump first; WS-ADMIN §14.1; the owner's Resend key is set in the panel); N4, N6, N7 and the lookup_v window are OPEN (WS-ADMIN §19). Customer sign-in in the Android gateway (D24 item 9):
      branch `claude/android-signin` (05a31ee, ADR-0013 PROPOSED: INTERNET only in the development debug build, in an
      `:account` module, checked by `scripts/check-network-isolation.sh`), under independent review; **merging it needs
      the owner's agreement** because it adds INTERNET to the gateway's debug build.
    - Handover day (2026-12-08, kb-fa/14): both apps of main e911cfbd installed in place with the owner (TR #260; the
      gateway's session started by itself after the update), then the iPhone only to 32f35b1d (TR #264; it reconnected
      over the stored pairing). Owner requests done on main, not yet seen on a phone by anyone: Persian without region
      names in the Android in-app language list, Vazirmatn for Persian on both apps, "Legal notices", and iPhone names
      from its own Contacts (opt-in). Debug builds only (D21).
- **Spec:** `docs/MASTER_SPEC.txt`, sha256 `7c63619712f32d53c9436d5e35bece4dc4a231e8fad31e24eb503598b22eea1a`.
- **Last verified commit:** see `git log`.
  - Host evidence: `evidence/host/2026-12-03-5c989f2/` (TEST_RESULTS 2026-12-03 #17–#29). It contains:
    - Kotlin: 179 JUnit tests;
    - Swift: 24 tests (Linux 6.4.3 and 6.3.3);
    - differential: 1 278 checks;
    - mutation smoke: 8/8 caught.
  - Native and device results: TEST_RESULTS 2026-12-04 #30–#48.
  - Latest host results (2026-12-04, TR #107, 3fb2653): Kotlin `:protocol` 349 + `:core` 12 tests, Swift 148 tests in
    17 suites (container `/root/swift-6.3.3`, and on the Mac TR #109), `test-protocol.sh` exit 0 (differential
    1 278 / 0), machine-readable results in `evidence/host/2026-12-04-3fb2653/`. Before (TR #104, b2cceaf):
    `:securesession` 26 tests, lint 5 warnings, mutation smoke 37/37 (f580af0), `evidence/host/2026-12-04-b2cceaf/`; Rust 11 + cargo-deny (TR #90–#92). Before:
    TR #100: Kotlin 269 + 15 + 12, Swift 111, mutation smoke 20/20. TR #97: Kotlin 267, Swift 109. TR #88: Kotlin 271, Swift 100 in 14 suites (Mac). Earlier: Kotlin `:protocol` 226 tests, Swift 55 + 10, differential 1 278 / 0,
    mutation smoke ****16/16**** (`evidence/host/2026-12-04-56ada88/`); TEST_RESULTS #59, #63, #64.
- **Repository:** `origin` = github.com/pc30cc/Simist, branch `main`, pushed (D13 done). **Made public by the owner
  on 2026-12-04.** There is still no LICENSE file: the licence is the owner's decision (D11), not chosen here.
- **Hosts:**
  - **Claude Code cloud container (Linux):** Android SDK installed after the owner accepted the licence (D12):
    platforms 37.0/37.2, build-tools 36.0.0.
  - **Owner's Mac via Desktop Commander:** Intel, macOS 26.7.1, Xcode 26.4, XcodeGen 2.46.0, owner's Android SDK.
    Isolated in `~/simist-work` (no admin rights, TR #93): Rust 1.97.0 (`rust/`), Android NDK r30 (`android-ndk/`).
    See `docs/environment.md`.
  - **Phones** connected to that Mac:
    - Samsung SM-A185N, Android 17 (single SIM), one SIM of carrier 1 since 2026-12-06; our app is its default
      phone app since then (the owner's choice for SIM-CONTROL-1);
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
| **Lab measurement** | LAB-001 H1 PASS (`evidence/EV-LAB-001-H1-android-1.json`): the gateway phone's shell uid holds `CALL_AUDIO_INTERCEPTION` and `CAPTURE_AUDIO_OUTPUT`, and the telephony TX/RX audio paths exist. **H2–H4 run with the owner 2026-12-08** (`evidence/EV-LAB-001-H2H4-android-1`, lab build 37c46a84, TR #269): H2 PASS (API answers for the shell uid in a live call, mode 2); H4 PASS by ear at line C (both inject methods routed to the call; the owner heard the synthetic phrase as two bursts; a silent-C control captured only digital silence); H3 UNKNOWN in the report (all four capture methods matched 12/12 with the present flag set, but the scores were lost to a report-tool defect, fixed TR #270). Feasibility only, one phone/build/carrier, over USB adb, by ear at C; **not G2-MEDIA**, not a product claim. **Owner decided (D39, 2026-12-08) to adopt this route in the product** the iTell way (on-device Wireless-debugging self-pairing, no cable). Confirmed 2026-12-08 from iTell's SIM-phone Play app `com.itellapp.android.play` (pulled over USB, installed by Google Play): it uses the self-ADB route — guides the user to turn on Wireless debugging, pairs adbd by mDNS+QR, starts a shell-uid `app_process` helper (`itell_shell`) that holds the call-audio permissions, and uses `WRITE_SECURE_SETTINGS` to keep debugging on across reboot. So the route is Play-viable; WS-SELFADB builds our own version (not iTell's code), design first, device steps with the owner |
| **Incomplete implementation** | Secure session / pairing (B02: **ADR-0005**: candidate A, `snow` =0.10.3, design ACCEPTED by the owner 2026-12-04; the spike runs on the phones and passed all six device cases, TR #90–#105; PB1 pairing, stored keys and the pairing UI are built and run unattended on the phones, TR #102–#113, and a person paired the phones with them, TR #114 (ADR-0007, design ACCEPTED); the iPhone's reinstall run, TR #115; the app's own install binding on the iPhone, QR-only pairing (ADR-0007 rev 2) and zeroization are built and host-tested, TR #116–#119; open: their device runs with the owner, CI builds and the licence review R22). BLE transport (B03: the LK1 state machine, the `UnitTransport`/`RecordLink` data plane, `BoundedUnitQueue` backpressure and the GATT device adapters are done, and the unauthenticated GATT transport passed LT1 on the phones; the LK1 driver over GATT with reconnect pacing and liveness is built and was run on the phones, unauthenticated
(TR #82, #86); authentication (B02) is done. **L2CAP CoC channels (ADR-0008) ran on the phones on 2026-12-05** (TR #158–#161,
`evidence/EV-B03-L2CAP-1.json`): run 3 PASS with BULK channels and debug users only (20 records byte-equal, 135 kbit/s,
median echo 714 ms, a stale offer refused at the channel handshake's first message); the gateway now holds the LE link
for the central (4e06dac) because Android ended it 7.7 s after the last channel closed (run 2). Open: the MEDIA channel of a
call on the phones). **Lifecycle run with the owner on 2026-12-05** (TR #163, `evidence/EV-B04-LIFE-1.json`, observation
only): the gateway keeps the session through screen-off and forced Doze; the iPhone loses it in the background and when
locked (no iPhone background delivery yet) and is READY about 2.4–2.6 s after it is back in front; after a gateway reboot
our app does not start by itself and cannot start before the first unlock; after an iPhone restart the Keychain trust is
used and READY comes 2.1 s after launch; a home-screen launch of the debug iPhone build ran the LT1 soak (S5 FAIL).
**S5 re-check on 1081d1e with the owner** (TR #166–#167, `evidence/EV-B04-S5FIX-1.json`): installed as an update (pairing
kept, nothing deleted); after a force quit, a launch from the icon gave install check passed, PAIRED, RECONNECT, READY
authenticated in 1.78 s, no LT1 line, no unauthenticated attempt: **PASS, DEVICE_VERIFIED for 1081d1e**. This is not a
background result. **Background and lock screen:** root cause found in code and logs (no `bluetooth-central`, a
view-owned session, a new `CBCentralManager` per attempt without restoration, an idle-silence rule) and the design written
(ADR-0009, PROPOSED); coded in WS-B, merged as a8d9bec (TR #170), built on the Mac (TR #172) and **run on the phones
with the owner on 2026-12-05** (TR #173–#174, `evidence/EV-B04-BG-1.json`, synthetic events only, debug builds, PARTIAL):
an event after 60 s and 300 s of silence was received and its notification posted with the iPhone app on screen, in the
background and **locked** (the owner saw each); after a gateway reboot the gateway started itself after the first unlock
and the locked iPhone was READY before the event (seen by the owner); after the gateway went out of range, after the
iPhone's Bluetooth was turned off and on (Settings or Control Center) and after a debug process end, the locked iPhone
came back on its own and an event on the new session arrived. The gateway's recovery after its own Bluetooth went off
and on (B4; fix merged d1a09af, TR #176) was built on the Mac (TR #182) and re-run with the owner (TR #183–#184,
`evidence/EV-B04-BG-2.json`, synthetic events, PARTIAL): in B4, B11 and B12 the gateway came back on its own and the
event after each restore was delivered and seen; the report failed (exit 1) only because the gateway's debug echo Start
was tapped in B12 and the iPhone rejected 45 handshakes. From that run: F8, a paired gateway refuses the echo start
(merged c8770c7, TR #187, host only); F7 (the central's rejection back-off; from a peer's own 12th rejection in a row that
peer is passed over for 300 s at a time while the scan goes on, review rounds 6 and 7), F9 and F11 merged b33fc1e (TR #189), host only; F10
(the run tooling's session start after an install): start script `scripts/mac/lk1-background-start.sh` added (host
syntax check only, not run on a phone). Open: force quit and an iPhone restart need the user to open
the app (after the restart the
app found the gateway in the background, but its connect stayed pending without completing, at least about 20 s and
most likely about 38 s until the owner opened the app (an inference: the capture has no line for the back-off's scan);
corrected in review: the 10 s connect timeout did not end it, EV-B04-BG-1 corrections; change merged
b33fc1e (TR #189), host-tested only, App code compiled only by CI: it helps B9 only if (i) a pending connect completes when it has no deadline, (ii) the gateway's advertising address changes, or (iii) the app runs when the 30 s refresh is due (LINK.md 5.1), each UNKNOWN until the B9/B13 re-run); a synthetic test event in flight when the link drops is
lost (test events are never re-sent; real SMS events would come back with the cursor sync the iPhone runs at each new
session, host code only; a notification for a message recovered that way is merged, 06ab9e8, TR #185, host-tested
only). Found on the way and fixed (merged 6c3e2c2, TR #177, host only): the gateway applied the 90-day sync
window after the page limit, so a first sync could end early. The run tooling for the re-runs (an event after each
restore, B11/B12 gateway Bluetooth variants, timed restarts B9/B13, capture restarts after a reboot) is merged (f27d2d1,
TR #179, host-checked only).
Wording corrected 2026-12-05: in every lifecycle run (TR #163, #166, #173, #183, #196, #198) only the secure control
link was observed. SMS and call control ran once on a real SIM on 2026-12-06, in the foreground only (SIM-CONTROL-1,
TR #203–#206, `evidence/EV-SIM-CONTROL-1-1.json`, PARTIAL: eight cases DEVICE_VERIFIED for that phone, SIM and
carrier 1; C1 passed in the report but is not counted (dialled twice, the run not stopped); C2 FAIL; C0 failed once;
S1 and C3 passed only on a second attempt); not in the background, locked or after a reboot. Cellular audio is not verified in any state. Reconnect (B04). SMS / calls / media (C01–C03) |
| **Physical tests still blocked** | G2-MEDIA and G2-LIFECYCLE (see Gates). E-MEDIA-0 and LAB-001 H2–H4 need a live call with a consenting third line (D04 authorizes the lab); the gateway has a SIM since 2026-12-06, and a consenting line on a separate handset (the owner's own) was used that day. G2-CONTROL's locked, suspended, terminated and reboot variants wait for C04 (G2-LIFECYCLE, BLOCKED) and, for calls, for SC1-F7 (CallKit refused the app on this iPhone). Not blocked, can run now: a clean C1 and C2, the C0 re-check if needed, and a foreground offline variant (public data paths off, cellular service kept; spec E11 asks which offline is meant) |

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03), see GATES.md |
| G1 | **PASSED** (2026-12-04, `docs/GATES.md` G1; integration lead, **owner review pending**), within RA-001's limit. Every case of the G1 run has an automated PASS on ab6f0c7: the owner unpaired-and-paired the phones by scanning the QR with the iPhone's camera (TR #143 P0/P1, report `--p1-at-scan`: the run script began P1 too late for the quick scan, fixed in c3b0da4), restart from stored trust with the key read per handshake (P2), a replayed record refused and a new session 2.5–2.6 s later (P3), three renewals with Close received 3 of 3 (P4, TR #140; in #143 one log line was missing from the capture), default lifetime (P5). Backup, same-phone restore and new-phone transfer not run (reported separately). **Accepted exception, shown separately, not a pass:** `snow` does not wipe its own key state (RA-001, D19 item 3) |
| G2-CONTROL | **Evidence toward the gate; gate not yet decided.** SIM-CONTROL-1 ran once on 2026-12-06 (TR #203–#206, `evidence/EV-SIM-CONTROL-1-1.json`, PARTIAL): one gateway, one SIM of carrier 1, the owner's own line on a separate handset, debug builds ad99a58, the iPhone app in front, commands from its development command screen. DEVICE_VERIFIED for that configuration only: device status (C0), SMS sent with sent and delivery reports (S1), the same operation id again answered as a replay with no second SMS (X1), a stale command refused (X2), an incoming SMS shown and notified on the iPhone (S2), an incoming call answered, held, unheld, sent DTMF and ended (C3, 202314), rejected (C4), a missed call notified (C5). Not counted: C1 (an outgoing call placed and ended from the iPhone; PASS in the report, but dialled twice and the run not stopped, SC1-F11), so no outgoing call is DEVICE_VERIFIED yet. FAIL in the report: S1 and X1 (193457: two taps sent two SMS, the run stopped), C3 (194102: no HOLD, UNHOLD or DTMF sent), C2 (194102: an outgoing call ended by the far end, not clean; still failing), C0 (202314: most likely a capture loss, SC1-F9). E1 host only. Not covered: background, locked, suspended, terminated, reboot and offline variants; other phones, SIMs or carriers; the product UI; call audio (G2-MEDIA). Open findings: SC1-F5 (no repeat-tap guard: two taps sent two SMS), SC1-F6, SC1-F7 (CallKit refused the app on this iPhone), SC1-F8 (the run script's unsalted line-hash prefix; fix on claude/sim-line-hash), SC1-F9 to SC1-F11. C01/C02 are wired to the link's catalogue commands (WS-T, WS-C merged, TR #124, #142); the iPhone's calls and messages screens are in WS-I |
| G2-MEDIA | BLOCKED: no supported production path (ADR-0006 rev 2). LAB-001 is started and H1 passed on our phone; H2–H4 need a live call. Four separate blockers (`docs/lab/CALL-AUDIO-1-capture-and-injection.md`): the technical path is unproven in both directions (H2 can be measured without a SIM, H3/H4 cannot); a live call needs a SIM in the gateway (in place since 2026-12-06) and a consenting far end (any line for H2–H4; a third phone only for the three-device procedure); no product path for a store app; owner decisions (D04, the lab re-pairing, a debug CallKit test call) |
| G2-LIFECYCLE | BLOCKED: C04 not implemented. Observation of the control session only (TR #163, EV-B04-LIFE-1; no SMS or call in any state): READY held with the gateway's screen off and in forced Doze; lost on the iPhone in the background and when locked (IOS_SUSPENDED/LOCKED_DELIVERY NOT_IMPLEMENTED); no gateway start after boot, none before the first unlock. S5 (force quit, icon launch) re-checked on 1081d1e: PASS (TR #166). ADR-0009 background run on a8d9bec (TR #173, EV-B04-BG-1, synthetic events, PARTIAL): delivered on the locked iPhone after 60 s and 300 s of silence and after a gateway reboot; came back on its own after range loss, iPhone Bluetooth off/on and a debug process end; open: gateway Bluetooth off/on (B4), iPhone restart (no READY before the owner opened the app: the background connect stayed pending without completing, the CONNECTING timeout did not end it, EV-B04-BG-1 corrections; why it did not complete is not known, the follow-up is host-tested only), force quit (needs the user, as TN3115 says), no re-send of an event in flight. Still no SMS or call in a background, locked, suspended or reboot state (the foreground run: G2-CONTROL row); not a battery run |
| G3–G7 | not started |

## Capability flags
- All 23 flags: verification = none for features. The Android diagnostics build reported every flag as expected
  on one real phone (EV-DIAG-001-android-1). That is the evaluator's behaviour, not a feature result.
- Downlink capture and uplink injection are evaluated separately (ADR-0006).
- Both apps call their capability evaluator with its default build level, DIAGNOSTICS_ONLY, so their diagnostics
  still report LOCAL_TRANSPORT and SECURE_PAIRING as NOT_IMPLEMENTED (seen in the iPhone's DIAG1 lines of
  EV-B02-AUTHGATE-1), although the development link and pairing run on the phones. When these rows should change is open (BACKLOG B02).

## Next actions

**WS-SELFADB (D39, started 2026-12-08) — the product call-audio route + the full-product push.** S1 design DONE:
`docs/lab/CALL-AUDIO-2-product-route.md` and ADR-0011 Revision 1 (R9 adopted as the product route; honest limits kept
— G2-MEDIA still BLOCKED, no server audio, OEM variance, consent law, Play declaration). **S2 DONE on the host
(a73c1130, TR #271–#273; CALL-AUDIO-2 §11):** new pure-JVM module `apps/android/selfadb` — BoringSSL's SPAKE2 ported
(Apache-2.0) over EdDSA-Java, the AOSP pairing session/packets/PeerInfo/AES-GCM, the adb key + certificate, a TLS 1.3
client and the adb connect client. AUTOMATED_TEST_VERIFIED: 28 unit tests; the **real platform-tools `adb pair` paired
with our pairing session** ("Successfully paired …"), adb's key files match our encoder, a wrong code fails both
sides; the real `adb connect`/exec-out/shell work against our fake adbd; the SPAKE2 vector is reproduced by an
independent Python reference; mutation SA1–SA11 all caught. Not yet on a phone: Conscrypt exporter label, local ports,
NsdManager, Settings accepting our QR, our client against the real adbd (S7). **S3+S4 DONE on the host (TR #274–#276;
CALL-AUDIO-2 §12):** the product helper runs **on the app's own adb stream** (`exec:` + stdin/stdout, no socket, no
token; it exits when the stream closes), with a strict binary protocol (`helper/HelperWire`), a validated launch command
(`HelperLaunch`), the helper session (`HelperSession`), the app side (`HelperLink`, shell uid + version checked), the
call bridge (`HelperCallBridge`: best route first, fallback, honest "injection off", 20 ms pacing) and the §7 card
lifecycle (`service/CallAudioLifecycle`: ACTIVE only on the helper's answer, backoff to 60 s, re-enable only on a
system-caused "off" with the user's switch and grant); Android part `apps/android/prodhelper` BUILD_VERIFIED (not yet
packed into any variant). AUTOMATED_TEST_VERIFIED: 52 `:selfadb` tests (5 clean runs), real-adb interop 4/4, SA12–SA22
caught. **S7 transport proven on the gateway with the owner (2026-12-09, a60cd6c2 on `claude/selfadb-probe`;
EV-SELFADB-PROBE-1, TR #278–#279; CALL-AUDIO-2 §13)** by a debug-only test app `:selfadbprobe` (release disabled,
not part of `:app`) running the real `:selfadb`/`:prodhelper` code on the phone: Conscrypt's exporter returns 64 B and
the `adb-label\0` NUL changes the output (so pairing works); pairing with the phone's own adbd succeeds (GUID
returned); connect over loopback and own IPv4 gives `exec:id → uid=2000(shell)`; the product helper started by
`app_process` from the app's own `base.apk` says HELLO (uid 2000, sdk 37), answers 5 PINGs at 2.8–6.6 ms and exits on
BYE and on stream EOF; the app self-grants `WRITE_SECURE_SETTINGS` over its own connection and re-enables
`adb_wifi_enabled` then reconnects. **No call placed — transport/helper only, not call audio; G2-MEDIA stays BLOCKED.**
Two design findings: adbd uses a **different certificate on the connect port than on pairing** (so S5 pins the
connect-port cert, not the pairing one); and on this phone `adb_wifi_enabled` **survived a Wi-Fi drop and a reboot**
(the reboot re-enable is kept for phones that clear it, and can only act after the owner's first unlock — not
direct-boot aware). Android 17 needs `ACCESS_LOCAL_NETWORK` for NsdManager to see the service (S5 declares it).
**After-reboot-then-unlock confirmed (2026-12-09, «قفلش باز کردم تست کن»):** after the owner rebooted and unlocked the
phone, a second probe session (reinstalled, so a fresh pairing) found the connect service again, paired in 451 ms and
connected over loopback to `exec:id → uid=2000(shell)` in 555 ms — the self-ADB path gives shell again after a reboot
once the phone is unlocked once (EV-SELFADB-PROBE-1 `probe-postreboot.log`). Cleanup left the phone clean (probe
uninstalled, both stale paired entries forgotten, `adb_wifi_enabled`=1, shipping apps untouched).
Still only the device can prove (with the owner, later): real call audio over the self-paired connection and latency;
more phone models. **S5 started (host, 2026-12-09):** the connect-port "adb proof" from the S7 finding is implemented
as `:selfadb` `client/AdbConnectProof` — trust-on-first-use for the connect port then a pin, so the TLS handshake
refuses a changed connect cert (5 tests, SA23–SA25). And **D41's per-phone capability detection** as `:selfadb`
`service/CallAudioCapability` + `CapabilityProbe` — the verdict (Unknown→Offered→Working/DownlinkOnly/Unsupported) is
read from the helper's HELLO + a real call's `Started`, never a model list; only good outcomes upgrade it; UNSUPPORTED_SDK
or an empty capture offer marks Unsupported (11 tests, SA26–SA29). And the **honest status card** (§7 component 7) as
`:selfadb` `service/CallAudioCard` — composes the connection `CallAudioState` with the capability verdict into one card:
an Unsupported phone overrides the connection state (with its reason), and a serving-but-one-way phone shows
`DownlinkOnly`, never two-way `Active` (6 tests, SA30–SA31). And the **enablement guide** (§4 component 1) as `:selfadb`
`enable/EnableGuide` — a pure state machine that, from what the app reads of the phone's own setup (developer options,
Wireless debugging, paired, a running handshake), picks the one next step and the Settings page to open, plus an
iTell-style checklist; it never flips a switch itself (the first enablement is the user's, ADR-0011 R9), a stored
pairing ends setup (`READY`, lifecycle takes over), and an unreadable switch never skips a step (10 tests, SA32–SA34).
`:selfadb` 52→**84**. **D42 (owner, 2026-12-11, «خوب بخش های باقی مانده ادامه بده»): build the remaining host work**
(the route wired into the app, the setup screens, packaging for the three channels, the product UI as the default) on
the branch only — no phone install, no merge to `main`, no store step. **S5-a done (host, 2026-12-11, TR #284):** the
four product channels (`direct`, `googleplay`, `bazaar`, `myket`) are build flavours read from `app/channels.properties`,
each with the call-audio route on or off (`=selfadb`/`=plain`, or `-Psc.selfadb.off=` for one build); the route lives
in a new `:callaudio` library that only `selfadb` channels depend on (its permissions merge only there); the isolation
check proves development stays clean, every `selfadb` channel carries the route without lab code, and a route-off build
comes out clean; the release-clean check covers every channel's release. **S5-b done (host, 2026-12-11, TR #285):**
the route's Android adapters in `:callaudio` — the sealed adb identity (key, paired flag, connect pin), the finder for
this phone's own adb services, the pair/connect front door (a changed server key is refused as a proof mismatch), the
Settings switches and pages for the setup guide; 34 tests, SA35–SA39 all caught; a lifecycle event for the grant made
during setup (`:selfadb` 85). **S5-c done (host, 2026-12-11, TR #286):** the route runs — `CallAudioRuntime` carries
out the lifecycle (one helper session, stale outcomes closed unused, loss → backoff → reconnect, pairing one at a time,
the per-phone verdict from real calls), `CallAudioRoute` (held by whoever needs it; the Settings switch and Wi-Fi
watched; a restart's turn-off undone only after a restart; the confirmed outcome kept), the link service holds it while
it runs and the product port exists only while the helper serves; 58 + 87 tests, SA34 and SA40–SA47 all caught. CI
repairs (TR #287): a real adb stream-open race fixed, a yanked serde updated, a misread mutation entry rewritten (#283's
SA34 result corrected). **S5-d done (host, 2026-12-11, TR #288):** the route's setup page and Home/Welcome row in the
`selfadb` channels (disclosure first, status with the "In testing" pill on every status, checklist, one step at a time,
the pairing code typed into a notification reply over Settings or into the page, the automatic re-enable switch,
Forget with a confirmation; English + machine-drafted Persian that needs native review); the reply receiver is not
exported; SA48–SA54 all caught. **S6 done (host, 2026-12-11, TR #289):** the shell is the app in every product channel
(its alias the only launcher; `MainActivity` removed from the product manifest and dropped by R8; no Developer
section; the link service, boot receiver and language list declared), the licences asset in every product build, the
Keystore sealer opens the Keystore on first use; release-clean and isolation checks extended; SA55–SA60 all caught. CI
on the S5-d/S6 pushes (TR #290): a plugin download and a Maven rate limit (transient), one adb interop connect
(diagnostics added), and a race in the late-close test (fixed, test-only); CI green on 642cb236. **S7 product-app run with the owner (2026-12-12, EV-SELFADB-S7-1, TR #291–#293,
CALL-AUDIO-2 §14):** the product (direct debug) app paired with the phone's adbd from its own code box, connected, granted
itself `WRITE_SECURE_SETTINGS`, started the helper as shell and shows "Ready on this phone" — **but only with 2Tell as a
pop-up window over Settings**: the notification-reply path failed on this phone (Settings closed its pairing dialog
~6.7 s after it lost focus, F4) and the reply receiver raised ANRs (F5). Fixed on the way: the pairing step now asks for
notifications and the local network (82db4788, F1/F2). No call placed; iPhone not paired with the product app;
G2-MEDIA BLOCKED. **S7 follow-ups (4d6ca277 + 5e8f98ba, EV-SELFADB-S7-2, TR #294–#298):** F3 fixed and device-verified (no link service for a gateway with no iPhone pairing; `.dev` READY after the update); F4 implemented (Settings opened beside 2Tell with launch-adjacent + a new task; the notification only a fallback) but **not device-verified** (a shell probe stayed full screen; the app's own button needs the pairing step with the owner); F5 implemented (expedited job, no receiver hold); F6/D43 `2Tell Dev`, lab app uninstalled. Next: the pairing-step re-run with the owner, then store-prep drafts. **Owner-only for true store-readiness:** developer accounts, signing
identities, final app IDs (D01), the Play SMS/Call-Log declaration + privacy policy + data-safety form, and the actual
submission/review. The self-ADB call-audio route is **Android-only** (the iPhone is the companion); the iOS/App Store
side has open blockers (e.g. CallKit refused on this iPhone, SC1-F7). **Open owner decisions (CALL-AUDIO-2 §9):**
consent/recording law per market (§9 item 4); final app IDs/D01 (§9 item 5). **D40 RESOLVED (owner, 2026-12-09):
ship on all three channels — `direct` APK, Google Play, Cafe Bazaar/Myket** — so the capability is a per-channel build
flag (easy to drop from a channel whose review refuses it). **Honest risk, owner-boundary:** Google Play policy is
very likely to reject this self-ADB / Wireless-debugging + `WRITE_SECURE_SETTINGS` + `app_process` pattern (possible app
or account removal), and it needs the SMS/Call-Log declaration + privacy policy + data-safety form; Cafe Bazaar/Myket
policy for the pattern is UNKNOWN — the owner owns the submissions and consequences. **D41 RESOLVED (owner, 2026-12-09):
no supported-phone list — the app decides per phone, automatically, from what the helper offers and what a real call
opens (`:selfadb` `service/CallAudioCapability` + `CapabilityProbe`, host-tested); "supported" means a route opened on
*that* phone.** **Reboot re-enable RESOLVED (owner, 2026-12-08): automatic, like iTell** (app
re-enables Wireless debugging via WRITE_SECURE_SETTINGS after a reboot; first enablement still by the user; off switch
kept).

**iTell iOS app read from the device (2026-12-08; CALL-AUDIO-2 Appendix A).** `com.itellapp.app` v1.7, **App-Store
signed**, iOS 18+, `UIBackgroundModes [bluetooth-central, voip, audio]`, entitlements `calling-app` + `messaging-app`
+ HotspotConfiguration, **no VPN**; its own usage strings say calls are "through your Android phone" over BLE + Wi-Fi.
Confirms: the iPhone app is a **companion** (cannot tap the iPhone's own cellular call — matches ADR-0006), transport
is **BLE primary + Wi-Fi fallback** (our LK1 design), and it keeps call audio alive with **CallKit** via the iOS 18
`com.apple.developer.calling-app` capability. **Bearing on SC1-F7** (CallKit refused our app on this iPhone): the path
is viable; our gap is the right iOS 18 calling-app capability + provisioning (owner's Apple Developer account), not a
dead end.

1. **Owner:**
   - Review the G1 result (GATES.md G1, TR #143). Done on 2026-12-04 23:03: your QR scan on ab6f0c7; the phones stay
     paired by it.
   - **A licence** for the now-public repository (D11): until then no LICENSE file is added.
   - Done on 2026-12-06: a SIM in the gateway phone and the first SIM-CONTROL-1 run with your own line (TR #203–#205).
     Optional: a clean re-run of C1 and C2 (place each call once from the iPhone; in C1 end it from the iPhone, in
     C2 tap nothing more and let the far end hang up); the C0 re-check if the stored-log read (SC1-F9, kb-fa/04 row
     12) asks for it. Optional: give the default phone app back to the phone's own app (Settings > Apps > Choose
     default apps > Phone app); the call cases need our app as the default again. G2-MEDIA still needs a live call
     with a consenting line.
   - Optional: a real backup / restore / transfer run (your accounts; a second phone of each kind for a transfer).
   - Decided on 2026-12-04 (D19): QR-only pairing, CI, the `snow` exception (RA-001), the key lifetime, the admin panel
     scope.
   - After the lifecycle run (TR #163): set the iPhone's Auto-Lock back to your usual value (it was set to Never for the
     run). Done with you on 2026-12-05 11:31–11:47: the iPhone update to 1081d1e (pairing kept) and the S5 re-check (PASS,
     TR #166).
   - Done with you on 2026-12-05 12:57–14:52: the ADR-0009 background run B0–B10 (TR #173, synthetic events only; both
     apps updated, pairing kept). After it: set Auto-Lock back to your usual value if you changed it, and **change the
     phones' passcode** (it was written in the chat; it was not used or stored by the session).
   - Done with you on 2026-12-05 19:59–20:42: the B4 re-run (B4, B11, B12 on 63e54b9, both apps updated, pairing kept;
     TR #183–#184, synthetic events, PARTIAL: the gateway came back on its own in all three; report exit 1 only because
     of the echo Start tapped in B12, F8, refused by a paired gateway since c8770c7).
   - Done with you on 2026-12-06 11:42–13:29: the B9 re-run on ad99a58 (both apps updated in place by
     `lk1-background-start.sh`, its first use on the phones; pairing kept; TR #196–#197, EV-B04-BG-3, synthetic events
     only, PARTIAL): in all three iPhone restarts the new background process reached an authenticated READY on both
     phones before the RESTORE step without being opened (report criterion true ×3); 9 events received over READY
     authenticated with the notification posted, one refused before READY (B9#1 60 s), one acked and seen whose iPhone
     lines are not in the capture (B9#3 60 s). **B9 is not judged for the run: B13 was not run** (the owner left; the
     coordinator stopped the run at its setup). New findings F12 (first connects after a restart fail and spend the
     attempts: restored pending connects, refused start delays; slow only in B9#1), F13 (lines missing from the iPhone
     capture), F14 (the report's B9#1 first READY is one-sided), F15; fixes coded on branches
     `claude/ws-g-b9-restart` and `claude/ws-t-capture-f13` (host only; merged into main 3931ac5 on 2026-12-07, TR #213;
     not yet built on the Mac or run on a phone).
   - Done with you on 2026-12-06 18:29–19:02 (Mac clock): B13 on the installed ad99a58 build (no install, pairing
     kept; TR #198–#199, EV-B04-BG-4, synthetic events only, PARTIAL): the iPhone restarted with the gateway unplugged
     and carried away; after the first unlock the new background process reached an authenticated READY on both phones
     without being opened, before the owner's typed "gateway back" (10.9 s, two clocks) and before the RESTORE step
     (report: B13 true); the events after 60, 300 and 900 s of silence with the iPhone locked, and one after the
     restore, were received over
     the same authenticated session with the notification posted, and the owner saw all four; no unauthenticated
     session, no event twice. The B9 criterion is per run: its conditions were met over two runs (B9 ×3 in
     EV-B04-BG-3, B13 here), so no per-run B9 verdict is claimed. New finding F16 (the gateway's reconnect timers ran
     9–21 s late 16 times while it was off USB power; bounded, by design); F13 continued (iPhone lines missing from the
     capture across the restart).
   - Done with you on 2026-12-07 08:35–11:03 (Mac clock): the B9 ×3 + B13 run on 257be67 (the F12 fixes; both apps
     updated in place, pairing kept; TR #217–#218, EV-B04-BG-5, synthetic events only, PARTIAL). Restart
     criterion per occurrence: B9 true, B9#2 true, **B9#3 null** (the iPhone capture lost its READY line; the gateway's
     READY and all four events were there), B13 true; **the run's B9 verdict is not reached** (a null occurrence is
     repeated, never counted). New open findings: **F17** (B9: the app's first background process after the restart
     logged no session start and nothing more while the gateway advertised; READY came from a new process about 4 min
     15 s later, 263 s after the first unlock; the 60 s event was refused), **F18** (B9: the 900 s event was not
     acknowledged; the suspended app woke only on the gateway's GATT re-registration 34 s later; event lost by design).
     B9#2 READY 14.5 s and B13 READY 127 s after the first unlock (B13 reconnected while the gateway was carried back);
     15 of 16 triggers sent, 14 received and seen. F12 continued (restored pending connects 8, 9, 11), F13 continued.
   - Next with you, at a time you choose: repeat B9 (the null occurrence) in a run with the app's own debug history
     (BAT-1, so a relay gap cannot make an occurrence null) and the F17/F18 diagnostics (merged cae4fc2, TR #220, host
     only: the iPhone's start-request and manager lines, the history keeping them and iOS's restore line, and iOS's own
     lifecycle lines of the app in `lt1-ios-STAMP.sys` on the Mac); the Mac build of main 16a7a30 with them passed (TR #221, build only);
     then a longer run on battery without a debugger (BAT-1: design in `docs/lab/BAT-1-design.md`; its debug-only
     histories, report and read-back are merged into main (0d0122d, TR #219, host only, not on a phone); the owner
     answered Q1 on 2026-12-07 (D26: «اگر لازم هست انجام بده»; needed, so yes): the timed series with one exact
     alarm per event (debug only) is merged (ab95c79, TR #223, host only, not on a phone); the Mac build of main 37bc0c6 with it passed (TR #224, build only; release-clean of the developmentRelease APK and of an unsigned iPhone Release binary OK); on
     the day of the run the owner turns on "Alarms &
     reminders" for SIM Companion (dev) on the gateway).
   - Open owner decisions from 2026-12-06/07 (each explained in Persian in `docs/kb-fa/04-owner-actions.md`): ADR-0011's
     eight decisions (row 15); D20 (refusals, R23); ADR-0013 (sign-in in the gateway's debug build: may it be merged with
     INTERNET in that build?) once its review is done; register the App Group
     `group.com.example.simcompanion.companion` for the `.dev` and `.dev.contacts` app ids (needed for switch 3 on a
     phone); for the admin panel: a server, DNS for the chosen domain, a mail service, a payment provider and the
     reseller commission terms.
2. **Next tasks (BACKLOG "Plan"):**
   - 2026-12-07: done: F12/F13 merged (3931ac5, TR #213), U5 merged (45531de, TR #214). The Mac build of main
     257be67 (the F12 fixes and U5; build only) passed (TR #215); the B9 ×3 + B13 run with the owner on it is recorded
     (TR #217–#218, EV-B04-BG-5: B9 verdict not reached, B9#3 null; F17 and F18 open); the full mutation smoke on
     a7e240f passed 796 of 796 (TR #216). BAT-1 histories merged (0d0122d, TR #219); owner Q1 answered yes (D26). F17/F18 diagnostics merged (cae4fc2, TR #220,
     host only); the Mac build of 16a7a30 for the B9 repeat passed (TR #221). The BAT-1 timed series merged (ab95c79,
     TR #223, host only); mutation PC5 and serde_json (RUSTSEC-2026-0649/-0650, dev-dependency) fixed (TR #222). Next:
     the full mutation smoke from a clean clone of ab95c79 passed 903 of 903 (TR #228); the Mac build of 37bc0c6 for the battery run passed (TR #224); the sign-in branch is reviewed and ready
     (d75dc68, kb-fa/04 row 17) and is merged only after the owner agrees (its `check-lab-isolation.sh` already checks
     the exact permission list per variant); then the UI branches (D21) with the D22 Settings screens. NF-2 (reply, open and group from the SMS notification, debug only; four independent review rounds, TR #225) is merged with the owner's agreement and their D27 setting (Lock Screen reply off by default, warned when turned on): ba020f5, TR #226, host and CI only, not on a phone; its device checks with the owner (WS-NF2). NF-3 (read state and the app badge, D38) merged 2026-12-07 (4b1c9a30, TR #238, host and CI only); the shell's own thread and Recents views and D38 item 3 (a separate missed-calls list) merged the same day (`claude/nf3-shell` ba9e593e, TR #242, host and CI only; device steps WS-NF3 §8 items 4c and 4d with the owner). Later D25 items after that.
   - Review and merge the workstreams started 2026-12-04 for the owner's request "call control, messages and two-way
     audio like 2tell-old": WS-I (phase 1 merged, TR #145; round 2 merged, TR #149), WS-M (merged, TR #147: LAB-001 lab helper, `.lab`
     flavor `com.example.simcompanion.gateway.lab`; its H2–H5 runs need a live call with the owner),
     WS-A (merged, TR #148: MF1, Opus, jitter buffer, iPhone audio engine, gateway pump; host only); then glue them and build on the Mac. WS-C is
     merged (TR #142, CI #144).
   - Done: WS-L merged (TR #139); the re-run on ab6f0c7 passed (TR #140); WS-W wired the channels into both apps
     (merged 052449d, TR #152); WS-G glued the call audio onto the MEDIA channel in both apps (merged ee86055, TR #155,
     #156; host only: MEDIA offered only in the lab build, iPhone engine only during a CallKit call, ADR-0008 decision 7
     amended for that MEDIA channel, `UIBackgroundModes` exactly `audio`). The channels were measured on the phones
     with the owner on 2026-12-05 (TR #158–#161: run 3 PASS, BULK only; fixes 5912709 and 4e06dac). Next: the LAB-001
     media step (`docs/lab/LAB-001-procedure.md`; needs the owner, a QR re-pairing of the lab build and a live call with
     a consenting third line).
   - B02: the companion's fallback from RECONNECT to PAIRING when the gateway lost its pin and a refusal signal (R23):
     design PROPOSED (ADR-0005 amendment 2026-12-06: no refusal signal on the wire, no automatic fallback); steps 2, 3,
     5 and 6 merged in d2c947e (TR #200–#201: all host suites, CI and the mutation smoke 505/505 pass; host-tested
     only, device checks D1, D7, D11, D13 not run); steps 4 (the iPhone's hint) and 7 (the authenticated Revoke) wait
     on ws-r/refusal-owner for the owner's D20 answers; step 8 (close-out of R23) after them.
     JNA ABI trimming and R8 rules; RA-001's review by 2027-01-04.
   - B03/B04: L2CAP BULK channels passed on the phones (TR #161); open: the MEDIA channel during a real call, the
     capability rows (L2CAP_CHANNEL still NOT_IMPLEMENTED in the reports). The lifecycle run is done (TR #163–#165:
     report FAIL on S5 only; fixed in 1081d1e and re-checked on the phones: PASS, TR #166–#167). ADR-0009 (PROPOSED)
     decides the iPhone's background link (`bluetooth-central`, one restorable manager owned by an app-level service, no
     idle-silence rule, bounded exchanges, debug synthetic events) and the gateway's start after boot (BOOT_COMPLETED,
     after the first unlock only; nothing before it, the trust record stays in credential-encrypted storage); WS-B coded
     it (merged a8d9bec, run on the phones TR #173). Next from that run (BACKLOG B04): the gateway's recovery after its
     Bluetooth goes off and on (merged d1a09af, TR #176; built TR #182 and re-run with the owner TR #183–#184: it came
     back on its own in B4, B11 and B12, EV-B04-BG-2, PARTIAL); a notification for a message recovered by the cursor
     sync after a link drop (merged 06ab9e8, TR #185, host only); the gateway refuses the unauthenticated echo start
     while paired (EV-B04-BG-2 F8, merged c8770c7, TR #187, host only); the iPhone's connect with no deadline before the
     link is up and never waiting with nothing pending (merged b33fc1e, TR #189, host-tested only; helps B9 only
     under (i)–(iii) of LINK.md 5.1, UNKNOWN until the B9/B13 re-run; with it EV-B04-BG-2 F7, the central's
     rejection back-off, which from a peer's own 12th rejection in a row passes that peer over for 300 s at a time
     while the scan goes on (review rounds 6 and 7), F9 and F11; F10, the start script, added with a host syntax check only); the gateway's sync window inside the provider query (merged
     6c3e2c2, TR #177); the privacy fixes from `docs/PRIVACY_DATA_MAP.md` on both apps (merged 4ccd51f, TR #191,
     host-tested only: gateway RG18 boundary, RG3, RG6, RG8, RG10; iPhone RG18 notices, RC1–RC5, RC11; residuals listed
     there; RG1, the gateway journal's fingerprint key stored as raw bytes, not Keystore-wrapped, stays open for an owner
     decision, since the owner asked that Keystore/Keychain protection not be changed); the run tooling (merged f27d2d1, TR #179); the B3 service-invalidation cause (HCI snoop). Open: AccessorySetupKit needs proof with this gateway before any proposal (research record
     `docs/lab/ASK-1-…`: on TN3115 a relaunch after a restart does not need it, note 4; note 5 concerns force quit and
     the Control Center toggle; it would switch the whole app to ASK-only CoreBluetooth, and iOS cannot follow an
     unbonded rotating address; corrected 2026-12-05, an earlier line here said a restart needed it).
   - C01/C02 real SIM tests: SIM-CONTROL-1 ran once on 2026-12-06 (TR #203–#206, `evidence/EV-SIM-CONTROL-1-1.json`,
     PARTIAL). Next: a clean re-run of C1 and C2; the C0 re-check if the iPhone's stored log (kb-fa/04 row 12,
     SC1-F9) does not settle it; the owner's optional restore of the phone's own default phone app; fixes for SC1-F5 (a repeat-tap
     guard), SC1-F7 (CallKit refused on this iPhone), SC1-F10 (seal before the size check) and SC1-F11 (the procedure's
     rule for a deliberate second attempt), host-tested first; merging claude/sim-line-hash (SC1-F8). SIM-CONTROL-0,
     the no-SIM pre-flight (TR #168–#169), was not run and is no longer needed (SIM-CONTROL-1 ran the same path with
     the SIM; with the SIM in, its guard stops it). Call audio: each leg with its proof and blockers in
     `docs/lab/CALL-AUDIO-1-…` (the technical path is unproven in both directions; the SIM, one blocker of four, is in
     place since 2026-12-06).
## Resume
- Use Prompt P10 (spec §37).
- Run `scripts/doctor.sh` first: tools installed in this session may be gone. They were:
  - Swift in `/root/swift-6.4.3` and `/root/swift-6.3.3`;
  - the Android SDK in `/root/android-sdk`;
  - the Python venv in `build/differential`.
- On the Mac: work only in `~/simist-work`. Since the repository is public (2026-12-04) the Mac takes the source with
  `git clone --depth 1` and checks `git rev-parse HEAD` (TR #134: `src-6083737`, `build-6083737.sh`,
  `run-g1-6083737.sh` prepared). Before that the Mac's git had no access to the private repo; the source moved as an
  earlier tarball plus `git diff OLD NEW -- apps scripts packages` sent as text (bzip2 + base64), `git apply`, and the
  file-manifest hash checked against `git archive NEW` in the container (src-f68ade2: 742d3db tarball + p522.diff +
  p0b5.diff + p56.diff + pf68.diff). Run builds with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`. Set `SC_SOURCE_COMMIT` for `build-ios.sh`.
- iOS device: signed build with `DEVELOPMENT_TEAM=<owner's usual team> -allowProvisioningUpdates` (command line
  only), package `Payload/SimCompanion.app` as an .ipa, install with `~/simist-work/tools/sc-ios-install install`
  (`scripts/mac/sc-ios-install.c`), check with `… verify com.example.simcompanion.companion.dev`. Read results
  with `scripts/mac/capture-lt1.sh`.
