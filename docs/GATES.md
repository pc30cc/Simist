# Gate records (spec §07 mandatory format)

## G0 — scope and blockers explicit
- gate_id: G0
- required_capabilities: none (foundation)
- exact_build: commits 2874b6b, 75dbbac (+ docs commit)
- evidence_ids: TEST_RESULTS 2026-12-03 #1–#9; docs/environment.md; docs/FEASIBILITY.md
- tests_executed: host vector/property/parity/evaluator suites (Kotlin JVM, Swift Linux)
- tests_not_executed: Android app build (B-1), iOS app build (B-2), all device tests (B-3)
- result: **PASS** — scope, blockers and missing access are explicit; no tool/device access invented
- reviewer: integration lead (Claude); owner review pending
- date: 2026-12-03
- residual_limitations: Android/iOS app shells unbuilt; ADR-0005 PROPOSED; S06/S08/S11/S33 not re-read
- allowed_next_tasks: WP-B01 completion (envelope validation, Swift protobuf), WP-B02 spike (snow+UniFFI host interop), WP-B03 code (needs devices to accept), WP-C research spikes
- forbidden_dependent_tasks: Phase F commerce/backend/website; full-calling UI or copy; any store submission

## G1 — secure local communication: **PASSED** (2026-12-04, integration lead; owner review pending), within RA-001's limit
Spec §07 Phase B: one real Android-to-iPhone BLE vertical slice, pairing, authenticated messages, bounded framing,
diagnostics, disconnect/reconnect, replay rejection. Gate G1: physical bidirectional data evidence plus
interoperability/security tests; simulated transport alone cannot pass. Owner rule (D15): G1 only when truly complete.

- gate_id: G1
- required_capabilities: B01 (LF1, EV1, NV1), B02 (Noise LK1 over `snow`, PB1 QR pairing, stored keys), B03 (BLE GATT
  link), diagnostics (DIAG1/LT1), on the support pair SM-A185N (Android 17) ↔ iPhone17,2 (iOS 27.2.1) for the
  authenticated LK1 and G1 runs (the LT1 transport runs also used iPhone19,7)
- exact_build: **ab6f0c7** for every case of the G1 run (TR #140: P2–P5 keeping the owner's earlier pairing; TR #143:
  the full run P0–P5 with the owner's new QR pairing by camera); earlier device evidence on f68ade2 (TR #120–#122) and
  6083737 (TR #137); host and CI evidence on 41e2d5f → d53cd60.

| Phase B item | Physical evidence (real phones, owner present where marked) | Interoperability / security tests (host, CI) |
|---|---|---|
| BLE vertical slice, bidirectional data | LT1 GATT 13/13 ×3, 90 031 B each way, records up to 65 536 B, byte-equal echoes (TR #66, #71; unauthenticated transport only); authenticated LK1 sessions with Pong round trips on every run below | LF1 vectors (39), property and parity tests in Kotlin and Swift |
| Pairing | **the owner paired the phones by scanning the QR with the iPhone's camera on ab6f0c7** after both apps' unpair: window consumed once, both stored the pairing at key confirmation with no button, handshake check equal (TR #143 P0/P1, owner); QR-only pairing by the owner twice on f68ade2, iPhone app deletes its old pairing after a reinstall, J0–J6 7/7 (TR #121, owner); QR-only QA R0–R8 9/9: consumed, expired, foreign and cancelled QRs refused, unpair closes the session (TR #122) | PB1 vectors; pairing window and attempt tests; mutants; ADR-0007 rev 2 |
| Authenticated messages | READY `authenticated` on both phones, key confirmation lines, Pongs over sealed sessions on every run (TR #101, #121, #122, #140, #143); wrong PSK refused six times (TR #101 N5) | Noise vectors through the wrapper, 1 440 bit flips, truncations, replayed message 1, replayed/tampered records (TR #90, #118); EV1 114 cases; differential 4 017 checks / 0 failures |
| Bounded framing | records up to 65 536 B on the phones (TR #66) | LF1/EV1 limits, fail-closed deframer, fuzz/property tests |
| Diagnostics | DIAG-001 PASS on both iPhones (TR #77, #83); LT1/DIAG1 lines in every run | capability report tests |
| Disconnect / reconnect | SIGSTOP 60 s, gateway force-stop and restart, iPhone relaunch (TR #101 N2–N4, N6); restarts to RECONNECT from stored trust with the private key read per handshake (TR #121 J2/J6, #122 R7, #140 P2, #143 P2) | LinkDriver reconnect, liveness and close tests in both languages |
| Replay rejection | **refused on the phones** (TR #137 P3, #140 P3, #143 P3): the iPhone re-sent a sealed record, the gateway refused it ("record failed authentication"), nothing delivered twice, no Pong answered twice; on ab6f0c7 a new authenticated session 2.6 s (#140) and 2.5 s (#143) after the refusal (35.7 s until the iPhone noticed on 6083737, #137, FAIL, fixed) | replayed message 1 and replayed records refused (TR #90, #131); EV1 sequence rules |
| Session renewal (D19 item 4) | 3 renewals per run on the phones at ages 61.3–61.7 s (debug lifetime 60 s), each a new authenticated READY in 2.1–2.8 s, no QR, nothing stored or forgotten, the gateway told by Close(SHUTDOWN) 3 of 3 (TR #140 P4, all checks; #143 P4, the same behaviour, one log line missing from the capture); default lifetime with no renewal (P5 in both). On 6083737 the Close was lost (#137, FAIL, fixed) | renewal tests in both drivers (TR #130) |

- evidence_ids: EV-B03-LT1-1, EV-B02-LK1N-3, EV-B02-PAIRHUMAN-1, EV-B02-IOSREINSTALL-2, EV-B02-QRONLY-1, EV-B02-AUTHGATE-1,
  **EV-B02-G1-1**, gateway key storage K1–K5 (TR #113); G1 device runs TR #137, #140, #143; host TR #118, #119,
  #123–#126, #129–#131, #138; CI runs 1–3, 5 and later (TR #127, #128, #132, #136, #141, #144)
- tests_executed: listed above. Not evidence for G1: runs with debug fixture keys (TR #96–#105), the debug
  auto-confirm of revision 1, simulators, CI results (build and host evidence only)
- open items of 2026-12-04 and how they closed:
  1. Done on ab6f0c7: restart from the stored pairing after an update, key read per handshake, renewals, default
     lifetime (TR #140, #143), and **a pairing by a person by QR with an unpair before it** (TR #143 P0/P1). The run's
     own report counted the owner's quick scan in P0 because the run script began P1 10 s after the iPhone's launch
     (a script defect, fixed in c3b0da4); the same logs with `lk1-g1-report.py --p1-at-scan` (P1 cut at the iPhone's
     first PAIRING line, expectations unchanged) pass P0 and P1. The fixed script has not run on the phones yet.
  2. Done (TR #140 P3, #143 P3): the replayed record refused on the phones, a fresh authenticated session 2.5–2.6 s later.
  3. Done: CI `ios-simulator` green since c500018 (TR #128). CI is build and host evidence only.
  4. Backup, same-phone restore and new-phone transfer: not run on the phones (by design neither app's pairing
     survives them; reported separately in TEST_RESULTS "Not executed"). Not a G1 condition; listed separately.
  5. Done (TR #140): both findings of #137 fixed on the phones.
- measurement defects found by #143 (not product defects): the P1 timing above (fixed); four iPhone log lines missing
  from the capture at P4's launch, so P4's "debug lifetime used" check failed in #143 although the three renewals at
  61 s ages could only come from that lifetime (P4 passed every check on the same build in #140).
- result: **PASSED** on the evidence above: every case of the G1 run has an automated PASS on ab6f0c7 (P0/P1 TR #143
  with `--p1-at-scan`; P2, P3, P5 TR #140 and #143; P4 TR #140), and every Phase B item has physical and host evidence.
  Judged by the integration lead; **owner review pending**.
- **Accepted exception, shown separately from the passed tests:** RA-001 (`docs/security/RA-001-snow-key-state.md`,
  D19 item 3): `snow` 0.10.3 does not wipe its own key state when it drops it (TOB-SNOW-8, mcginty/snow#203 open).
  Accepted by the owner, limited to development and internal testing on the owner's phones, review 2027-01-04 and
  before any outside user; **not fixed**. G1 passes with it only under that limit; it does not extend to public
  release or outside users.
- reviewer: integration lead (Claude); owner review pending
- date: 2026-12-04
- residual_limitations: debug builds only on the phones; one support pair; the iPhone learns of a refused handshake
  only by its own timeouts (R23; after a refused replayed record it learns at once, TR #140, #143; after a refused
  handshake not yet measured); background, lock screen and reboot behaviour belong to G2-LIFECYCLE and are not
  claimed here; backup, restore and transfer reported separately
- allowed_next_tasks: G2 work (C01/C02 on a real SIM with the owner, WS-I calls and messages, WS-M LAB-001 helper,
  WS-A media path, L2CAP device wiring), C04 lifecycle; a re-run of the fixed `lk1-g1-run.sh` at a later owner session
  (not a condition)
- forbidden_dependent_tasks: the final or release D17 UI and store text until the core works (owner 2026-12-04: "after
  the core and G1"); since D21 (owner, 2026-12-06) a development-quality D17 preview in debug builds is allowed next to the
  unchanged development screens; Phase F; any claim of secure-link readiness to outside users (RA-001 limit)

## G2-CONTROL: **not decided** (evidence toward it since 2026-12-06) / G2-MEDIA / G2-LIFECYCLE: **BLOCKED**
- implementation (corrected 2026-12-04, after the WS-T merge, TR #124, #125): C01 SMS and C02 call control are
  IMPLEMENTED on the gateway and host-tested only (Robolectric and fakes; nothing DEVICE_VERIFIED); their wiring to
  the link's catalogue commands is in WS-C (not merged; merged since, TR #142); C03 media and C04 lifecycle not started. The real-SIM
  procedure for G2-CONTROL is prepared, not run: `docs/lab/SIM-001-real-sms-call-control.md` (replaced by
  `docs/lab/SIM-CONTROL-1.md`, which ran on 2026-12-06, below)
- G2-LIFECYCLE input, 2026-12-05 (TR #173, `evidence/EV-B04-BG-1.json`; ADR-0009 on a8d9bec, synthetic events only,
  debug builds, USB power): **not a gate result**. Delivered on the locked iPhone after 60 s and 300 s of silence and
  after a gateway reboot; came back on its own after range loss, iPhone Bluetooth off/on and a debug process end; FAIL
  or open: gateway Bluetooth off/on (B4; fixed d1a09af and seen recovering on the phones in the re-run TR #183,
  `evidence/EV-B04-BG-2.json`, PARTIAL, also not a gate result), iPhone restart (no READY before the owner opened the
  app: the background connect stayed pending without completing, the CONNECTING timeout did not end it,
  EV-B04-BG-1 corrections; why it did not complete is not known, follow-up host-tested only; its re-run passes only with three true B9 occurrences and a true B13, any false fails it, a null occurrence is repeated, never counted: LINK.md 5.1), force quit (needs the user), synthetic events in flight lost at a link drop (real SMS: cursor sync at the next session, host code only; a notification for a recovered message merged 06ab9e8, TR #185, host only), no battery run, no real SMS or call
- G2-CONTROL input, 2026-12-06 (TR #203–#206, `evidence/EV-SIM-CONTROL-1-1.json`, PARTIAL; procedure
  `docs/lab/SIM-CONTROL-1.md`): **not a gate result**. One gateway phone, one SIM of carrier 1, the owner's own line
  on a separate handset, debug builds ad99a58, the iPhone app in front, commands from its development command
  screen. DEVICE_VERIFIED for that configuration only: C0, S1, X1, X2, S2, C3 (202314), C4, C5. Not counted: C1
  (PASS in the report; dialled twice and the run not stopped, SC1-F11). FAIL in the report: S1 and X1 (193457), C2
  and C3 (194102), C0 (202314); C2 has not passed. E1 HOST_ONLY. Open before a decision: an outgoing call (a clean
  C1 and C2), the locked, suspended, terminated, reboot and offline variants (spec §07; all but offline wait for
  C04), the product UI, findings SC1-F5 to SC1-F11
- devices (2026-12-06): the gateway phone has one SIM of carrier 1 in its only slot; a consenting line on a
  separate handset (the owner's own) was used for SIM-CONTROL-1
- G2-MEDIA: no supported production path for genuine bidirectional cellular media has been
  established (ADR-0006 rev 2); LAB-001 requires D04
- G2-MEDIA lab procedure (audio r2 U8, 2026-12-06; DOCUMENTED, its tooling host-checked only, **not run**):
  `docs/lab/G2-MEDIA-procedure.md`. What a lab pass would mean: a `g2media` run meeting every criterion there (spec §19
  three devices, a real call with a consenting line C both ways, incoming and outgoing, three separated locations,
  public data paths off, mute honoured, the people's verdicts) is evidence for the **lab configuration only**: a
  shell-uid helper started from the Mac over USB, debug builds, those phones and OS builds. What it would not mean: a
  supported production route, a capability flag, sales copy or a payment promise; product G2-MEDIA stays **BLOCKED**
  until a supported route exists (ADR-0006 rev 2, D04, D23/ADR-0011). An M-run (`lab-001-run.sh media`) is a LAB-001
  feasibility record only; host tests, synthetic tones, loopback, detector scores and counters are never evidence on
  their own
## G3–G7: not started
