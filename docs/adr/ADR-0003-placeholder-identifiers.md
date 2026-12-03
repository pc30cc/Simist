# ADR-0003 — Placeholder package/bundle identifiers until brand decision

Status: ACCEPTED (2026-12-03) · Reversibility: high now; LOW once registered in a store

## Decision
Use `com.example.simcompanion.*` (Android namespace/applicationId
`com.example.simcompanion.gateway`, dev suffix `.dev`; iOS bundle
`com.example.simcompanion.companion.dev`; proto `java_package`
`com.example.simcompanion.protocol.v1`). The `com.example` prefix is deliberately
non-registrable so no store identity can be created by accident.

## Follow-up
Owner decision D01 (brand, domain, final ids) and the store package/signing strategy ADR
(spec §25) must precede any store registration. Changing ids then is a mechanical rename.
