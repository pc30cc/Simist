# Work-package ledger (spec §35)

Implementation state (IMPL) and verification state (VER) are tracked separately.
A WP is **accepted** only when its acceptance criteria are met *in the required
environment*; no WP that needs devices can be accepted while devices are absent.
Evidence refers to `docs/TEST_RESULTS.md` (TR-date-#) and `evidence/` records (EV-…).

As of 2026-12-04 (native builds, first device runs, LAB-001 H1, NV1; TEST_RESULTS 2026-12-04 #30–#48). IMPL vocabulary: IMPLEMENTED (host-tested), INCOMPLETE, NOT BUILT, BLOCKED (hardware).

| WP | Title | Depends | Module / owner | IMPL | VER | Accepted | Evidence / note |
|----|-------|---------|----------------|------|-----|----------|-----------------|
| A01 | Environment and isolation | — | docs/environment.md, scripts/doctor.sh | IMPLEMENTED | host commands run | **yes (host scope)** | environment.md; blockers B-1..B-4 recorded; no other project touched; doctor must re-run each session |
| A02 | Spec/control documents | A01 | docs/, CLAUDE.md | IMPLEMENTED | review only | **yes** | all §06 documents exist; P0 rows in TRACEABILITY each have owner WP + test path |
| A03 | Current-source feasibility matrix | A01 | docs/FEASIBILITY.md, SOURCES.md, ADR-0006 | DOCUMENTED | n/a (research) | **yes (documentation)**; device confirmation pending | downlink/uplink/control/wake separated; S06/S08/S11/S33 still UNVERIFIED |
| A04 | Native shells/toolchain | A01 | apps/android, apps/ios, scripts/ | diagnostics shells IMPLEMENTED | Android `:app` **BUILD_VERIFIED** (container #32, Mac #37) and **DEVICE_VERIFIED for the diagnostics build** on SM-A185N (DIAG-001, EV-DIAG-001-android-1). iOS app **BUILD_VERIFIED** unsigned (simulator #34, device arch #35) and **signed** with the owner's team (#55, #60); **installed** on the iPhone through the lockdown installation service (#58). SwiftPM package also passes on macOS (#33). Launch only by hand (R19); the app **ran on the iPhone** (LT1, TR #66, #71) | **yes for the diagnostics shells**: DIAG-001 Android PASS (EV-DIAG-001-android-1); DIAG-001 iOS FAIL on first observation (stale Bluetooth state, #67), fixed, **PASS on re-check** (#77, EV-DIAG-001-ios-3). Launch from the Mac remains impossible (R19, #76) | TR-2026-12-03 #2–#26; TR-2026-12-04 #30–#41 |
| B01a | Protocol/framing contract: LF1 + EV1 validation | A02 | packages/protocol, test-vectors, :protocol, SimCompanionProtocol | IMPLEMENTED: LF1 framing, envelope.proto v1.0, EV1 validation rev 2 (parsed values, no canonical-bytes rule), Kotlin + Swift receivers, codegen in both languages | AUTOMATED_TEST_VERIFIED on host: LF1 39 vectors; EV1 114 vectors / 120 steps; fuzz/property; differential test (official Python runtime ↔ Kotlin ↔ Swift, 1 278 checks); mutation smoke 8/8 | **yes (bounded host scope)**. Not evidence for G1 | TR-2026-12-03 #2–#29; evidence/host/2026-12-03-5c989f2 |
| B01b | Hello / version negotiation | B01a | packages/protocol/NEGOTIATION.md, :protocol, SimCompanionProtocol | **IMPLEMENTED**: NV1 pure function in Kotlin and Swift; compatibility policy C1 | AUTOMATED_TEST_VERIFIED on host: 25 NV1 golden vectors (both directions) from an independent Python reference, 20 000-pair property tests in both languages, constants parity, mutation smoke K4/S4/P3 | **yes (bounded host scope)**; not yet wired into a live session (needs B02/B03) | TR-2026-12-04 #45–#48 |
| B02 | Crypto selection/pairing | A03, B01 | ADR-0005, `packages/secure-session` (+ `swift/`), `:securesession`, `NoiseLinkAuthenticator` (:protocol, SimCompanionProtocol) | **SPIKE IMPLEMENTED (ADR-0005 still PROPOSED):** Rust wrapper over `snow` =0.10.3; UniFFI 0.33.0 bindings for Kotlin (JNA 5.19.1) and Swift; Android arm64-v8a `.so` (NDK r30, 16 KB pages) and iOS xcframework built on the Mac with isolated toolchains; the LK1 AUTHENTICATE phase over Noise in both apps (XKpsk3 pairing, KK reconnect; LINK.md 5.2) with **debug fixture keys** from launch arguments. **Pairing (ADR-0007, PROPOSED; PAIRING.md):** PB1 QR (single-use 120 s window, five failures close it, attempt id in the prologue, six-digit code at READY), stored trust (TR1; Android Keystore AES-GCM, iOS Keychain this-device-only), `PairingFlow`, pairing UI on both apps (gateway QR with `FLAG_SECURE`, iPhone camera scanner, code comparison, unpair; development UI). Checklist: item 1 done for the Rust core (CI job open), item 2 done (Trail of Bits report and fix review read, TR #118), item 5 done where our code reaches (zeroization of our own copies, explicit close; snow's internal key state not wiped, TOB-SNOW-8, owner decision), items 3, 4, 6, 7 PARTLY; licence review R22 | Host: Rust 11 + cargo-deny; Kotlin binding 6 + authenticator 9 over the real library; driver tests with a stand-in engine (Kotlin 10, Swift 11, incl. key confirmation: the pairing initiator pins only when the peer's first record opens); Swift binding 6 (Mac); PB1 vectors (41) and codec, window, attempt, trust record and flow tests (Kotlin 347 + 26, Swift 146 in 17 suites, TR #104; at 3fb2653 `:protocol` 349, `:core` 12, Swift 148 with the session-close tests, TR #107); mutation smoke 37/37 (f580af0). Device: **authenticated LK1 sessions between the phones** (TR #96: pairing, KK reconnect, refused RECONNECT PASS; then the gateway-stops-advertising defect, fixed d8b73ea, TR #97; TR #98: that fix holds, two new defects (companion pinned before key confirmation; advertising gap after a refusal), fixed 80e53c4, TR #100; **TR #101: all six cases PASS**, wrong PSK never pins); PB1 with a fixture QR: run 1 FAIL (P5, code before key confirmation, fixed 250b3ec, TR #103), run 2 **7/7 PASS** (TR #105, EV-B02-PAIR-2), Noise regression run 5 PASS; the apps' own pairing with the QR read from the gateway's screen and the code confirmed by a debug extra (QA-001/QA-002, TR #105, #106, #109, #110; #106 found the gateway's session still answering after an unpair or a rejected code, fixed 3fb2653; a pairing by a person was prepared and not performed, #108, which showed the unpaired iPhone offering an unauthenticated session, changed 742d3db; a phone that never paired runs it only in a debug build with an opt-in, 522d534, #112: auth gate run U1–U4 4/4, QA run 5 10/10); gateway key storage K1–K5 5/5 (#113: no ALLOW_BACKUP, record in `no_backup/`, removed by a reinstall, an old sealed record written back does not open → REPAIR_REQUIRED); **pairing by a person PASS** (#114, EV-B02-PAIRHUMAN-1: camera scan, code compared and confirmed on both phones, reconnect from stored trust after a restart); iPhone reinstall run 1 (#115: old pairing gone, but not shown who removed it); **ADR-0007 revision 2 (QR only, no code comparison, D16) and the iPhone's own install binding: host-tested (#116) and built on the Mac (#117)**; zeroization and explicit close host-tested (#118, #119: Rust 12, Kotlin 353 + 12 + 30, Swift 161; mutation smoke at f68ade2, #119) and built (#120); **on the phones with the owner (f68ade2): iPhone reinstall run 2 7/7 (#121, EV-B02-IOSREINSTALL-2: the app deletes the old Keychain item itself; the owner paired by the QR alone twice) and the QR-only QA run R0–R8 9/9 (#122, EV-B02-QRONLY-1)** ; **D19 (2026-12-04), host only:** session renewal after 1 hour by Close(SHUTDOWN) + RECONNECT, deferred while in use (e6ab944), static private keys read per handshake and our copy zeroed (6c7285f), replay probe (0328e9a), CI green (TR #127–#131); the `snow` key state accepted as a limited exception, not fixed (RA-001); **on the phones on 6083737 with the owner's pairing kept (TR #137): P2 and P5 PASS, the replayed record refused, three renewals with new authenticated sessions; P3 and P4 FAIL on two findings (35.7 s until the iPhone noticed the dropped session; the renewal's Close never reached the gateway), fixed in ab6f0c7 (TR #138) and re-run on the phones: P2–P5 all PASS (TR #140)** | no (G1 **NOT PASSED**, GATES.md: open a pairing by a person by QR plus an unpair on the current build; backup / same-phone restore / new-phone transfer not run, reported separately; RA-001 shown separately) | next: P0/P1 with the owner (`lk1-g1-run.sh`), RA-001 review by 2027-01-04, JNA ABI trimming and R8 rules, the companion's fallback from RECONNECT to PAIRING when the gateway lost its pin, a refusal signal so the companion need not wait for its timeouts (R23) (design PROPOSED 2026-12-06, D20 and section "B02/R23" below: no refusal signal on the wire and no automatic fallback, QR only; a local hint after unanswered handshakes; an authenticated Revoke on Unpair), when the diagnostics rows LOCAL_TRANSPORT and SECURE_PAIRING leave NOT_IMPLEMENTED (still DIAGNOSTICS_ONLY) |
| B03 | BLE vertical slice | A04, B01, B02 | :protocol LK1 + RecordLink + BoundedUnitQueue + LinkEchoResponder, :app `GattServerTransport`, iOS `BLECentralTransport` + `LinkProbe` | **PARTLY**: LK1 state machine; `UnitTransport` + `RecordLink` data plane; `BoundedUnitQueue` readiness/backpressure; the LT1 link test (`LinkProbe` Swift, `LinkEchoResponder` Kotlin); the **GATT device adapters** (Android GATT server + advertiser; iOS CoreBluetooth central). `packages/protocol/LINK.md`. **`LinkDriver`** (both languages): LK1 over a `UnitTransport` with discovery, connect, the handshake slot, NV1, READY, reconnect pacing and liveness (heartbeat / silence → DEGRADED), and **capability reports** (`CapabilityReports`); a **development LK1 session** runs it over GATT in both apps (unauthenticated `DevelopmentNoAuthentication`). Since then: authentication (B02) built and on the phones; **L2CAP CoC channels** (ADR-0008; WS-L, WS-W) built and run on the phones with BULK and debug users (TR #158–#161); the gateway holds the LE link for the central (4e06dac) | Host: Kotlin `:protocol` + `:core` 271 tests (container), Swift 100 tests (Mac, #88); mutation smoke **16/16** (at 56ada88). Device: **LT1 PASS on the real phones** (3 runs × 13/13, MTU 517, up to 65 536 B; TR #66, #71, `evidence/EV-B03-LT1-1.json`, `-2.json`) and a **40/40 soak** on fresh connections (#78, `-3.json`), unauthenticated, synthetic data ; **LK1 development session on the phones** (iPhone17,2 ↔ SM-A185N): READY, Ping/Pong, capability reports exchanged, reconnect after an iPhone relaunch and after a gateway force-stop (#82 defect, #86 fixed; `EV-B03-LK1-1/-2.json`) and liveness with a hung gateway (#87, #88; `EV-B03-LK1-3.json`), unauthenticated; **L2CAP BULK channels on the phones** over the authenticated session: run 3 PASS (20 records byte-equal, 135 kbit/s, stale offer refused; TR #161, `EV-B03-L2CAP-1.json`) | **no** (bounded host scope yes): the authenticated link needs B02 | TR-2026-12-04 #51–#89 |
| B04 | Reconnect and diagnostics | B03 | both apps | **started**: the development link test runs in a `connectedDevice` foreground service (`LinkTestService`) after the gateway was found frozen off screen (TR #68) | Device: not frozen in the background (TR #70); disconnects handled in the background in 14–18 ms (#72, #74); **soak 40/40** with fresh connections while the gateway was in the background, behind the lock screen and with the screen off (#78, EV-B03-LT1-3); screen-off throughput ~30 % lower (n = 6); **LK1 reconnect** with the driver's backoff: iPhone relaunch ×6 and gateway force-stop ×4 PASS after the zombie-link fix (#82, #86); hung gateway (SIGSTOP 8 / 25 / 60 s): no change, DEGRADED then recovered, DEGRADED then reconnected (#87); the gateway's false DEGRADED after its own pause fixed in c61b450 and re-checked (#88); LK1 stays READY with the gateway app behind the launcher for 180 s (#89, `EV-B03-LK1-4.json`); **lifecycle run with the owner** (#163, `EV-B04-LIFE-1.json`, authenticated session, observation): READY held 300 s with the gateway screen off and 300 s in forced deep Doze (Pongs at most 5.3 s apart); the gateway detects a silent iPhone after 17–19 s, makes six reconnect attempts, then keeps advertising; after a gateway reboot our app does not start and cannot start before the first unlock (not direct-boot aware), after the unlock READY 4.3 s after the start; after an iPhone restart READY 2.1 s after launch; report FAIL on S5 only (debug launch ran the LT1 soak, fixed 1081d1e); **S5 re-checked on 1081d1e with the owner: PASS** (#166–#167, `EV-B04-S5FIX-1.json`: update with the pairing kept, force quit, icon launch, READY authenticated in 1.78 s, no LT1 line, no unauthenticated attempt); **ADR-0009 background run with the owner** (#173–#174, `EV-B04-BG-1.json`, a8d9bec, synthetic events): after `adb reboot` the gateway's BootReceiver started the session after the first unlock (advertising 0.45 s after the start line) and the locked iPhone was READY 6.7 s later, before the event; **B4 FAIL**: after its Bluetooth went off and on the gateway never advertised again until Stop/Start by hand, and it noticed the loss only at its next send (`notifyCharacteristicChanged` status 28) | no | R20; natural Doze on battery (not forced), the product gateway service and battery-optimisation guidance remain. A start after boot is decided in ADR-0009 decision 9 (PROPOSED: a `BOOT_COMPLETED` receiver, after the first unlock only; nothing runs before it and the trust record stays in credential-encrypted storage); merged a8d9bec and seen working once on the phone (#173). **Next from #173:** (1) the gateway recovers after its adapter goes off and on (`ACTION_STATE_CHANGED`: close the server and end the link at once, open it and advertise again when on): **merged d1a09af** (TR #176, mutation smoke 146/146 and CI #178), built on the Mac (#182) and **re-run with the owner** (#183–#184, `EV-B04-BG-2.json`, synthetic events, PARTIAL): in B4, B11 (off/on with no central) and B12 (Stop while off) the gateway came back on its own and the event after each restore was delivered and seen; report exit 1 only because the gateway's debug echo Start was tapped in B12 (45 handshakes rejected by the iPhone). Findings of that run: F8 (a paired gateway refuses the echo start) merged c8770c7 (#187, host only); F7 (the central's rejection back-off; from a peer's own 12th rejection in a row that peer is passed over for 300 s at a time while the scan goes on, review rounds 6 and 7), F9 and F11 on branch `ws-g/ios-connect-pending` (host only); F10 (the session start after an install) open; (2) a synthetic test event in flight at a link drop is lost (B3, B7); test events are never re-sent by design. Real SMS events carry `event_seq` and the iPhone syncs every dataset from its cursor at each new authenticated session (MESSAGES.md §5.3, `CommandClient.sessionReady`; host code only, no SIM), so no gateway outbox is planned; **gap:** a message recovered by that sync posts no notification (`ConversationStore.observe` notifies only for `sms_event` RECEIVED): notify for a recovered inbox message that is new and unread and newer than what the iPhone held, never for the first full sync (persisted mark and floor, gap fetch, floor search: **merged 06ab9e8**, TR #185, host only); then a real-SIM test with a link drop. Found on the way: the gateway applied the 90-day sync window after the page limit, so a windowed first sync could end early: **fixed and merged 6c3e2c2** (TR #177, host only; iPhone follow-ups: keep the window until a row arrives, 'Load older' reads only newer rows); (3) B3: the gateway service was invalidated at the iPhone with no reset in our log: confirm the cause with a Bluetooth HCI snoop log on the gateway (Service Changed over the whole handle range from another service is the hypothesis) before any change; (4) the capture: adb logcat hangs after a reboot, the iPhone relay restarts leave gaps (keep the capture running across restarts): **fixed in `capture-lt1.sh`, merged f27d2d1** (TR #179; host simulation only, macOS untested) |
| C01 | SMS permission/role route | A03, B03 | Android gateway `gateway/telephony/sms` (WS-T) | **IMPLEMENTED (host)**: send with the operation journal (no automatic resend), segment and delivery-report combination, provider observer with a persisted cursor; mark-read/delete refused without the default SMS role (not taken) | AUTOMATED_TEST_VERIFIED (host, Robolectric; TR #124, #125) | no | not connected to the link yet; no SIM, no SMS sent. Open: store policy for READ_SMS/SEND_SMS (Play restricted; Bazaar/Myket UNKNOWN), default SMS role (WS-T Q1, Q2), history-sync consent (Q10). 2026-12-05: a pre-flight on the phones without a SIM (SIM-CONTROL-0: the commands over the authenticated link, refused at the SIM step, nothing sent or dialled; `docs/lab/SIM-CONTROL-1.md` section 7) is scripted and host-checked, not run |
| C02 | Telecom control | A03, B03 | Android gateway `gateway/telephony/calls` (WS-T) | **IMPLEMENTED (host)**: default dialer route (`InCallService`, screening, blocking, missed calls, dial pad, in-call screen), call registry with revisions, answer/reject/end/hold/DTMF/place with execution-time checks, emergency and service-code refusal; USSD through `sendUssdRequest` only, refused until a consent UI exists | AUTOMATED_TEST_VERIFIED (host; TR #124, #125) | no | not connected to the link yet; no SIM, no call. Review finding (#125): `MissedCallReceiver` exported without a sender permission (fake missed-call notice and count possible) — check against the call log. ROLE_DIALER obligations (S03). 2026-12-05: a pre-flight on the phones without a SIM (SIM-CONTROL-0: the commands over the authenticated link, refused at the SIM step, nothing sent or dialled; `docs/lab/SIM-CONTROL-1.md` section 7) is scripted and host-checked, not run |
| C03 | Cellular media experiment | A03 (+B03) | `lab` module (isolated) | LAB-001 **started** (D04 direction 2026-12-04) | H1 PASS on the gateway phone (EV-LAB-001-H1-android-1); H2–H4 need a live call. Each leg (capture, carriage, iPhone playback and microphone, injection) with its proof and blockers: `docs/lab/CALL-AUDIO-1-capture-and-injection.md` (2026-12-05): the technical path is unproven in both directions, independent of the SIM | no | next: N1 (H2 at idle, needs the lab build installed with the owner), N2 (frame-size latency on L2CAP); N3 (a debug CallKit test call) only after an owner decision; real-call tests after a SIM is inserted |
| C04 | iOS lifecycle experiment | B04, C02 (+C03) | iOS app | **design PROPOSED** (ADR-0009); coded in WS-B, merged a8d9bec (TR #170), built (#172), **run on the phones with the owner** (#173, synthetic events, PARTIAL) | Observed on cfd36b0 (TR #163, no background mode for Bluetooth; `UIBackgroundModes` exactly `audio`): the app logs nothing in the background or locked, the session is lost (the gateway sees silence after 17–19 s) and comes back by RECONNECT 2.4–2.6 s after the app is in front; a force quit closes the link at once; after an iPhone restart the Keychain trust (after first unlock) is used. Root cause from code and logs (ADR-0009): `UIBackgroundModes` without `bluetooth-central`, the session owned by a SwiftUI view, a new `CBCentralManager` per discovery attempt without a restore identifier, and an idle-silence rule that ends a link whose app is suspended; keys are not the cause. **On a8d9bec (TR #173, `EV-B04-BG-1.json`, synthetic events, debug builds, USB power):** received and posted after 60 s and 300 s of silence with the app on screen, in the background and locked (the owner saw all six); came back on its own while locked after range loss (B3), the iPhone's Bluetooth off/on in Settings (B5) and in Control Center (B6: iOS reported BLUETOOTH_OFF, the app still woke when it came back on), a debug process end (B7: iOS relaunched the app in the background on the gateway's next notification, state restored with the connected peripheral, new handshake READY in 2.1 s), and a gateway reboot (B10); force quit (B8): no relaunch, as TN3115 says; iPhone restart (B9): a new process found the gateway by its background scan, but its connect stayed pending without completing, at least about 20 s and most likely about 38 s (an inference: the capture has no line for the back-off's scan; corrected in review: the 10 s CONNECTING timeout, fired 9.7 s late, did not end it), READY only after the owner opened the app; the event that woke the app in B7 and the first event after the return in B3 were lost | no | TN3115 rules recorded (S05). ADR-0009: `bluetooth-central`, one app-level link service with one restorable manager, a restored connected peripheral reconnected for a fresh RECONNECT, no idle-silence rule (bounded exchanges only), `audio` only during a CallKit call, debug synthetic events with a local notification, LT1 only with an explicit test argument. Then a device run per state (background, locked, out of range, Bluetooth off/on, ended by the system, force quit, restarts) with synthetic events after 1/5/15 min of silence; only then IOS_LOCKED/SUSPENDED_DELIVERY (synthetic events only) and IOS_FORCE_QUIT_RECOVERY. **Next from #173 (iPhone; coded on branch `ws-g/ios-connect-pending`, host-tested, first review round fixed 9 issues incl. pacing after failures, a FOUND phase, a refresh of a stuck pending connect; later review rounds running; not merged, not built; it helps B9 only if (i) a pending connect completes when it has no deadline, (ii) the gateway's advertising address changes, or (iii) the app runs when the 30 s refresh is due (LINK.md 5.1), each UNKNOWN until the B9/B13 re-run):** no deadline before the link is up (a pending connect plus the service scan; the 10 s limit then covers GATT discovery and subscribing), the reconnect back-off never waits with nothing pending (keep the scan; a discovery during the back-off starts the next attempt), keep a restored pending connect instead of dropping it, in both languages' `LinkDriver` and `LINK.md`, with tests; then the B9 re-run (pass: READY before the owner opens the app, not the absence of a connect timeout) with the capture kept running across the restart (three times; unlock 2 min after boot; gateway out of range across the restart) and B2–B7 as regression; IOS_LOCKED/SUSPENDED_DELIVERY stay NOT_IMPLEMENTED until the re-send (B04 item 2) and a battery run without a debugger are done. AccessorySetupKit needs proof with this gateway first (`docs/lab/ASK-1-…`: TN3115 note 5 concerns force quit and the Control Center toggle, not a restart, which note 4 covers; ASK makes the whole app ASK-only; an unbonded rotating gateway may be lost after a rotation) |
| C05 | Feasibility decision | C01–C04 | owner + lead | not started | — | no | |
| D01–D05 | Reliability | see §35 | — | not started | — | no | blocked by B/C |
| E01–E03 | UX, l10n, security review | see §35 | — | not started | — | no | final UI forbidden until C05; owner's design and feature request recorded (D17, section below) |
| F01–F07 | Commerce/backend/website | G2+G3+G4 | — | **forbidden** (spec §07) | — | no | |
| G01–G03, H01 | Release/pilot/ops | see §35 | — | not started | — | no | |

## Plan following the owner's direction of 2026-12-04 (independent implementation)
The owner wants the full feature set of the reviewed open-source project. We build it as our own
implementation, on our protocol (LF1/EV1/NV1) and the ADR-0005 crypto. The order follows dependencies; items
marked (device) need the phones.

1. **B02 secure session:** ADR-0005 checklist items 1–2 **done as desk work (rev 3)**: candidate A (`snow` ≥ 0.10.2)
   recommended over B (no dependable TLS 1.3 external-PSK on both platforms). Their custom handshake is not an
   option (spec §11). The crypto **implementation** spike started after B03 proved the transport and now runs on the
   phones: FFI bindings, the Android `.so` and the iOS xcframework, the Noise authenticator in LK1, and authenticated
   sessions between the two phones over **debug fixture keys** (TR #91–#101; run 3 passed all six cases, including
   the wrong-PSK case after the key-confirmation fix). The product pairing is built (ADR-0007, PROPOSED): PB1 QR,
   stored trust in the Keystore/Keychain, the pairing UI on both apps, unattended device runs (TR #102–#113; no
   session without authentication outside a debug opt-in, 522d534), and a pairing by a person on the phones (TR #114).
   ADR-0007 revision 2 (QR only, D16) and the iPhone's own install binding are host-tested and built (TR #116, #117).
   Zeroization of our own copies, the explicit close and the audit report are done (TR #118, #119). **The rev-2
   device runs passed with the owner (f68ade2):** the iPhone reinstall run 2, J0–J6 7/7 (TR #121: the app deletes the
   old Keychain item itself; the owner paired by the QR alone twice) and the QR-only QA run, R0–R8 9/9 (TR #122).
   D19 (2026-12-04): the `snow` key state is an accepted limited exception, not a fix (RA-001); CI runs the builds
   (TR #127, #128); session renewal, keys read per handshake and the replay probe are host-tested (TR #130, #131).
   **G1: PASSED 2026-12-04** (GATES.md; integration lead, owner review pending; within RA-001's limit). On the
   phones (TR #137, 6083737): the replay refused, renewal working, two findings; fixed in ab6f0c7 and re-run: P2–P5
   all PASS (TR #140); the full run with the owner's QR scan on ab6f0c7 (TR #143, EV-B02-G1-1; the run script's P1
   timing fixed in c3b0da4). Open: the owner/legal licence review (R22); a re-run of the fixed G1 script at a later
   owner session (not a condition). Backup, same-phone restore and new-phone transfer were not run (reported
   separately, TEST_RESULTS "Not executed").
2. **B03 BLE link (in progress):** host slices **done and host-tested** (`LINK.md`): LK1 state machine,
   `UnitTransport` + `RecordLink`, `BoundedUnitQueue` backpressure and the LT1 link probe. **GATT adapters built
   and installed** on both phones, and the **LT1 device runs passed** (TR #66, #71). The gateway link test runs in a
   foreground service (R20). Next: the driver that runs LK1 over the GATT transport, radio-loss reconnect pacing, a
   locked-screen soak/range check, a wake notification, and **L2CAP CoC after GATT control works** (spec §10). The classic Bluetooth
   tethering case is a test condition. The link authenticates over Noise; pairing goes through the PB1 QR and stored keys (B02).
3. **LAB-001 helper probe:** an isolated `lab` module started from the Mac with `adb shell app_process`. It reports
   `isPstnCallAudioInterceptable()` and which capture/inject paths open outside a call. A build check proves that
   production variants contain no lab code. Calls, and the self-started helper, come later.
4. **C02 call control:** default-dialer role, `InCallService`, call state, and answer/reject/end/DTMF intents (code +
   host tests). Device verification after a SIM.
5. **C01 SMS:** read, observe and send through the system provider, with the operation journal (spec §13). Device
   verification after a SIM.
6. **Repository privacy scan:** fail on phone-number-like strings, serials, UDIDs and team ids in tracked files.

## Workstreams after D18 (owner, 2026-12-04: reuse 2tell-old where better, split over sessions)
Comparison and verdicts: `docs/product/2tell-old-comparison.md`; rules and file ownership: `docs/workstreams/README.md`.
- **WS-P** (own session, branch `claude/ws-p-catalogue`): the application message catalogue on EV1. It adapts the
  design of 2tell's message set (sync paging, id reconciliation, send result then delivery, call events, USSD,
  status) and adds the L2CAP offer. It must land before the telephony adapters are wired to the link.
- **WS-T** (own session, branch `claude/ws-t-telephony`): Android gateway telephony adapters adapted from 2tell's code
  (default dialer, `InCallService`, screening, blocking, missed calls; SMS with the operation journal; contacts,
  call log, SIM status; USSD through `sendUssdRequest` only). Host tests; device runs need a SIM.
- **Coordinator** (this session): L2CAP CoC and background BLE (2tell's design, our LK1 driver; the PSM sent inside the
  Noise session), merges, Mac builds and the device runs with the owner.
- **Later:** the LAB-001 helper (lab module only), media (after LAB-001 H2–H4), the iPhone CallKit and messages UI
  (after WS-P and WS-T; the final UI waits for its gates and D17).
- **WS-L** (own session, branch `claude/ws-l-l2cap`; ADR-0008): LS1 stream framing, channel prologue, offer book and
  check, channel authenticator (KK of the binding with a channel prologue) in Kotlin and Swift, and unwired platform
  adapters. Reviewed at bb04898: asked to merge main, renumber its mutation entries (K28–K34, S31–S37), read the
  private key per channel handshake (D19 item 4), count a bound channel as "in use" for session renewal, and
  record its mutation results. **Merged 2026-12-04** (c124e15, merge bd88a23, TR #139): all host suites green on the
  merged tree. Wiring done by WS-W (TR #152); the device measurements of ADR-0008 with the owner done for BULK on 2026-12-05
  (TR #158–#161, run 3 PASS); the MEDIA channel during a real call is still open.
- **WS-C** (own session, branch `claude/ws-c-commands`): catalogue commands wired to the gateway's SIM adapters
  (host tests with synthetic data only). Asked to hold the link "in use" from a command's send to its final
  result and for a whole call (`LinkSessionModel.beginUse()/endUse()`), with tests. **Merged 2026-12-04** (8e719ed,
  merge 85cdcfd, test fix ab60fd9; TR #142, CI TR #144).
- **Owner request 2026-12-04, after the QR pairing:** "call control, messages and two-way audio exactly like
  2tell-old". Three sessions started (rules and ownership in `docs/workstreams/README.md`):
  - **WS-I** (`claude/ws-i-calls-messages`): iPhone CallKit controller, local notifications for SMS and missed calls,
    messages, dialer/recents, in-call and USSD screens over the command client; 2tell's pure phone helpers adopted.
    Development UI (D17 later). **Merged**: round 1 8872a74 (TR #145), round 2 "exactly like 2tell-old" c63f9a0 (TR #149).
  - **WS-M** (`claude/ws-m-lab-helper`): the LAB-001 helper adopted from 2tell into a `:labhelper` module run as the
    shell uid and a `lab` flavor (`.lab`) with the helper bridge, started from the Mac over USB adb only (no
    self-ADB, no debugging turned on by the app, no audio stored); synthetic phrase detector; isolation check; H2–H5
    scripts (D04). Device runs need a live call and a consenting third line. **Merged** into main b0ecb17 (TR #147;
    lab app id corrected to `com.example.simcompanion.gateway.lab` at merge).
  - **WS-A** (`claude/ws-a-media`): MF1 media frames on the L2CAP media channel, Opus (libopus, Concentus,
    MediaCodec), jitter buffer with loss concealment, iPhone audio engine for CallKit, gateway media pump. Host
    tests only; never G2-MEDIA evidence. **Merged** into main eaf76a6 (TR #148).
  - **WS-W** (`claude/ws-w-l2cap-wiring`): the L2CAP channels wired into both apps (managers, KK channel handshake over
    the pinned keys, offer/bind/release, debug BULK probe, `lk1-l2cap-run.sh`). **Merged** 052449d (TR #152).
  - Coordinator: review, merge, glue (CallKit `didActivate` → audio engine; lab bridge → `CallAudioPort`; MF1 over
    the wired L2CAP media channel), Mac builds, device runs with the owner (SIM and third line needed for calls).
    Done: all four merged; lab bridge → `CallAudioPort` (`LabMediaPort`, 4f732fa); libopus at -O2 (29c80d1, TR #151).
    Done since: the MEDIA channel glue (**WS-G**, `claude/ws-g-media-glue`, **merged** ee86055, TR #155, #156): the
    gateway offers MEDIA for an active call in the lab build only and runs `GatewayMediaPump` over `LabMediaPort`; the
    iPhone accepts MEDIA only during a CallKit call and runs `CallAudioEngine` while the channel, the call and CallKit's
    audio session are all up; ADR-0008 decision 7 amended for that MEDIA channel; the lab isolation check now also
    covers `gateway/lab`. Done: the L2CAP device run with the owner (2026-12-05, TR #158–#161: run 1 script race fixed 5912709, run 2
    Android LE link drop after the last channel fixed 4e06dac, run 3 PASS). Next: LAB-001 H2–H5 and its media step, with
    the owner (a SIM and a consenting third line for calls; the lab build needs its own QR pairing).
- **Merged 2026-12-04** (TR #123–#125): WS-P (7528ddb) and WS-T (41e2d5f) on `main` after review; the merged tree passes
  every host suite. Open questions carried here: protocol `minor` stays 0 until the apps handle the catalogue (WS-P Q1);
  `CapabilityId` values for contacts, call log, USSD and L2CAP (Q2, needs `:core` too); the L2CAP bind placement is
  settled by ADR-0008 (Q3: first record on the channel, then tighten the admission set); freshness horizon shorter than
  the journal retention and the result mapping (WS-T Q3); the journal's authorization epoch on unpair (Q4); the USSD
  consent UI (Q5); test dependencies in the version catalogue (Q7); PRIVACY_DATA_MAP and THREAT_MODEL updates (Q9).

## B02/R23: refusals and a gateway that lost its pin (design PROPOSED 2026-12-06, D20)
Design: ADR-0005, section "Amendment 2026-12-06"; ADR-0007 decisions 8 and 10, PROPOSED amendments awaiting the owner.
Branch `ws-r/refusal`. What these steps build stays host-tested only until the device checks D1–D13 run with the owner.

| Step | Work | State |
|------|------|-------|
| 1 | Record the design as PROPOSED (ADR-0005 item 3, ADR-0007 decisions 8 and 10, DECISIONS D20, this section) | docs written; owner answer pending |
| 2 | Lock today's refusal contract before READY with tests, no behaviour change (LINK.md 5.2 and 6): no record before a session exists, the sealed Close(PROTOCOL_ERROR) where one exists (NEGOTIATING) | not started |
| 3 | Unanswered-handshake counting in both drivers, no UI (`link.unanswered_hint` in constants.json first) | done in both drivers (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; mutations KP41–KP50, SP52–SP61); host-tested only, no UI |
| 4 | The iPhone's hint under "Paired" (pure gate in `SimCompanionProtocol`, footnote, en/fa strings for the owner's review) | not started |
| 5 | The gateway's bounded drain (at most 250 ms) before it drops a central | not started |
| 6 | The gateway's idle pause ended early only from its own UI (a pairing window opened) | not started |
| 7 | Authenticated Revoke on Unpair while READY or DEGRADED | not started; merged only after the owner accepts D20 (2) and (3) |
| 8 | Close-out: RISKS R23, THREAT_MODEL, TEST_PLAN, TRACEABILITY, test results | not started |

## Product design and features (D17, owner request 2026-12-04; after the core, not started)
The owner sent 24 screenshots of another companion app as the reference for the look and for the features and
languages wanted, to be built **after the core is complete** (B02/B03 link and pairing, C01 SMS, C02 calls, and their
gates). Our own design, names, icons, sounds and text: nothing of that app's name, artwork, branding or wording is
copied (CLAUDE.md). The screenshots are not stored in the repository. Each feature gets a feasibility check before it
is promised (several touch platform limits), and calling features stay under G2/G2-MEDIA.

- **Look (both apps).** Dark background with a deep navy-to-violet gradient; rounded translucent cards; a primary
  button with an indigo-to-violet gradient and a soft glow; colourful rounded icon tiles in lists; a floating
  pill-shaped tab bar (Calls, Contacts, Messages, Settings) with a separate round keypad button; large bold titles;
  a step indicator ("Step 1 of 2"). iOS: SwiftUI with the current system materials (Liquid Glass on iOS 26+);
  Android: Compose, Material 3 with a matching custom theme. Portrait only (done, 8dec43f). RTL layouts for Arabic,
  Persian and Urdu.
- **Languages (settings list in the screenshots).** English, Arabic (Egypt), Simplified Chinese, Bahasa Indonesia,
  Persian, Turkish, Urdu. Today: English and Persian (development UI). The owner may send more.
- **Setup.** Step 1: pair (instructions, Scan, QR only, no code to compare: D16). Step 2: copy data from the Android
  phone (contacts, call history, messages; each switchable; over the encrypted link, kept only in the app, never on
  a server; can be turned off or deleted later); progress per item. A result screen with the Android phone's name,
  model and OS (needs a device label in the authenticated Hello, ADR-0007 decision 8). "Trouble pairing? Share log".
- **Sample phone (demo mode).** The whole app with synthetic sample data and a banner "sample data" with Leave; a
  sample incoming call and sample files from Settings. Useful for App Review and for trying the app without a phone.
- **Guided tour.** About ten steps over the tabs and the main settings, with Skip and Next.
- **Calls.** Recents from the Android phone (missed in red, info button, search, filter); tap to call back; swipe
  to call or text; long press for more. **Keypad** with the SIM/carrier picker; calls go out on the Android SIM.
- **Contacts.** The Android phone's contacts on the iPhone, A–Z index, my card, add contact.
- **Messages.** SMS threads of the SIM (read, send, unread badge, edit, filter, compose); delivery reports;
  the one-time code of a text shown on its notification.
- **Settings: the Android phone.** A card with its name, model, OS, "Connected · Encrypted", link animation,
  battery and carrier; connection status and call-audio readiness; keep the Android screen off during calls; ring
  the Android phone to find it (even on silent); pair with another phone; forget this phone.
- **SIM cards.** Show the line name; default SIM for calls and for messages; show the SIM on incoming calls; a
  ringtone per SIM.
- **Hotspot.** Turn on the Android phone's hotspot from the iPhone, which joins it by itself; it turns off after
  ten minutes away. Feasibility: a normal app cannot switch the system hotspot on recent Android versions (only a
  local-only hotspot): to be checked.
- **Photos and files.** Move them between the phones over Wi-Fi (same network); calls stay on Bluetooth.
- **Copied data.** Turn copying of contacts, calls and messages on or off; delete the copies.
- **General.** Language; app lock (passcode or Face ID; calls still ring while locked); show caller names; sound
  effects; text tone (our own set of tones, plus the iPhone default); delivery reports.
- **Alerts and shortcuts.** Phone getting far away (signal falls fast), out of reach (a minute after the link
  drops), with or without sound and vibration, low battery, SIM without signal for a minute; also on an Apple Watch;
  the Android phone's signal and battery in the Dynamic Island and on the lock screen (Live Activity).
- **Use for calls and texts.** Guide the user to choose the app as the default calling and messaging app in the
  iPhone's settings, where iOS offers it. Feasibility per iOS version and region: to be checked.
- **Help and troubleshooting.** The tour, a full guide, connection tests; the app version.

## Blocked tasks and the exact unblocking input
| Task | Blocker | Input needed |
|------|---------|--------------|
| Launching/debugging the iOS app from the Mac (every iOS device run) | launching needs the developer disk image Xcode 26.4 lacks for this iPhone (R19); the app is opened by hand (it ran LT1, TR #66) | the owner opens the app on the iPhone when a run needs it; long term, an Apple silicon Mac with Xcode 27 restores launch and debugging |
| SMS / call device tests (C01, C02), LAB-001 H2–H4 | no SIM in the gateway phone (owner's choice for now) | a test SIM on a consenting line, when the owner decides |
| E-MEDIA-0, G2-MEDIA | no third handset / remote line | D02 |

## Estimates (after A01/A03, spec §35 "Scheduling")
Research uncertainty dominates; no launch date is given.

| Block | Focused effort | External wait | Confidence | Critical dependency |
|-------|----------------|---------------|------------|---------------------|
| B01b negotiation | 1 session | none | medium-high | — |
| B02 host interop | 2–4 sessions | none | medium | ADR-0005 checklist |
| B03–B04 on devices | 3–6 sessions | device access | medium-low | B-1, B-2, B-3 |
| C01–C02 | 3–5 sessions | test SIM/line | medium-low | store policy |
| C03 | unknown | test SIM, live call, consenting third line (E-MEDIA-0) | **low**: no supported production path established; D04 direction set (LAB-001 started) | ADR-0006 rev 2 |
| C04 | 2–4 sessions | devices, iOS 26 | low | S05 note 5 scope |
