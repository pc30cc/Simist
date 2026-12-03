# Project state

- **Phase:** A (foundation & feasibility) — with WP-B01 started.
- **Spec:** `docs/MASTER_SPEC.txt`, sha256 `7c63619712f32d53c9436d5e35bece4dc4a231e8fad31e24eb503598b22eea1a`.
- **Last verified commit:** `75dbbac` (host: Kotlin JVM 58 tests + Swift package 17 tests incl. 39 parameterized vector cases, all passing; see TEST_RESULTS 2026-12-03).
- **Repository:** local only, branch `main`, **no remote** (ephemeral container — risk R16).
- **Host:** Claude Code cloud container (Linux). No Mac, no phones, Android SDK packages not installed.

## Gates
| Gate | State |
|------|-------|
| G0 | **PASS** (2026-12-03) — see GATES.md |
| G1 | BLOCKED (devices; B02/B03 not implemented) |
| G2-CONTROL | BLOCKED (devices) — documented route CONDITIONAL |
| G2-MEDIA | BLOCKED (devices) — documentation finding unfavourable (ADR-0006) |
| G2-LIFECYCLE | BLOCKED (devices) |
| G3–G7 | not started |

## Capability flags
All 23 flags: verification = none. Documentation status in FEASIBILITY.md.
The diagnostics apps report `NOT_IMPLEMENTED` / `UNAVAILABLE` / `NEEDS_*` only; there is
no "verified" state in code.

## Next three actions
1. Owner: decide D12 (Android SDK license in container), D13 (private remote), D02 (devices).
2. WP-B01: envelope validator + protobuf round-trip tests (Kotlin), swift-protobuf codegen, envelope vectors.
3. WP-B02 host spike: snow 0.10.3 Noise XKpsk3/KK transcript vectors + UniFFI bindings, interop tests in both languages.

## Resume
Use Prompt P10 (spec §37). Run `scripts/doctor.sh` first: tools installed in this session
(Swift in /root/swift-6.4.3, Android cmdline-tools in /root/android-sdk) may be gone.
