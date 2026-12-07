# Evidence

Sanitized execution evidence only. Device evidence uses the spec §30 JSON format (`EV-*.json`).
Device records so far:
- `EV-DIAG-001-android-1.json` (DEVICE_VERIFIED, diagnostics build only);
- `EV-DIAG-001-ios-1.json` (BLOCKED: no install possible then);
- `EV-DIAG-001-ios-2.json` (FAIL: stale Bluetooth state on the Diagnostics screen; fixed);
- `EV-DIAG-001-ios-3.json` (PASS with the fixed build: all 23 rows as expected, diagnostics build only);
- `EV-LAB-001-H1-android-1.json` (DEVICE_VERIFIED: shell-uid permission grants only);
- `EV-B03-LT1-1.json`, `EV-B03-LT1-2.json` (LT1 BLE link test PASS, transport only; the second also records the
  gateway freeze defect and its fix). Each has a folder with the hashed, sanitized log excerpts;
- `EV-B03-LT1-3.json` (LT1 soak: 40/40 cycles on fresh connections with the gateway off screen, including
  screen off and behind the lock screen; transport and process lifecycle only);
- `EV-B03-LT1-4.json` (LT1 soak: 40/40 cycles with iPhone17,2, the app installed and launched from the Mac;
  transport only).
- `EV-DIAG-001-ios-4.json` (PASS on iPhone17,2, four launches, diagnostics build only);
- `EV-B03-LK1-1.json` (first development LK1 session on the phones: READY, Ping/Pong and iPhone-relaunch
  reconnect PASS; gateway force-stop reconnect FAIL, the zombie-link defect, fixed in 2cae74e);
- `EV-B03-LK1-2.json` (the same run with the fix and with capability reports exchanged, plus the hung-gateway
  liveness run that found the gateway's false DEGRADED after its own pause);
- `EV-B03-LK1-3.json` (the hung-gateway liveness run again with that fix, c61b450);
- `EV-B03-LK1-4.json` (the same session with the gateway app behind the launcher for 180 s). The EV-B03-LK1
  sessions are UNAUTHENTICATED development sessions.
- `EV-B02-LK1N-1.json` (first LK1 sessions **authenticated by the Noise handshake** between the phones, over debug
  fixture keys: pairing, KK reconnect after a pause and a refused RECONNECT PASS; then FAIL, the gateway stopped
  advertising after the refusal, fixed in d8b73ea).
- `EV-B02-LK1N-2.json` (the same run on a6931f1: that fix holds on the phones, and every case reached its expected
  outcome, but the wrong-PSK case showed the companion pinning the gateway before key confirmation, and the gateway
  advertising again only at its discovery timeout after a refusal; both fixed in 80e53c4).
- `EV-B02-LK1N-3.json` (the same run on 80e53c4: all six cases PASS; with a wrong PSK the companion never confirmed
  the session, never pinned and retried PAIRING only; key confirmation logged on both phones; the gateway advertised
  again within 0.1 s of each refused central leaving, or when its pause ended).
- `EV-B02-LK1N-4.json` (the same six cases on d2b9f07: all PASS; the wrong-PSK iPhone still logged a code for each
  refused handshake, the defect EV-B02-PAIR-1 found).
- `EV-B02-LK1N-5.json` (the same six cases on 7ef7708: all PASS, and the wrong-PSK iPhone logs no code since 250b3ec).
- `EV-B02-PAIR-1.json` (PB1 pairing bootstrap on the phones, cases P1–P7, with a fixture QR text as a launch
  argument: 6 of 7 PASS; P5 FAIL, the iPhone logged confirmation codes for wrong-PSK handshakes; fixed in 250b3ec).
- `EV-B02-PAIR-2.json` (the same cases on 7ef7708: 7 of 7 PASS, no code for a refused handshake; a logcat restart
  replayed the gateway's buffer into the capture, the reports drop repeated lines since b2cceaf).
- `EV-B02-PAIRQA-1.json` (QA-001/QA-002 through the apps' own pairing UI and stored keys, the QR read from the
  gateway's screen on the Mac: FAIL, the Mac's QR reader returned the text behind Vision's own diagnostics, fixed in
  879b48d; storage, window expiry, cancel and refusals of the unauthenticated fallback observed).
- `EV-B02-PAIRQA-2.json` (the same on 7ef7708 with the fixed reader: 5 of 5 QRs read; 6 of 8 cases PASS; Q3 and Q6
  FAIL: after an unpair or a rejected code the gateway's session kept answering the iPhone's Pings, fixed in 3fb2653).
- `EV-B02-PAIRQA-3.json` (the same with Q0 on 3fb2653: 9 of 9 PASS; after the unpair and the rejected code the
  gateway closed its session at once and the iPhone had no Pong after the Close; the pairing screen could not be read
  from a screenshot, FLAG_SECURE).
- `EV-B02-PAIRQA-4.json` (the same with Q9 on 742d3db: 10 of 10 PASS; an iPhone whose pairing was revoked starts no
  session at all, and the gateway sees no handshake, where 7ef7708 offered an unauthenticated one).
- `EV-B02-AUTHGATE-1.json` (cases U1–U4 on 522d534: 4 of 4 PASS; an iPhone with a stored pairing record starts no
  session even with the debug opt-in; a gateway with no pairing starts none without it and does not advertise; with
  the opt-in it runs the unauthenticated development session; Pair an iPhone runs Noise only).
- `EV-B02-PAIRQA-5.json` (cases Q0–Q9 on 522d534, right after the auth gate run: 10 of 10 PASS).
- `EV-B02-KEYSTORE-1.json` (gateway only, cases K1–K5 on 522d534: 5 of 5 PASS; no ALLOW_BACKUP, the record in
  `no_backup/`; a restart loads it, a reinstall removes it, an old sealed record written back does not open and the
  app asks for a new pairing, REPAIR_REQUIRED).
- `EV-B02-PAIRHUMAN-1.json` (the pairing by a person on 522d534: camera scan, code 225715 compared and confirmed on
  both phones, both PAIRED; after a restart both reconnect from the stored trust; no switch, no QR text, no
  unauthenticated session).
- `EV-B02-IOSREINSTALL-1.json` (the iPhone app uninstalled and installed again on 522d534: the old pairing was gone at
  the first launch, the debug opt-in ran only on the iPhone without a record, a person paired again; gap: the log does
  not show whether the app or iOS removed the Keychain item).
- `EV-B02-IOSREINSTALL-2.json` (ADR-0007 revision 2 on f68ade2, with the owner, cases J0–J6: 7 of 7 PASS; after an
  uninstall and install the app's own install check found the old Keychain item without an install id and deleted
  it, a second launch found none; the owner paired by the QR alone before and after, no code, no button; both
  reconnected from stored trust after a restart).
- `EV-B02-QRONLY-1.json` (the QR-only pairing QA run on f68ade2, hands off, cases R0–R8: 9 of 9 PASS; FLAG_SECURE;
  consumed, expired, cancelled and wrong QRs refused with nothing stored; no confirm switch exists; unpair closes the
  session; leak check 0).
- `EV-B02-G1-1.json` (the full G1 run on ab6f0c7 with the owner, P0–P5: the owner's QR pairing by camera, unpair,
  restart, replay refused, three renewals, default lifetime. Run report FAIL from a run-script timing defect (P0/P1)
  and a capture gap (P4's lifetime line); with `--p1-at-scan` every case passes except that one log-line check; the
  handshake check pseudonymized).
- `EV-B03-L2CAP-1.json` (ADR-0008 L2CAP channels on the phones, cases L0–L3, three runs with the owner present:
  run 1 on cfd36b0 FAIL from a run-script race, fixed in 5912709; run 2 FAIL only because the gateway's Bluetooth stack
  ended the LE link 7.7 s after the last channel closed, fixed in 4e06dac; run 3 (gateway 4e06dac, iPhone cfd36b0)
  PASS: 20 BULK records byte-equal at 135 kbit/s, a stale offer refused at the channel handshake's first message, the
  decline of an unused purpose, the control session unaffected; BULK with debug users only, no call, no MEDIA).
- `EV-B04-LIFE-1.json` (lifecycle observation with the owner present, steps S1–S7, gateway 4e06dac, iPhone cfd36b0:
  READY held with the gateway's screen off and in forced deep Doze; the iPhone app in the background or locked loses
  the session and is READY by RECONNECT 2.4–2.6 s after it is in front (no iPhone background delivery yet); report FAIL
  on S5 only: a home-screen launch of the debug iPhone build ran the LT1 soak, refused by the paired gateway (fixed in
  1081d1e, not re-run); after a gateway reboot no start by itself and none before the first unlock; after an iPhone
  restart READY 2.1 s after launch. Not G2-LIFECYCLE evidence: no SMS or call in any state).
- `EV-B04-S5FIX-1.json` (S5 re-check with the owner present: the iPhone update cfd36b0 → 1081d1e kept the pairing; the
  first icon launch and, after a force quit, a second icon launch each gave install check passed, PAIRED, RECONNECT and
  READY authenticated in 2.18 / 1.78 s; no LT1 line, no unauthenticated attempt, no handshake failure; report exit 0.
  Closes S5 of EV-B04-LIFE-1 for 1081d1e only; not a background, lock-screen or delivery result).
- `EV-B04-BG-1.json` (ADR-0009 background run with the owner present, states B0–B10, both apps a8d9bec, synthetic
  events only: received and posted after 60 s and 300 s of silence with the iPhone app on screen, in the background and
  locked, and after a gateway reboot (the gateway's BootReceiver started the session after the first unlock); the
  locked iPhone came back on its own after range loss, its Bluetooth off/on (Settings, Control Center) and a debug
  process end; FAIL/open: gateway Bluetooth off/on (B4), iPhone restart (the background connect stayed pending
  without completing, at least about 20 s and most likely about 38 s, until the owner opened the app; the 38 s is an
  inference, see the record's third correction; corrected in the record: the 10 s connect timeout
  did not end it), force quit (needs the user), synthetic events in flight lost at a link drop (see the record's correction about real SMS); report exit 0. PARTIAL; not
  G2-LIFECYCLE evidence: synthetic, no SMS or call, not a battery run).
- `EV-B04-BG-2.json` (ADR-0009 background re-run with the owner present, states B4, B11, B12, both apps 63e54b9,
  synthetic events only, TR #183–#184: after its Bluetooth went off and on, with and without the iPhone connected, and
  after a Stop while off and a Start, the gateway came back on its own (F1 of EV-B04-BG-1 fixed on the phones), the
  locked iPhone reconnected by itself in B4 and the event after each restore was delivered and seen; report exit 1
  only because the owner first tapped the gateway's debug Start of the unauthenticated LT1 echo test in B12 and the
  iPhone rejected 45 handshakes (nothing accepted). Findings F7–F11 (rejection back-off, echo-start hazard, stale
  run-script text, session start after an install, report start line). PARTIAL; not G2-LIFECYCLE evidence: synthetic,
  no SMS or call, not a battery run; B9 and B13 not run).
- `EV-SIM-CONTROL-1-1.json` and `EV-SIM-CONTROL-1-1/` (SIM-CONTROL-1's first run, 2026-12-06, TR #203–#206: a real
  SIM of carrier 1 in the gateway, the owner's own line on a separate handset as the consenting line, both apps
  ad99a58, the iPhone app in front, commands from its development command screen; four captures: 192916 ran no case
  (zsh case-list defect), 193457 stopped after two taps sent two SMS, 194102 all cases, 202314 C0 and C3 again).
  DEVICE_VERIFIED for this phone, its one SIM and carrier 1 only: C0, S1, X1, X2, S2, C3 (202314), C4, C5. Not
  counted: C1 (PASS in the report; dialled twice and the run not stopped, SC1-F11). FAIL in the report: S1 and X1
  (193457: two taps sent two SMS, the run stopped), C2 (194102, still failing), C3 (194102), C0 (202314, most likely
  a capture loss, SC1-F9). E1 HOST_ONLY. The run logs' begins line
  holds `<withheld>` in place of the 8-hex hash prefix (SC1-F8); `sim-report-fixed-STAMP.json` is the fixed report's
  output, `sim-report-STAMP.json` the ad99a58 report's (parity only, not results); `SHA256SUMS` covers the folder.
  PARTIAL; evidence toward G2-CONTROL, gate not yet decided; no call audio through the iPhone (not G2-MEDIA); no
  background, lock or reboot).

None of these is G1/G2 evidence on its own. `EV-B02-PAIRHUMAN-1` (revision 1) and `EV-B02-IOSREINSTALL-2` (revision 2) are the
person-run pairings that G1 needs, but G1 stays BLOCKED until its other conditions are met (docs/STATE.md).

`host/<date>-<commit>/` holds machine-readable **host** (Linux container) results produced by
`scripts/host-evidence.sh` and `scripts/mutation-smoke.sh`:
- Kotlin JUnit XML;
- Swift xunit XML;
- the differential report;
- the mutation result;
- `summary.json`.

These are L2 evidence only. They never count toward G1/G2. Commands and interpretation are in
`docs/TEST_RESULTS.md`.

Rules: real commit/build ids and timestamps only; synthetic or consenting test data only;
no phone numbers, IMSI/ICCID/IMEI, message bodies, OTPs, contacts or call audio;
simulator/mock/loopback runs are labelled with their real `environment_kind` and never
count toward G1/G2. SIM-CONTROL run logs: the begins line's line tag (or the older unsalted
sha256 field) is replaced by `<withheld>` in every committed copy, and
`scripts/check-line-tag-withheld.sh` must exit 0 before every evidence commit
(`docs/lab/SIM-CONTROL-1.md` section 5).
