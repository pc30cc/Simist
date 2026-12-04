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

## G1 — secure local communication: **NOT PASSED** (assessed 2026-12-04; was BLOCKED)
Spec §07 Phase B: one real Android-to-iPhone BLE vertical slice, pairing, authenticated messages, bounded framing,
diagnostics, disconnect/reconnect, replay rejection. Gate G1: physical bidirectional data evidence plus
interoperability/security tests; simulated transport alone cannot pass. Owner rule (D15): G1 only when truly complete.

- gate_id: G1
- required_capabilities: B01 (LF1, EV1, NV1), B02 (Noise LK1 over `snow`, PB1 QR pairing, stored keys), B03 (BLE GATT
  link), diagnostics (DIAG1/LT1), on the support pair SM-A185N (Android 17) ↔ iPhone19,7 (iOS 27.2)
- exact_build: device evidence on **f68ade2** (TR #120–#122) and **6083737** (TR #137: the owner's pairing of #135
  kept, P2–P5; key read per handshake, renewal and the replay probe on the phones) and **ab6f0c7** (TR #140: the same
  run after the two link fixes of TR #138, **P2–P5 all PASS**); host and CI evidence on 41e2d5f → ab6f0c7.

| Phase B item | Physical evidence (real phones, owner present where marked) | Interoperability / security tests (host, CI) |
|---|---|---|
| BLE vertical slice, bidirectional data | LT1 GATT 13/13 ×3, 90 031 B each way, records up to 65 536 B, byte-equal echoes (TR #66, #71; unauthenticated transport only); authenticated LK1 sessions with Pong round trips on every run below | LF1 vectors (39), property and parity tests in Kotlin and Swift |
| Pairing | QR-only pairing by the owner twice, iPhone app deletes its old pairing after a reinstall, J0–J6 7/7 (TR #121, owner); QR-only QA R0–R8 9/9: consumed, expired, foreign and cancelled QRs refused, unpair closes the session (TR #122) | PB1 vectors; pairing window and attempt tests; mutants; ADR-0007 rev 2 |
| Authenticated messages | READY `authenticated` on both phones, key confirmation lines, 23–42 Pongs per run over sealed sessions (TR #101, #121, #122); wrong PSK refused six times (TR #101 N5) | Noise vectors through the wrapper, 1 440 bit flips, truncations, replayed message 1, replayed/tampered records (TR #90, #118); EV1 114 cases; differential 4 017 checks / 0 failures |
| Bounded framing | records up to 65 536 B on the phones (TR #66) | LF1/EV1 limits, fail-closed deframer, fuzz/property tests |
| Diagnostics | DIAG-001 PASS on both iPhones (TR #77, #83); LT1/DIAG1 lines in every run | capability report tests |
| Disconnect / reconnect | SIGSTOP 60 s, gateway force-stop and restart, iPhone relaunch (TR #101 N2–N4, N6); restarts to RECONNECT from stored trust (TR #121 J2/J6, #122 R7) | LinkDriver reconnect, liveness and close tests in both languages |
| Replay rejection | **refused on the phones** (TR #137 P3, #140 P3): the iPhone re-sent a sealed record, the gateway refused it ("record failed authentication"), nothing delivered twice, no Pong answered twice. On 6083737 the iPhone noticed the dropped session only after 35.7 s (#137, FAIL); on ab6f0c7 a new authenticated session 2.6 s after the refusal (#140, PASS) | replayed message 1 and replayed records refused (TR #90, #131); EV1 sequence rules |
| Session renewal (D19 item 4) | 3 renewals per run on the phones at ages 61.3–61.7 s (debug lifetime 60 s), each a new authenticated READY in 2.1–2.8 s, no QR, nothing stored or forgotten (TR #137 P4, #140 P4). On 6083737 the gateway never received the iPhone's Close(SHUTDOWN) (#137, FAIL); on ab6f0c7 it did at each renewal, 3 of 3 (#140, PASS) | renewal tests in both drivers (TR #130) |

- evidence_ids: EV-B03-LT1-1, EV-B02-LK1N-3, EV-B02-PAIRHUMAN-1, EV-B02-IOSREINSTALL-2, EV-B02-QRONLY-1, EV-B02-AUTHGATE-1,
  gateway key storage K1–K5 (TR #113); G1 device runs TR #137, #140; host TR #118, #119, #123–#126, #129–#131, #138; CI runs 1–3, 5 (TR #127, #128, #132, #136)
- tests_executed: listed above. Not evidence for G1: runs with debug fixture keys (TR #96–#105), the debug
  auto-confirm of revision 1, simulators, CI results (build and host evidence only)
- tests_not_executed / open before G1 can pass:
  1. Mostly done (TR #140 on ab6f0c7): restart to RECONNECT from the stored pairing after an update (P2), key read
     per handshake (no key unreadable in any case), three renewals (P4), default lifetime (P5), all PASS. Still open:
     a pairing by a person by QR on the current build (P0/P1; #137 and #140 kept the owner's pairing made on f68ade2)
     and an unpair on it.
  2. Done (TR #140 P3, ab6f0c7): the replayed record refused on the phones, nothing delivered twice, a fresh
     authenticated RECONNECT 2.6 s later. (On 6083737 the recovery took too long, #137.)
  3. Done: the CI `ios-simulator` job is green since c500018 (run 1 failed at the x86_64 link, TR #127; run 2 all
     three jobs green, TR #128). CI is build and host evidence only.
  4. Backup, same-phone restore and new-phone transfer: not run on the phones (by design neither app's pairing
     survives them; reported separately in TEST_RESULTS "Not executed").
  5. Done (TR #140): the re-run on ab6f0c7, P2–P5 all PASS; both findings of #137 fixed on the phones.
- result: **NOT PASSED**. All physical and host evidence is in except item 1's last part: a pairing by a person by
  QR (and an unpair) on the current build, one owner run of `scripts/mac/lk1-g1-run.sh` (P0–P5, about 10 minutes),
  checked by `scripts/mac/lk1-g1-report.py`. Item 4 (backup, restore, transfer) stays reported separately.
- **Accepted exception, shown separately from the passed tests:** RA-001 (`docs/security/RA-001-snow-key-state.md`,
  D19 item 3): `snow` 0.10.3 does not wipe its own key state when it drops it (TOB-SNOW-8, mcginty/snow#203 open).
  Accepted by the owner, limited to development and internal testing on the owner's phones, review 2027-01-04 and
  before any outside user; **not fixed**. G1 may pass with it only under that limit; it does not extend to public
  release or outside users.
- reviewer: integration lead (Claude); owner review pending
- date: 2026-12-04
- residual_limitations: debug builds only on the phones; one support pair; the iPhone learns of a refused handshake
  only by its own timeouts (R23; after a refused replayed record the iPhone now learns at once, TR #140; after a refused handshake not yet measured); background, lock screen and reboot behaviour belong to G2-LIFECYCLE and are not
  claimed here
- allowed_next_tasks: the open items above; WS-L host work (L2CAP, ADR-0008 PROPOSED); C01/C02 host work; SIM test
  preparation
- forbidden_dependent_tasks: D17 visual design and the seven languages (after G1, owner); Phase F; any claim of
  secure-link readiness to outside users

## G2-CONTROL / G2-MEDIA / G2-LIFECYCLE: **BLOCKED**
- implementation (corrected 2026-12-04, after the WS-T merge, TR #124, #125): C01 SMS and C02 call control are
  IMPLEMENTED on the gateway and host-tested only (Robolectric and fakes; nothing DEVICE_VERIFIED); their wiring to
  the link's catalogue commands is in WS-C (not merged); C03 media and C04 lifecycle not started. The real-SIM
  procedure for G2-CONTROL is prepared, not run: `docs/lab/SIM-001-real-sms-call-control.md`
- devices: the gateway phone has **no SIM**; there is no third handset / consenting remote line
- G2-MEDIA: no supported production path for genuine bidirectional cellular media has been
  established (ADR-0006 rev 2); LAB-001 requires D04
## G3–G7: not started
