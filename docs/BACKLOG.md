# Work-package ledger (spec §35)

Implementation state (IMPL) and verification state (VER) are tracked separately.
A WP is **accepted** only when its acceptance criteria are met *in the required
environment*; no WP that needs devices can be accepted while devices are absent.
Evidence refers to `docs/TEST_RESULTS.md` (TR-date-#) and `evidence/` records (EV-…).

As of 2026-12-03, commits 2874b6b, 75dbbac (+ control-docs commit).

| WP | Title | Depends | Module / owner | IMPL | VER | Accepted | Evidence / note |
|----|-------|---------|----------------|------|-----|----------|-----------------|
| A01 | Environment and isolation | — | docs/environment.md, scripts/doctor.sh | IMPLEMENTED | host commands run | **yes (host scope)** | environment.md; blockers B-1..B-4 recorded; no other project touched; doctor must re-run each session |
| A02 | Spec/control documents | A01 | docs/, CLAUDE.md | IMPLEMENTED | review only | **yes** | all §06 documents exist; P0 rows in TRACEABILITY each have owner WP + test path |
| A03 | Current-source feasibility matrix | A01 | docs/FEASIBILITY.md, SOURCES.md, ADR-0006 | DOCUMENTED | n/a (research) | **yes (documentation)**; device confirmation pending | downlink/uplink/control/wake separated; S06/S08/S11/S33 still UNVERIFIED |
| A04 | Native shells/toolchain | A01 | apps/android, apps/ios, scripts/ | IMPLEMENTED | JVM modules + SwiftPM package BUILD_VERIFIED; Android `:app` and iOS app **BLOCKED** | partial: host-available builds pass; unavailable builds explicitly BLOCKED | TR-2026-12-03 #2,#3,#6,#8,#9 |
| B01 | Protocol/framing contract | A02 | packages/protocol, test-vectors, :protocol, SimCompanionProtocol | IMPLEMENTED: LF1 framing, envelope.proto v1.0 (session/diagnostics/error/device families), EV1 validation contract (ENVELOPE.md), Kotlin + Swift receivers, codegen in both languages | AUTOMATED_TEST_VERIFIED on host: LF1 39 vectors, EV1 100 vectors, fuzz/property, mutation-checked | **yes (host scope, 1.0 families)**. SMS/call/media/data families are added by C01/C02/C03/D02 under the same rules; secure record = B02 | TR-2026-12-03 #2–#16 |
| B02 | Crypto selection/pairing | A03, B01 | ADR-0005, future packages/crypto-core | PROPOSED (snow + UniFFI, Noise XKpsk3/KK) | — | no | next host-side spike: Rust interop test vectors |
| B03 | BLE vertical slice | A04, B01, B02 | :app transport, iOS app transport | not started | — | no | needs devices (B-3) and Android SDK (B-1) |
| B04 | Reconnect and diagnostics | B03 | both apps | not started | — | no | |
| C01 | SMS permission/role route | A03, B03 | Android gateway | not started | — | no | Play declaration category research done (S12); Bazaar/Myket policy UNKNOWN |
| C02 | Telecom control | A03, B03 | Android gateway | not started | — | no | ROLE_DIALER obligations (S03) |
| C03 | Cellular media experiment | A03 (+B03) | test-only flavor | not started | — | no | documentation finding: DOC-NO (ADR-0006); debug-lab route needs owner decision D04 |
| C04 | iOS lifecycle experiment | B04, C02 (+C03) | iOS app | not started | — | no | TN3115 rules recorded (S05) |
| C05 | Feasibility decision | C01–C04 | owner + lead | not started | — | no | |
| D01–D05 | Reliability | see §35 | — | not started | — | no | blocked by B/C |
| E01–E03 | UX, l10n, security review | see §35 | — | not started | — | no | final UI forbidden until C05 |
| F01–F07 | Commerce/backend/website | G2+G3+G4 | — | **forbidden** (spec §07) | — | no | |
| G01–G03, H01 | Release/pilot/ops | see §35 | — | not started | — | no | |

## Immediate eligible tasks (no new authorization needed)
1. B01 follow-up (small): Hello version negotiation function + vectors for supported
   version pairs (spec §12 "golden vectors for supported version pairs").
2. B02 spike (host only): pin snow 0.10.3, build a Rust test harness that produces
   XKpsk3/KK transcripts as vectors; UniFFI bindings for Kotlin JVM + Swift Linux.
3. DIAG-001 procedure ready for when devices exist.

## Blocked tasks and the exact unblocking input
| Task | Blocker | Input needed |
|------|---------|--------------|
| `:app` APK build | B-1 Android SDK license | owner decision D12 |
| iOS app build/run | B-2 no Mac/Xcode | Mac with Xcode 26+ attached, or owner builds locally |
| DIAG-001, B03+, all G1/G2 | B-3 no devices | device inventory D02 + attachment path |
| Durable history | B-4 no remote | private repository D13 |
| C03 debug-lab route | policy | owner decision D04 |

## Estimates (after A01/A03, spec §35 "Scheduling")
Research uncertainty dominates; no launch date is given.

| Block | Focused effort | External wait | Confidence | Critical dependency |
|-------|----------------|---------------|------------|---------------------|
| B02 host interop | 2–4 sessions | none | medium | ADR-0005 acceptance |
| B03–B04 on devices | 3–6 sessions | device access | medium-low | B-1, B-2, B-3 |
| C01–C02 | 3–5 sessions | test SIM/line | medium-low | store policy |
| C03 | unknown | owner decision D04 | **low** — documented as unavailable to ordinary apps | ADR-0006 |
| C04 | 2–4 sessions | devices, iOS 26 | low | S05 note 5 scope |
