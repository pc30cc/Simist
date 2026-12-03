# Work-package ledger (spec §35)

Implementation state (IMPL) and verification state (VER) are tracked separately.
A WP is **accepted** only when its acceptance criteria are met *in the required
environment*; no WP that needs devices can be accepted while devices are absent.
Evidence refers to `docs/TEST_RESULTS.md` (TR-date-#) and `evidence/` records (EV-…).

As of 2026-12-03, through commit 5c989f2 (+ status-docs commit). IMPL vocabulary: IMPLEMENTED (host-tested), INCOMPLETE, NOT BUILT, BLOCKED (hardware).

| WP | Title | Depends | Module / owner | IMPL | VER | Accepted | Evidence / note |
|----|-------|---------|----------------|------|-----|----------|-----------------|
| A01 | Environment and isolation | — | docs/environment.md, scripts/doctor.sh | IMPLEMENTED | host commands run | **yes (host scope)** | environment.md; blockers B-1..B-4 recorded; no other project touched; doctor must re-run each session |
| A02 | Spec/control documents | A01 | docs/, CLAUDE.md | IMPLEMENTED | review only | **yes** | all §06 documents exist; P0 rows in TRACEABILITY each have owner WP + test path |
| A03 | Current-source feasibility matrix | A01 | docs/FEASIBILITY.md, SOURCES.md, ADR-0006 | DOCUMENTED | n/a (research) | **yes (documentation)**; device confirmation pending | downlink/uplink/control/wake separated; S06/S08/S11/S33 still UNVERIFIED |
| A04 | Native shells/toolchain | A01 | apps/android, apps/ios, scripts/ | diagnostics shells written, **NOT BUILT** (`:app` never assembled; iOS app never compiled) | JVM modules + SwiftPM package BUILD_VERIFIED on Linux (Swift 6.4.3 and 6.3.3); Android `:app` BLOCKED (D12); iOS app BLOCKED (no Mac) | **no**: host parts pass; the native targets were never built | TR-2026-12-03 #2,#3,#6,#8,#9,#22–#26 |
| B01a | Protocol/framing contract: LF1 + EV1 validation | A02 | packages/protocol, test-vectors, :protocol, SimCompanionProtocol | IMPLEMENTED: LF1 framing, envelope.proto v1.0, EV1 validation rev 2 (parsed values, no canonical-bytes rule), Kotlin + Swift receivers, codegen in both languages | AUTOMATED_TEST_VERIFIED on host: LF1 39 vectors; EV1 114 vectors / 120 steps; fuzz/property; differential test (official Python runtime ↔ Kotlin ↔ Swift, 1 278 checks); mutation smoke 8/8 | **yes (bounded host scope)**. Not evidence for G1 | TR-2026-12-03 #2–#29; evidence/host/2026-12-03-5c989f2 |
| B01b | Hello / version negotiation | B01a | same | **INCOMPLETE**: EV1 checks Hello syntax only; no negotiation function, no NEGOTIATING state handling, no version-pair golden vectors (spec §10 schema evolution) | — | **no** (until negotiation + version-pair vectors pass in both languages) | next smallest task |
| B02 | Crypto selection/pairing | A03, B01 | ADR-0005, future packages/crypto-core | **INCOMPLETE**: not implemented; ADR-0005 has candidate A (snow + UniFFI) and B (TLS 1.3), with a 7-item acceptance checklist open | — | no | bounded spike only after checklist items 1–2 (locks, audit scope) |
| B03 | BLE vertical slice | A04, B01, B02 | :app transport, iOS app transport | **not implemented** | — | no | needs B02, native builds (B-1, B-2) and devices (B-3) |
| B04 | Reconnect and diagnostics | B03 | both apps | not started | — | no | |
| C01 | SMS permission/role route | A03, B03 | Android gateway | not started | — | no | Play declaration category research done (S12); Bazaar/Myket policy UNKNOWN |
| C02 | Telecom control | A03, B03 | Android gateway | not started | — | no | ROLE_DIALER obligations (S03) |
| C03 | Cellular media experiment | A03 (+B03) | test-only flavor | not started | — | no | ADR-0006 rev 2: no supported production path established; E-MEDIA-0 needs devices; LAB-001 (proposal) needs D04 |
| C04 | iOS lifecycle experiment | B04, C02 (+C03) | iOS app | not started | — | no | TN3115 rules recorded (S05) |
| C05 | Feasibility decision | C01–C04 | owner + lead | not started | — | no | |
| D01–D05 | Reliability | see §35 | — | not started | — | no | blocked by B/C |
| E01–E03 | UX, l10n, security review | see §35 | — | not started | — | no | final UI forbidden until C05 |
| F01–F07 | Commerce/backend/website | G2+G3+G4 | — | **forbidden** (spec §07) | — | no | |
| G01–G03, H01 | Release/pilot/ops | see §35 | — | not started | — | no | |

## Immediate eligible tasks (no new authorization needed)
1. B01b (smallest): Hello/version negotiation function in Kotlin and Swift + version-pair
   golden vectors (spec §10 "golden vectors for supported version pairs") + differential coverage.
2. ADR-0005 checklist items 1–2 (desk work): lock versions, read the snow audit scope and
   advisories; compare against candidate B. No Rust code before that.
3. DIAG-001 procedure ready for when the apps are built and devices exist.

## Blocked tasks and the exact unblocking input
| Task | Blocker | Input needed |
|------|---------|--------------|
| `:app` APK build | B-1 Android SDK license | owner decision D12 |
| iOS app build/run | B-2 no Mac/Xcode | Mac (macOS Tahoe 26.6+, Xcode 27.2, XcodeGen 2.49.0) attached to a session, or owner runs `scripts/build-ios.sh` locally |
| DIAG-001, B03+, all G1/G2 | B-3 no devices | device inventory D02 + attachment path |
| Durable history | B-4 no remote | D13: `pc30cc/Simist` is public: make it private, or explicitly authorize public publication (D11) |
| C03 debug-lab route | policy | owner decision D04 |

## Estimates (after A01/A03, spec §35 "Scheduling")
Research uncertainty dominates; no launch date is given.

| Block | Focused effort | External wait | Confidence | Critical dependency |
|-------|----------------|---------------|------------|---------------------|
| B01b negotiation | 1 session | none | medium-high | — |
| B02 host interop | 2–4 sessions | none | medium | ADR-0005 checklist |
| B03–B04 on devices | 3–6 sessions | device access | medium-low | B-1, B-2, B-3 |
| C01–C02 | 3–5 sessions | test SIM/line | medium-low | store policy |
| C03 | unknown | owner decision D04 | **low**: no supported production path established | ADR-0006 rev 2 |
| C04 | 2–4 sessions | devices, iOS 26 | low | S05 note 5 scope |
