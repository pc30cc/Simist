# Test plan (spec §30)

Layers: L1 domain/unit · L2 parser/crypto interop/property · L3 native integration ·
L4 real Android+iPhone pair · L5 three-device cellular · L6 store sandbox/backend ·
L7 usability/endurance/battery/RC. A higher layer is never passed by a lower-layer substitute.

## Implemented automated suites (host)

| Suite | Layer | Location | Covers | Command |
|-------|-------|----------|--------|---------|
| LF1 vectors (Kotlin) | L2 | apps/android/protocol/src/test/.../LinkFramingVectorTest.kt | 7 encode + 32 decode vectors incl. all 15 error codes | `scripts/test-protocol.sh` |
| LF1 vectors (Swift) | L2 | apps/ios/Tests/SimCompanionProtocolTests | same vectors | same |
| LF1 property/fuzz (Kotlin, Swift) | L2 | same files | random round trips up to max record, seq wrap 65535→0, 3 000 random unit streams within budget | same |
| Constants parity (Kotlin, Swift) | L2 | ConstantsTest(s) | every value in constants.json, error-code list, BLE UUIDs | same |
| Capability evaluators (Kotlin, Swift) | L1 | core tests | no false "working" claims; downlink capture and uplink injection evaluated separately (uplink never cites the capture permission, ADR-0006); hardware gaps; enum parity with proto | same |
| EV1 envelope vectors (Kotlin, Swift) | L2 | EnvelopeVectorTest.kt / EnvelopeTests.swift | 114 cases / 120 steps (EV1 rev 2): every ACCEPT compared as SF1 parsed values (never re-serialized bytes); 10 wire variants (field order, explicit defaults, duplicates, merges, oneof replacement, non-minimal varints, unknown fields); unknown non-zero enum values; all 14 rejection reasons; multi-step sticky-failure/sequence cases | `scripts/test-protocol.sh` |
| EV1 differential (official Python runtime, Kotlin, Swift) | L2 | packages/test-vectors/differential, `sc-difftool`, `:protocol:diffTool` | each implementation encodes the same SF1 messages and decodes + validates every producer's bytes (fixture, python, kotlin, swift): 1 278 checks; negative-control selftest; byte equality informational only | `scripts/differential-test.sh` |
| Mutation smoke | L2 meta | `scripts/mutation-smoke.sh` | 8 planted bugs (Kotlin/Swift receivers, Python reference) in a temporary worktree must each be caught; main tree untouched | same |
| EV1 fuzz/property (Kotlin, Swift) | L2 | EnvelopeReceiverPropertyTest.kt / EnvelopeTests.swift | 20 000 mutated/random inputs never crash; fatal ⇒ FAILED; unsigned sequence; input copying | same |
| Vector + codegen freshness | L2 | generators `--check`, `generate-swift-proto.sh --check` | committed vectors and Swift code equal fresh output | `scripts/test-protocol.sh` |

Machine-readable host results: `scripts/host-evidence.sh <dir>` (Kotlin JUnit XML, Swift xunit,
differential report, summary.json); stored under `evidence/host/`.

QA-004 (parser abuse) is covered on host for LF1 and EV1 (envelope/protobuf semantics);
secure-record tests come with WP-B02.

## Planned (blocked or later)

| Scenario | Layer | Blocked by |
|----------|-------|-----------|
| Android `:app` unit/instrumented tests | L3 | Android SDK (B-1) |
| iOS app build + simulator UI smoke | L3 | macOS/Xcode (B-2) |
| DIAG-001 capability diagnostics on real phones | L4-prep | devices (B-3) |
| QA-001..003 pairing/wrong-peer/replay | L2+L4 | WP-B02/B03 + devices |
| QA-005..011 command durability | L1/L3/L5 | WP-D01 + C01/C02 |
| QA-012..014 audio/lifecycle | L5 | G2-MEDIA route (D04) + devices |
| QA-019 privacy canaries | L2/L4 | logging/diagnostics export (B03+) |
| QA-022..031 commerce/ops | L6 | Phase F |
| QA-032 emergency/service-code guards | L1/L3 | WP-C02 |

Device procedures live in `tests/procedures/`.
