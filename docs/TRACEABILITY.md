# Traceability: requirement → implementation → test → evidence → release

"—" means not yet existing. No requirement is released.

## P0 requirements (spec §03)

| Req | Owner WP | Implementation | Test path | Evidence | Release |
|-----|----------|----------------|-----------|----------|---------|
| P0-1 Environment audit + exact device inventory | A01 | docs/environment.md, scripts/doctor.sh | doctor run each session | TR-2026-12-03; **device inventory missing (D02)** | — |
| P0-2 Minimal native builds | A04 | apps/android (:protocol, :core, :app), apps/ios (package + App/) | scripts/build-android.sh, build-ios.sh | JVM + SwiftPM BUILD_VERIFIED; apps BLOCKED (B-1, B-2) | — |
| P0-3 BLE discovery + authenticated pairing | B02, B03 | constants.json BLE UUIDs; ADR-0005 PROPOSED | QA-001, QA-002, QA-003 (L2 + L4) | — | — |
| P0-4 Safe protocol, bounded framing, diagnostics, reconnect | B01, B04 | LF1 (Kotlin + Swift), envelope.proto, capability evaluators, diagnostics screens | LF1 vectors/property tests; QA-004; QA-016/017 later | TR-2026-12-03 #2–#16 (LF1 + EV1, host) | — |
| P0-5 Permitted SMS + call-control access | C01, C02 | — | QA-005..011, QA-032 + DIAG-001 role/permission readout | — | — |
| P0-6 Separate genuine cellular downlink/uplink feasibility | A03, C03 | evaluator: downlink (P1) UNAVAILABLE S01/S02; uplink injection (P3) UNAVAILABLE S03/S36, never via the capture permission | QA-012 (3-device, §19) | documentation only (ADR-0006 rev 2; LAB-001 proposed) | — |
| P0-7 Real iOS lifecycle delivery tests | C04 | — | QA-014 matrix | — | — |
| P0-8 Clear fallback to Android's own phone UI | C02, E01 | — | QA-032 + UX review | — | — |

## Capability flags (spec §03) → evaluators

| Flag | Kotlin evaluator rule | Swift evaluator rule | Unit test |
|------|----------------------|----------------------|-----------|
| all 23 | `AndroidCapabilityEvaluator.evaluate` | `IOSCapabilityEvaluator.evaluate` | wire-enum parity tests (both), `diagnosticsOnlyBuildNeverClaimsAWorkingFeature` |
| cellular_audio_downlink / uplink | downlink: UNAVAILABLE + S01/S02; uplink: UNAVAILABLE + S03/S36 (injection, not capture) | NOT_APPLICABLE (gateway-owned) | `cellularAudioIsUnavailableForStoreAppsWithSources`, `uplinkInjectionNeverCitesTheCapturePermission`, `cellularAudioUplinkStaysUnavailableEvenIfCapturePermissionWereGranted` (Kotlin) |
| ios_* | NOT_APPLICABLE | rules from S05 | Swift core tests |

## Protocol contract → tests

| Contract item | Kotlin | Swift | Vectors |
|---------------|--------|-------|---------|
| LF1 header/limits/errors (FRAMING.md) | LinkFraming.kt | LinkFraming.swift | link-framing-v1.json (39) |
| constants.json | ConstantsTest | ConstantsTests | — |
| envelope.proto v1.0 | protobuf-javalite codegen | swift-protobuf codegen (committed, `--check`) | SF1 `decoded` values in envelope-v1.json; differential test with the official Python runtime |
| EV1 validation rev 2 (ENVELOPE.md) | EnvelopeReceiver.kt | EnvelopeReceiver.swift | envelope-v1.json (114 cases / 120 steps); differential corpus (114) |
| Hello / version negotiation (spec §10 schema evolution) | **not implemented** | **not implemented** | none yet (version-pair golden vectors required) |
| Capability/Error enums ↔ proto | parity test | parity test (parses .proto) | — |
