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

## G1 — secure local communication: **BLOCKED** (no devices; WP-B02/B03 not implemented)
## G2-CONTROL / G2-MEDIA / G2-LIFECYCLE: **BLOCKED** (devices); G2-MEDIA documentation finding unfavourable (ADR-0006)
## G3–G7: not started
