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
| C01 | SMS permission/role route | A03, B03 | Android gateway `gateway/telephony/sms` (WS-T) | **IMPLEMENTED (host)**: send with the operation journal (no automatic resend), segment and delivery-report combination, provider observer with a persisted cursor; mark-read/delete refused without the default SMS role (not taken) | AUTOMATED_TEST_VERIFIED (host, Robolectric; TR #124, #125). **DEVICE_VERIFIED for S1, X1, X2 and S2** of SIM-CONTROL-1 on one phone, one SIM of carrier 1, app in front, development screen (TR #204, EV-SIM-CONTROL-1-1) | no | Connected to the link's catalogue commands (WS-C, TR #142). First real SIM run on 2026-12-06 (TR #203–#206): one SMS sent with sent and delivery reports, a replay answered with no second SMS, a stale command refused, an incoming SMS shown and notified on the iPhone; two taps of the development screen's send sent two SMS (SC1-F5: the product UI needs a repeat-tap guard). Not covered: multipart or non-Latin text, SIM 2, background or lock, a send across a reconnect. Open: store policy for READ_SMS/SEND_SMS (Play restricted; Bazaar/Myket UNKNOWN), default SMS role (WS-T Q1, Q2), history-sync consent (Q10). 2026-12-05: a pre-flight on the phones without a SIM (SIM-CONTROL-0: the commands over the authenticated link, refused at the SIM step, nothing sent or dialled; `docs/lab/SIM-CONTROL-1.md` section 7) is scripted and host-checked, not run; with the SIM in the gateway its guard stops it (exit 4) unless the SIM is taken out, and SIM-CONTROL-1 has since run the command path with the real SIM |
| C02 | Telecom control | A03, B03 | Android gateway `gateway/telephony/calls` (WS-T) | **IMPLEMENTED (host)**: default dialer route (`InCallService`, screening, blocking, missed calls, dial pad, in-call screen), call registry with revisions, answer/reject/end/hold/DTMF/place with execution-time checks, emergency and service-code refusal; USSD through `sendUssdRequest` only, refused until a consent UI exists | AUTOMATED_TEST_VERIFIED (host; TR #124, #125). **DEVICE_VERIFIED for C0, C3, C4 and C5** of SIM-CONTROL-1 on one phone, one SIM of carrier 1, app in front, development screen (TR #203–#205, EV-SIM-CONTROL-1-1); C1 PASS in the report but not counted (dialled twice, the run not stopped, SC1-F11); **C2 FAIL** (TR #204); E1 host only | no | Connected to the link's catalogue commands (WS-C, TR #142). First real SIM run on 2026-12-06 (TR #203–#206): outgoing call placed and ended from the iPhone (C1, not counted), incoming call answered, held, unheld, DTMF sent and ended, rejected, a missed call notified. Next: a clean re-run of C1 and C2 (C2: an outgoing call ended by the far end); the C0 re-check if needed (SC1-F9); CallKit refused the app on this iPhone (SC1-F7); the call actions are hard to find on the development screen (SC1-F6). Review finding (#125): `MissedCallReceiver` exported without a sender permission (fake missed-call notice and count possible) — check against the call log. ROLE_DIALER obligations (S03). 2026-12-05: a pre-flight on the phones without a SIM (SIM-CONTROL-0: the commands over the authenticated link, refused at the SIM step, nothing sent or dialled; `docs/lab/SIM-CONTROL-1.md` section 7) is scripted and host-checked, not run; with the SIM in the gateway its guard stops it (exit 4) unless the SIM is taken out, and SIM-CONTROL-1 has since run the command path with the real SIM |
| C03 | Cellular media experiment | A03 (+B03) | `lab` module (isolated) | LAB-001 **started** (D04 direction 2026-12-04) | H1 PASS on the gateway phone (EV-LAB-001-H1-android-1); H2–H4 need a live call. Each leg (capture, carriage, iPhone playback and microphone, injection) with its proof and blockers: `docs/lab/CALL-AUDIO-1-capture-and-injection.md` (2026-12-05): the technical path is unproven in both directions, independent of the SIM | no | next: N1 (H2 at idle, needs the lab build installed with the owner), N2 (frame-size latency on L2CAP); N3 (a debug CallKit test call) only after an owner decision; real-call tests: the gateway has a SIM since 2026-12-06 |
| C04 | iOS lifecycle experiment | B04, C02 (+C03) | iOS app | **design PROPOSED** (ADR-0009); coded in WS-B, merged a8d9bec (TR #170), built (#172), **run on the phones with the owner** (#173, synthetic events, PARTIAL); **B9 re-run on ad99a58 with the owner** (TR #196–#197, EV-B04-BG-3, synthetic events, PARTIAL: report restart criterion true in all three B9 occurrences; B13 not run, so B9 not judged; findings F12–F15, fixes from branches `claude/ws-g-b9-restart` and `claude/ws-t-capture-f13` merged into main by 3931ac5 through `claude/merge-f12-f13` (TR #213), host only, not built on the Mac, not run on a phone); **B13 with the owner on the installed ad99a58** (TR #198–#199, EV-B04-BG-4, synthetic events, PARTIAL: report B13 true, READY authenticated on both phones before the RESTORE step without opening the app; the 60/300/900 s events with the iPhone locked and one after the restore received and seen; the B9 criterion met over two runs, not claimed per run; finding F16, F13 continued); **B9 ×3 + B13 in one run on 257be67 (with the F12 fixes) with the owner** (TR #217–#218, EV-B04-BG-5, synthetic events, PARTIAL: restart criterion B9 true, B9#2 true, B9#3 null (the iPhone capture lost its READY line), B13 true, so the run's B9 verdict is not reached and B9 is to be repeated; new open findings F17 (B9: the first background process after the restart logged no session start; READY from a new process about 4 min 15 s later; the 60 s event refused) and F18 (B9: the 900 s event not acknowledged, the suspended app woke only on the gateway's GATT re-registration; lost by design); B9#2 READY 14.5 s, B13 127 s after the first unlock; F12 continued: restored pending connects 8, 9, 11). **Next:** BAT-1 histories merged (0d0122d, TR #219: the app's own debug history, so a relay gap cannot make an occurrence null); F17/F18 diagnostics merged (cae4fc2, TR #220, host only: start-request and manager lines, history rows for them and the restore line, iOS lifecycle lines in the capture's `.sys` file); Mac build of 16a7a30 passed (TR #221); BAT-1 timed series merged (ab95c79, TR #223, host only); then repeat B9 with the owner, and the battery run after a Mac build of the series | Observed on cfd36b0 (TR #163, no background mode for Bluetooth; `UIBackgroundModes` exactly `audio`): the app logs nothing in the background or locked, the session is lost (the gateway sees silence after 17–19 s) and comes back by RECONNECT 2.4–2.6 s after the app is in front; a force quit closes the link at once; after an iPhone restart the Keychain trust (after first unlock) is used. Root cause from code and logs (ADR-0009): `UIBackgroundModes` without `bluetooth-central`, the session owned by a SwiftUI view, a new `CBCentralManager` per discovery attempt without a restore identifier, and an idle-silence rule that ends a link whose app is suspended; keys are not the cause. **On a8d9bec (TR #173, `EV-B04-BG-1.json`, synthetic events, debug builds, USB power):** received and posted after 60 s and 300 s of silence with the app on screen, in the background and locked (the owner saw all six); came back on its own while locked after range loss (B3), the iPhone's Bluetooth off/on in Settings (B5) and in Control Center (B6: iOS reported BLUETOOTH_OFF, the app still woke when it came back on), a debug process end (B7: iOS relaunched the app in the background on the gateway's next notification, state restored with the connected peripheral, new handshake READY in 2.1 s), and a gateway reboot (B10); force quit (B8): no relaunch, as TN3115 says; iPhone restart (B9): a new process found the gateway by its background scan, but its connect stayed pending without completing, at least about 20 s and most likely about 38 s (an inference: the capture has no line for the back-off's scan; corrected in review: the 10 s CONNECTING timeout, fired 9.7 s late, did not end it), READY only after the owner opened the app; the event that woke the app in B7 and the first event after the return in B3 were lost | no | TN3115 rules recorded (S05). ADR-0009: `bluetooth-central`, one app-level link service with one restorable manager, a restored connected peripheral reconnected for a fresh RECONNECT, no idle-silence rule (bounded exchanges only), `audio` only during a CallKit call, debug synthetic events with a local notification, LT1 only with an explicit test argument. Then a device run per state (background, locked, out of range, Bluetooth off/on, ended by the system, force quit, restarts) with synthetic events after 1/5/15 min of silence; only then IOS_LOCKED/SUSPENDED_DELIVERY (synthetic events only) and IOS_FORCE_QUIT_RECOVERY. **Next from #173 (iPhone; coded on branch `ws-g/ios-connect-pending`, host-tested, first review round fixed 9 issues incl. pacing after failures, a FOUND phase, a refresh of a stuck pending connect; later review rounds running; not merged, not built; it helps B9 only if (i) a pending connect completes when it has no deadline, (ii) the gateway's advertising address changes, or (iii) the app runs when the 30 s refresh is due (LINK.md 5.1), each UNKNOWN until the B9/B13 re-run):** no deadline before the link is up (a pending connect plus the service scan; a limit then covers GATT discovery and subscribing: 10 s, since EV-B04-BG-3 F12 `gatt_setup` 20 s and `negotiate` 15 s, host-tested only), the reconnect back-off never waits with nothing pending (keep the scan; a discovery during the back-off starts the next attempt), keep a restored pending connect instead of dropping it, in both languages' `LinkDriver` and `LINK.md`, with tests; then the B9 re-run (pass: READY before the owner opens the app, not the absence of a connect timeout) with the capture kept running across the restart (three times; unlock 2 min after boot; gateway out of range across the restart) and B2–B7 as regression; IOS_LOCKED/SUSPENDED_DELIVERY stay NOT_IMPLEMENTED until the re-send (B04 item 2) and a battery run without a debugger are done. **EV-B04-BG-3 F12 (merged into main 3931ac5, TR #213; host-tested only; nothing of it has run on a phone):** a restored pending connect that ends before link up is no failed connection (iPhone); the gateway reports link up at the central's connection and uses it in RECONNECTING (a connection during its back-off starts the attempt); `gatt_setup` 20 s and `negotiate` 15 s; connect errors with their domain and code and a DEBUG-only start-delay probe (step 3, acting on its result, not done); few diagnostics lines, once per event (ADR-0009 amendment of 2026-12-06). AccessorySetupKit needs proof with this gateway first (`docs/lab/ASK-1-…`: TN3115 note 5 concerns force quit and the Control Center toggle, not a restart, which note 4 covers; ASK makes the whole app ASK-only; an unbonded rotating gateway may be lost after a rotation) |
| C05 | Feasibility decision | C01–C04 | owner + lead | not started | — | no | |
| D01–D05 | Reliability | see §35 | — | not started | — | no | blocked by B/C |
| E01–E03 | UX, l10n, security review | see §35 | — | not started | — | no | final UI forbidden until C05; owner's design and feature request recorded (D17, section below); a debug-only development preview of D17 started 2026-12-06 (D21) and was merged into main on 2026-12-07 (9ecd7d37, D28; still debug-only) |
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
Branch `ws-r/refusal`; steps 2, 3, 5 and 6 merged into main in d2c947e (TEST_RESULTS #200–#201); steps 4 and 7 wait on
`ws-r/refusal-owner`. What these steps build stays host-tested only until the device checks D1–D14 run with the owner.

| Step | Work | State |
|------|------|-------|
| 1 | Record the design as PROPOSED (ADR-0005 item 3, ADR-0007 decisions 8 and 10, DECISIONS D20, this section) | docs written; owner answer pending |
| 2 | Lock today's refusal contract before READY with tests, no behaviour change (LINK.md 5.2 and 6): no record before a session exists, the sealed Close(PROTOCOL_ERROR) where one exists (NEGOTIATING) | done, host-tested only, no behaviour change (LINK.md 5.2 "Failure" and section 6; tests `everyPreReadyRefusalLooksTheSameOnTheWire` (with the review fixes also a message 1 with a payload and the two refusals at PAIRING message 3), `silentPeerTimesOutIntoReconnect` and `aWrongPskIsSeenOnlyByTheGatewaySoTheCompanionNeverPinsAndPairsAgain` extended (Kotlin and Swift), `aRefusedReconnectSendsNothing` and `aReplayedReconnectMessage1CompletesTheResponderButNothingOpens` (`NoiseLinkAuthenticatorTest`), `aRefusedReconnectDoesNotCountAgainstTheWindow` extended (`PairingKeyringTest`), `aDroppedCentralSeesTheServiceChangeAtOnce` and (with the review fixes) `aRefusedHandshakeDropsTheCentralThroughTheSession`, the drop through `GatewayLinkSession`'s port (`GattServerTransportAdapterPowerTest`); mutations KB21, KB36, KP39/SP50, KP40/SP51, KP57/SP72, K52, K53 with the new `secure_suite`); the Close in NEGOTIATING is not re-tested by this step (only the earlier `incompatibleMajorIsClosedWithProtocolError` and `readyBeforeHelloIsAProtocolFailure`, without a sealed session) |
| 3 | Unanswered-handshake counting in both drivers, no UI (`link.unanswered_hint` in constants.json first) | done in both drivers (LINK.md 5.1 "Unanswered handshakes and the not-answered hint"; mutations KP41–KP50, SP52–SP61, and KP58/SP73 for the due line logged again after a reset); host-tested only, no UI |
| 4 | The iPhone's hint under "Paired" (pure gate in `SimCompanionProtocol`, footnote, en/fa strings for the owner's review) | held for the owner, not merged: waits for the owner's answer on the wording and the residual that anyone in range can raise the hint (D20 question 4) |
| 5 | The gateway's bounded drain (at most 250 ms) before it drops a central | done, host-tested only (`GattServerTransport.DRAIN_BEFORE_DISCONNECT_MS`; LINK.md section 6 "The bounded drain before the drop"; tests `disconnectWaitsForQueuedNotificationsAtMost250Ms`, `aDropWaitsForTheOneUnitInFlight`, `disconnectWithAnEmptyQueueIsImmediate`, `aDrainEndsAtTheCentralsDisconnect`, `aDrainEndsAtANotificationFailure`, `aDrainEndsWhenTheCentralTurnsNotificationsOff`, `aDropAskedAtANotificationFailureIsImmediate`, `aDropAskedAfterAUnitCouldNotBeQueuedIsImmediate`, `closeDuringADrainCancelsIt`, `adapterOffDuringADrainEndsItWithNoServiceChange` in `GattServerTransportAdapterPowerTest`; mutations KB22–KB31, KB35); not run on the phones (device check D10) |
| 6 | The gateway's idle pause ended early only from its own UI (a pairing window opened) | done, host-tested only (`LinkDriver.resumeDiscoveryNow` in Kotlin and Swift, called only by the gateway's Pair once its window is open, through `LinkTestController` and `GatewayLinkSession`; LINK.md 5.1 "Idle restart"; tests `theGatewayEndsItsIdlePauseWhenAPairingWindowOpens`, `resumeDiscoveryNowOutsideAPauseDoesNothing`, `aPeerCannotEndTheIdlePause` (Kotlin and Swift), `onlyTheGatewaysOwnUiEndsTheSessionsIdlePauseEarly` (`GattServerTransportAdapterPowerTest`, through the test's copy of the controller's listener) and, with the review fixes, `onlyTheControllersResumeEndsTheRunningSessionsIdlePause` (the real `LinkTestController`: its listener and its `resumeDiscoveryNow`), and the Pair itself, over a test-only stand-in for the Keystore provider: `GatewayPairingBeginTest` (`GatewayPairing.begin`'s callback only once the window opened) and `MainActivityPairTest` (`MainActivity`'s Pair, through `sc_pairing_open`, reaches the running session; a Pair the flow ignores does not); mutations KP51/SP63, KP52/SP64, KP56/SP69, KB32–KB34, KB37–KB43, KB58–KB59); the Pair button's own wiring to `beginPairing` is not host-tested; not run on the phones (device check D14: Pair while a running session's pause is pending, after the gateway's Unpair with the iPhone away; not D6, whose first Pair after a reinstall starts a new session) |
| 7 | Authenticated Revoke on Unpair while READY or DEGRADED | held for the owner, not merged: merged only after the owner accepts D20 (2) and (3) |
| 8 | Close-out: RISKS R23, THREAT_MODEL, TEST_PLAN, TRACEABILITY, test results | not started |

## Product design and features (D17, owner request 2026-12-04; development preview started 2026-12-06 under D21)
The owner sent 24 screenshots of another companion app as the reference for the look and for the features and
languages wanted, to be built **after the core is complete** (B02/B03 link and pairing, C01 SMS, C02 calls, and their
gates). Our own design, names, icons, sounds and text: nothing of that app's name, artwork, branding or wording is
copied (CLAUDE.md). The screenshots are not stored in the repository. Each feature gets a feasibility check before it
is promised (several touch platform limits), and calling features stay under G2/G2-MEDIA.

- **Look (both apps).** Dark background with a deep navy-to-violet gradient; rounded translucent cards; a primary
  button with an indigo-to-violet gradient and a soft glow; colourful rounded icon tiles in lists; a floating
  pill-shaped tab bar (Calls, Contacts, Messages, Settings) with a separate round keypad button; large bold titles;
  a step indicator ("Step 1 of 2"). iOS: SwiftUI with the current system materials (Liquid Glass on iOS 26+);
  Android: Compose, Material 3 with a matching custom theme. Portrait only (done, 8dec43f). RTL layouts for Arabic
  and Persian.
- **Languages.** The screenshots' settings list had seven (English, Arabic (Egypt), Simplified Chinese, Bahasa
  Indonesia, Persian, Turkish, Urdu; D28). Owner decision D34 (2026-12-07): English, Arabic, Persian and Turkish
  only; Simplified Chinese, Bahasa Indonesia and Urdu were removed from both apps (branch `claude/d34-languages`).
  Persian is accepted (D28); Arabic and Turkish are machine drafts that need a native reviewer.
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
- **Use for calls and texts.** Checked in ADR-0010 (accepted by the owner as D22, 2026-12-06): the default calling app is not possible with the
  current design (it needs `voip` and real VoIP conversations; A4), and the default messaging app does not apply (it
  only handles `im:` links; C1). Nothing to build.
- **Inside the iPhone's own apps (D22; ADR-0010 accepted with its recommended options).** Three switches, off until
  the user turns them on or answers at setup: the iPhone's system call screen for the ring only (CallKit; after the
  answer the call continues in the app, spec §15; the voice stays on the Android phone, G2-MEDIA BLOCKED), calls in
  the Phone app's Recents, the Android contacts in the Contacts app (a Contact Provider extension, iOS 18+). SMS cannot
  go into Messages (no API). **Code merged and host-tested (2026-12-07):** switches 1 and 2 with NF-1 (ba10686,
  TR #208), switch 3 in the opt-in contacts build (f2b1b47, TR #210). Open: the Settings and setup screens (with the
  UI branch), the Mac build with Xcode 27.2, the App Group registration (owner, kb-fa 04 row 16), the device tests
  T1–T16 of ADR-0010.
- **It must feel as if the SIM were in the iPhone (D25).** Plan `docs/product/NATIVE-FEEL.md` (kb-fa/11): each item
  with its honest limit; NF-1 done (above); NF-2 (reply from the notification) merged with the owner's D27 setting (ba020f5, TR #225–#226, host and CI only; device checks with the owner); NF-3 (read state, app badge) merged 4b1c9a30 (D38, TR #238; host and CI only); NF-3 in the shell and D38 item 3 merged (`claude/nf3-shell` ba9e593e, TR #242; host and CI only, device steps with the owner); later items after that.
- **Call audio, audio r2 (2026-12-06/07; D18, D23).** U1–U6 and U8 merged (TR #209, #211, #214; host only); the U6
  gate failed (13 bounds), so U7 is not started and needs a new rule design; U5 (gateway timing, lab only: the
  capture backlog guard measures only by default) merged 45531de. The commercial route is ADR-0011 (PROPOSED; eight owner decisions, kb-fa 04 row 15).
- **Customer account (D24).** Web admin and reseller panel in a separate session (`claude/admin-panel`, ADR-0012);
  sign-in in the gateway's development debug build (`claude/android-signin`, ADR-0013 PROPOSED), not merged until
  the owner agrees (kb-fa 04 row 17).
- **Help and troubleshooting.** The tour, a full guide, connection tests; the app version.
- **Owner requests of 2026-12-08 (handover day; kb-fa/14).** Done on main and installed in place (TR #250–#264): the
  Android in-app language list (Persian without region names; the system's per-app page still lists regions), the
  Vazirmatn font for Persian on both apps (OFL notice in THIRD_PARTY_NOTICES), "Legal notices" in place of "Open-source
  licences", and on the iPhone names from its own Contacts (opt-in, off by default; country-aware matching). Not yet
  seen on a phone by anyone: all four. Open with the owner: whether "no open source" also means making the GitHub
  repository private (a remote change that also affects the CI quota), whether the iPhone's language page also shows
  regions, and which screens need a design pass.
- **LAB-001 H2–H4 ran with the owner 2026-12-08** (TR #269, `evidence/EV-LAB-001-H2H4-android-1`): H2 PASS, H4 PASS by
  ear at line C, H3 UNKNOWN in the report (scores lost to a tool defect, fixed TR #270). Feasibility only; not
  G2-MEDIA. A clean re-run on the lab build that keeps the H3 scores is a small follow-up (no code change on the
  phone; the report tool is fixed). H5 (survival of screen lock / Wi-Fi off / helper kill / reboot) not yet run.
- **D39 — adopt the call-audio route in the product (iTell-style, no cable).** New workstream WS-SELFADB. The gateway
  app turns on call audio by on-device Wireless-debugging self-pairing (Shizuku-style "start via Wireless debugging", confirmed 2026-12-08 from iTell's SIM-phone Play app `com.itellapp.android.play`):
  an on-device pairing responder + ADB client over local Wi-Fi, a QR shown on the companion, then a shell-uid helper
  holding the LAB-001 permissions. The app never flips the debugging switches in code — it opens Settings and guides,
  as iTell does. Play is viable (iTell's SIM-phone app `com.itellapp.android.play` with this mechanism was installed from
  Google Play), though not risk-free (Google may remove such apps; SMS/Call-Log need a Play declaration); built
  behind a build flavour that a release-clean check can keep out of a chosen variant; honest home-screen status (active only while the helper serves); our own LK1 pairing
  and crypto unchanged; still not G2-MEDIA. Design first (revise ADR-0011, new `docs/lab/CALL-AUDIO-2-product-route.md`),
  host-tested, then device runs with the owner. Steps (2026-12-08): **S1 DONE** — design written:
  `docs/lab/CALL-AUDIO-2-product-route.md` (architecture, components, honest states, open owner decisions) and
  **ADR-0011 Revision 1** (R9 adopted as the product route; the old "lab-only / no shipping flavour" verdict
  superseded for the gateway app; the honest limits — G2-MEDIA still BLOCKED, no server audio, OEM variance, consent
  law, Play declaration — kept). **S2 DONE on the host** (a73c1130, TR #271–#273): `apps/android/selfadb` (SPAKE2
  port, AOSP pairing session, adb key/cert, TLS 1.3 client, adb connect client); the real `adb pair` paired with it, the
  real `adb connect` works against its fake adbd, SA1–SA11 caught; device-only checks listed in CALL-AUDIO-2 §11 go to
  S7. **S3+S4 DONE on the host** (TR #274–#276, CALL-AUDIO-2 §12): helper on the app's own adb stream (no socket),
  `HelperWire`/`HelperLaunch`/`HelperSession`/`HelperLink`/`HelperCallBridge`, `CallAudioLifecycle`, `:prodhelper`
  built (not packed yet); SA12–SA22 caught. **S7 transport proven on the gateway with the owner** (2026-12-09,
  `claude/selfadb-probe` a60cd6c2; EV-SELFADB-PROBE-1, TR #278–#279, CALL-AUDIO-2 §13) by a debug-only `:selfadbprobe`
  test app (never shipped, not part of `:app`): Conscrypt exporter + NUL label correct; pairing with the phone's own
  adbd; connect loopback/own-IPv4 → `exec:id`=shell; the product helper started by `app_process` from the app's own
  `base.apk` (HELLO uid 2000, 5 PINGs 2.8–6.6 ms, exits on BYE and EOF); self-grant of `WRITE_SECURE_SETTINGS` and
  re-enable + reconnect. No call placed (transport/helper only, not audio; G2-MEDIA BLOCKED). Design findings for S5:
  **pin the connect-port certificate, not the pairing one** (adbd differs per port); declare `ACCESS_LOCAL_NETWORK`
  (Android 17 needs it for NsdManager); the reboot re-enable runs only after first unlock (not direct-boot aware) and
  on this phone the setting survived both a Wi-Fi drop and a reboot. **After-reboot-then-unlock confirmed** (2026-12-09,
  «قفلش باز کردم تست کن»; `probe-postreboot.log`): once the owner rebooted and unlocked, a fresh pair + loopback connect
  gave `exec:id`=shell again (paired 451 ms, connected 555 ms); the phone was then left clean (probe uninstalled, stale
  paired entries forgotten, `adb_wifi_enabled`=1, shipping apps untouched). **S5 started (host, 2026-12-09):** the
connect-port "adb proof" is implemented as `:selfadb` `client/AdbConnectProof` (trust-on-first-use for the connect
port, then a pin the TLS handshake enforces; RECORDED/CONFIRMED/MISMATCH + forget; 5 tests, SA23–SA25). **D41 per-phone
capability** (owner 2026-12-09: no model list) implemented as `:selfadb` `service/CallAudioCapability` + `CapabilityProbe`
(verdict from the helper's HELLO + a real call's `Started`; Unknown→Offered→Working/DownlinkOnly/Unsupported, upgrade-only;
11 tests, SA26–SA29). The **honest status card** (§7) is `:selfadb` `service/CallAudioCard` — composes the connection
state with the capability verdict (Unsupported overrides; serving-but-one-way shows DownlinkOnly, never Active; 6 tests,
SA30–SA31). The **enablement guide** (§4 component 1) is `:selfadb` `enable/EnableGuide` — a pure state machine that
picks the next setup step + the Settings page to open from the phone's own state (developer options, Wireless debugging,
paired, handshake), with an iTell-style checklist; never flips a switch itself (ADR-0011 R9), a stored pairing ends setup
(10 tests, SA32–SA34). **D40** (owner 2026-12-09): ship on all three channels, capability as a per-channel flag; Google
Play rejection risk is the owner's to carry. `:selfadb` 52→84. **D42** (owner 2026-12-11, «خوب بخش های باقی مانده
ادامه بده»): build the remaining host work on the branch (no phone, no merge, no store step). **S5-a done (host,
2026-12-11, TR #284):** product flavours `direct`/`googleplay`/`bazaar`/`myket` from `app/channels.properties`
(`=selfadb`/`=plain` per channel, `-Psc.selfadb.off=` per build), the new `:callaudio` library (route permissions +
R8 keep rule) on `selfadb` channels only, and both checks extended (`check-lab-isolation.sh`: clean development and
`plain` channels, route present and no lab in `selfadb` channels, a route-off toggle build that must come out clean;
`check-release-clean.sh`: every channel's release). **S5-b done (host, 2026-12-11, TR #285):** sealed adb identity
(key + paired flag + connect pin), own-service NSD finder (API 34 callback, API 33 resolve), `SelfAdbClient` pair/connect
with the proof, the `pm grant` command, Settings facts + pages; lifecycle `SecureSettingsGranted`; SA35–SA39 caught.
**S5-c done (host, 2026-12-11, TR #286):** `CallAudioRuntime` + `RouteOps`/`AdbRouteOps` + `CallAudioRoute` (refcounted
hold, Settings and Wi-Fi observers, boot count, kept outcome, re-enable switch); the link service holds the route;
product `FlavorCallAudioPorts` + `HelperMediaPort`; SA34, SA40–SA47 caught; CI repairs TR #287. **S5-d done (host,
2026-12-11, TR #288):** `CallAudioSetupUi` port (main) + `CallAudioSetupPresenter`, `CallAudioPage`/row,
`CallAudioPairingNotice` + unexported `CallAudioPairingReceiver` (`src/productSelfadb`), en + fa strings, COPY-RULES
section 11; SA48–SA54 caught. Follow-ups: native review of the Persian strings; ar/tr call-audio strings (English
fallback today); the page on a phone with large text and TalkBack (S7). **S6 done (host, 2026-12-11, TR #289):** `src/product/AndroidManifest.xml` (shell alias the only launcher,
`MainActivity` removed, link service + boot receiver + language list), `shellRuns` (every product build), no
Developer section, licences asset in product builds, `KeystoreSealer` lazy Keystore, release-clean (only launcher, no
`MainActivity` in manifest or dex) and `:app:lintDirectDebug` in CI; SA55–SA60 caught. Follow-ups (store prep, owner
boundary): the shell's "Development preview" note and "development dial pad" wording stay until the final UI and
store text; signing, final ids (D01). **S7 product-app run (2026-12-12, EV-SELFADB-S7-1, TR #291–#293,
CALL-AUDIO-2 §14):** paired/connected/grant/helper from the app's own box with 2Tell as a pop-up over Settings; F1/F2
fixed (82db4788). **S7 follow-ups (2026-12-12, 4d6ca277 + 5e8f98ba, EV-SELFADB-S7-2, TR #294–#298, CALL-AUDIO-2 §14.1):** **F3 fixed, device-verified** (BootReceiver counts a pairing only when a companion is PAIRED, not the trust file the gateway writes at its first start; after an in-place update the never-paired product app starts nothing, `.dev` starts and reaches an authenticated READY); **F4 implemented, not device-verified** (the pairing step's "Open Settings beside 2Tell": `NEW_TASK | LAUNCH_ADJACENT | MULTIPLE_TASK`; the code notification only when Settings then covers the page, once per press; a shell probe of the flags did not enter split screen on this phone, which says nothing yet about the app's own start); **F5 implemented** (an expedited JobScheduler job does the 15 s search; the receiver returns at once; not exercised on the phone); **F6/D43** `2Tell Dev` label, the lab app uninstalled. **Next with the owner:** the pairing step with the new button (Forget pairing first, the person's own flow); if Settings still opens full screen there, the guidance to open 2Tell beside it from Recents (split screen or pop-up) leads and the button text changes. Still with the owner: pair the iPhone with the
product app (replaces the `.dev` pairing), a real call (G2-MEDIA, 3-device procedure), reboot re-enable, Forget, Wi-Fi
change, the page with large text and TalkBack. Wi-Fi-loss re-enable (CALL-AUDIO-2 §5): device-checked as
  a likely no-op on this phone (setting persisted); kept for phones that clear it; owner confirmation no longer
  blocking. Next:
  **S5+S6** iTell-style onboarding + the product UI as the default (D21 lift,
  debug scaffolding out of shipping variants) + flavour packaging + release-clean rule; **S7** device runs with the
  owner, then store-prep drafts up to the owner-only boundary (accounts, signing, final IDs/D01, Play SMS/Call-Log
  declaration + privacy policy, submission). Open owner decisions carried from CALL-AUDIO-2 §9: distribution channel
  per brand; supported-phone list; consent law. (Reboot re-enable RESOLVED 2026-12-08: automatic, like iTell, with an
  off switch.) S5 also: an R8 rule for EdDSA-Java's unused `EdDSAEngine` (`sun.security.x509`).

## Blocked tasks and the exact unblocking input
| Task | Blocker | Input needed |
|------|---------|--------------|
| Launching/debugging the iOS app from the Mac (every iOS device run) | launching needs the developer disk image Xcode 26.4 lacks for this iPhone (R19); the app is opened by hand (it ran LT1, TR #66) | the owner opens the app on the iPhone when a run needs it; long term, an Apple silicon Mac with Xcode 27 restores launch and debugging |
| LAB-001 H2–H4 | a live consenting call for the audio tests (the gateway has a SIM since 2026-12-06; SMS and call control ran, TR #203–#206) | a live call on a consenting line with the owner (D04 authorizes the lab) |
| E-MEDIA-0, G2-MEDIA | a live call for the three-device procedure (spec §19; a consenting line on a separate handset, the owner's own, exists since 2026-12-06) and a media path (ADR-0006 rev 2) | D02 |

## Estimates (after A01/A03, spec §35 "Scheduling")
Research uncertainty dominates; no launch date is given.

| Block | Focused effort | External wait | Confidence | Critical dependency |
|-------|----------------|---------------|------------|---------------------|
| B01b negotiation | 1 session | none | medium-high | — |
| B02 host interop | 2–4 sessions | none | medium | ADR-0005 checklist |
| B03–B04 on devices | 3–6 sessions | device access | medium-low | B-1, B-2, B-3 |
| C01–C02 | 3–5 sessions | test SIM/line (in place since 2026-12-06) | medium-low | store policy |
| C03 | unknown | test SIM, live call, consenting third line (E-MEDIA-0) | **low**: no supported production path established; D04 direction set (LAB-001 started) | ADR-0006 rev 2 |
| C04 | 2–4 sessions | devices, iOS 26 | low | S05 note 5 scope |
