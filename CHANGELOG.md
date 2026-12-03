# Changelog

No released versions.

## Unreleased
- 2026-12-03: project initialised (P00). LF1 framing contract with Kotlin/Swift
  implementations and shared vectors; envelope.proto v1.0; capability evaluators;
  Android/iOS diagnostics shells (unbuilt); doctor/build/test scripts; control documents.
- 2026-12-03: EV1 envelope validation contract with 100 shared vectors; Kotlin and Swift
  receivers; Swift protobuf codegen (swift-protobuf 1.42.1).
- 2026-12-03: EV1 revision 2:
  - Removed the canonical re-serialization rule; validation is now on parsed values.
  - Unknown non-zero informational enum values are accepted.
  - 114 vectors; cross-implementation differential tests; mutation smoke script.
  - ADR-0006 revision 2 separates the cellular audio problems. The uplink evaluator no
    longer cites the capture permission.
  - LAB-001 proposal, not started.
  - ADR-0005 is now a bounded candidate with an acceptance checklist.
