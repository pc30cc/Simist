# WS-P — application message catalogue (branch `claude/ws-p-catalogue`)

Session: cloud container (Linux), 2026-12-04. No Mac, no phones, nothing installed on a device.
Base: `main` at `1a1cea3`. Status words per CLAUDE.md.

## What was built

| Item | Status |
|---|---|
| `packages/protocol/MESSAGES.md` — the catalogue contract (protocol 1.1): admission, conventions, ordered body rules, sync/cursor/reconciliation, operation states and intent, calls, USSD (system API only), L2CAP offer/bind/release, error codes, privacy | DOCUMENTED |
| `envelope.proto`: 23 new `Envelope.body` members (L2CAP 26–28, `operation_update` 41, `status_request` 51, SMS 60–63, calls 80–84, sync/contacts/call log 120–125, USSD 150–152), 8 new `ErrorCode` values (13–20), minor-1 fields of `DeviceStatus`/`SimStatus` (roles held, served features, revision, slot, carrier, signal bucket, roaming, defaults). Nothing deleted, nothing renumbered | IMPLEMENTED |
| `constants.json` → `catalogue` (limits + admission table). `protocol.minor` stays 0 (see open question 1) | IMPLEMENTED |
| Python reference: `catalogue_reference.py` (rules on SF1), `proto_schema.py` (reads the proto for the hand codec), `gen_envelope_vectors.py` extended (catalogue bodies, packed repeated varints, minor gate, device_status minor-1 rules) | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| Golden vectors `packages/test-vectors/catalogue/catalogue-v1.json` (229 cases: 61 accepted incl. every body, 161 INVALID_BODY, 6 BODY_NOT_ALLOWED, 1 PAYLOAD_TOO_LARGE; rejections cover oversize, missing required, unknown binding enum, bad cursor, admission by minor/direction/channel, a page over 64 KiB, an unpacked-repeated wire form). The generator fails if any rule field lacks a rejecting vector | AUTOMATED_TEST_VERIFIED |
| `envelope-v1.json` regenerated: two 1.0 vectors changed because their "unknown" values became defined (future body 60 → 199, unknown error code 13 → 99); device_status SF1 gained the minor-1 fields | AUTOMATED_TEST_VERIFIED |
| Kotlin `CatalogueValidator.kt` (+ `CatalogueLimits`, `OperationIntent`), wired into `EnvelopeReceiver.kt`; `CatalogueTest.kt` (vectors, constants and admission parity, intent) | IMPLEMENTED, AUTOMATED_TEST_VERIFIED |
| Swift `CatalogueValidator.swift` (+ `CatalogueLimits`, `OperationIntent`), wired into `EnvelopeReceiver.swift`; regenerated `envelope.pb.swift`; `CatalogueTests.swift` | IMPLEMENTED, AUTOMATED_TEST_VERIFIED (Linux Swift 6.3.3 only) |
| SF1 test mappers for catalogue bodies, generated from the proto: `CatalogueSemantics.kt` (test source set), `CatalogueSemantics.swift` (`SimCompanionWireSemantics`, test support) by `gen_catalogue_semantics.py`, checked by `generate-vectors.sh --check` | IMPLEMENTED |
| Differential test covers the catalogue (official Python runtime maps catalogue bodies through descriptors) | AUTOMATED_TEST_VERIFIED |
| Mutation smoke: 15 new entries (K20–K25, S23–S28, P5–P7) | AUTOMATED_TEST_VERIFIED (60/60 caught) |

Not built (out of scope or later): handlers, the operation journal, telephony adapters (WS-T), the L2CAP
transport (coordinator), any UI. Nothing from 2tell-old was copied; its PROTOCOL.md §5–7 and fixtures were read
as design input only (no JSON format, no crypto, no USSD screen automation).

Files touched outside the obvious ownership, with reason: `scripts/generate-vectors.sh` (two new generators),
`scripts/differential-test.sh` (comment), `scripts/mutation-smoke.sh` (entries + catalogue generator in
`vector_check`), `apps/android/protocol/build.gradle.kts` (declares the envelope and catalogue vector
directories as test inputs, so Gradle cannot skip tests after a vector change),
`packages/test-vectors/differential/*`, `EnvelopeTests.swift` (`bodyName` needs a `default` for the new
oneof cases). No change to the link driver, pairing, secure session, the apps or the shared docs.

## Commands and results

All on this container (Linux x86_64), Python 3 system interpreter, JDK via the committed Gradle wrapper,
Swift 6.3.3 (`/root/swift-6.3.3`, installed this session as instructed).

| # | Command | Tree | Result |
|---|---|---|---|
| 1 | `scripts/doctor.sh` | base | exit 0 (Android app build and iOS app build BLOCKED, as expected) |
| 2 | `scripts/test-protocol.sh` (baseline) | base, mid-edit | exit 3: Gradle got HTTP 429 from Maven Central through the proxy (dependency download, not code); Swift 161 tests in 18 suites passed; differential BLOCKED (protoc not yet fetched). Retried Gradle with `--max-workers=1`: dependencies resolved |
| 3 | `python3 -I .../gen_catalogue_vectors.py` | work | 229 cases; reference reproduces every declared outcome; every rule field has a rejecting vector |
| 4 | `./gradlew :protocol:test` | `bac2c50` | 585 tests, 0 failures (`CatalogueTest`: 232 = 229 vectors + 3) |
| 5 | `swift test` | `3c7a12e` | 166 tests in 19 suites passed; `CatalogueTests.vector` with 229 cases passed |
| 6 | `scripts/differential-test.sh` | work → `fec0f39` | 4017 checks, 0 failures (was 1278); byte-identical encodings python/kotlin/swift 332/332 (informational); selftest verdict/semantic/missing all detected |
| 7 | `git clone . /tmp/mclone && cd /tmp/mclone && scripts/mutation-smoke.sh` | `fec0f39` (last code change) | exit 0; baseline kotlin/swift/vector suites pass; **60/60 mutations caught**, all reverted (45 existing + 15 new: K20–K25, S23–S28, P5–P7); main working tree unchanged: true |
| 8 | `scripts/test-protocol.sh` | `d959bc5` | **exit 0**: vectors fresh (framing 39, envelope 114 cases/120 steps, negotiation 25, pairing 3/31/7, catalogue 229, mappers 23 bodies/28 messages); Kotlin `:protocol` 585 + `:core` 12 tests, 0 failures; Swift generated code up to date; Swift 166 tests in 19 suites passed; differential 4017 checks, 0 failures |
| 9 | `scripts/generate-vectors.sh --check` | `d959bc5` | exit 0 |
| 10 | `scripts/generate-swift-proto.sh --check` | `d959bc5` | exit 0 (protoc 36.2 = libs 4.36.2, swift-protobuf 1.42.1) |

Commits after `fec0f39` change only documentation (`MESSAGES.md`, `ENVELOPE.md`, `NEGOTIATION.md`, this file),
so the mutation result applies to the pushed code.

## Not run, and why
- Android `:app` build and anything on a device: no Android SDK needed for this work, no phones (D15).
- iOS app build (Xcode), Swift on macOS: no Mac in this session. Swift ran on Linux 6.3.3 only.
- Kotlin `:core` tests ran as part of `test-protocol.sh` (no change to `:core`).
- `scripts/test-secure-session.sh`: no change to the secure session.

## Open questions for the coordinator
1. **Advertising minor 1.** `constants.json` `protocol.minor` stays 0 so `LinkDriver` keeps offering 1.0 and
   `LinkDriverTest` (asserts the agreed minor is 0) is untouched. Raise it to 1 when the apps handle the
   catalogue, and update that assertion. Receivers already validate catalogue bodies and refuse them in a
   minor-0 envelope.
2. **`Capabilities` after READY.** MESSAGES.md §5.1 keeps the 1.0 `Capabilities` reports at session start and
   puts the live "what the gateway serves" view in `device_status.features`. `LinkDriver` currently logs and
   ignores `Capabilities` after READY; fine for this design. New `CapabilityId` values (contacts, call log,
   USSD, L2CAP) were **not** added because `:core`'s `AndroidCapabilityEvaluatorTest` requires the wire enum to
   equal the core enum one-to-one (outside WS-P ownership). Decide whether to add them there.
3. **L2CAP bind placement.** `l2cap_bind` is admitted on control, bulk and media so the transport can carry it
   either on control or as the first record on the new channel. How the new channel's records are protected
   (same Noise session vs a derived one; Noise transport nonces are sequential, so two transports sharing one
   cipher state need ordering) is the transport's decision; tighten the admission set once chosen.
4. **Bulk channel.** Pages and reconciliation may use `CHANNEL_BULK`; `LinkDriver` today sends everything on
   control. Both are admitted.
5. **Wall-clock fields** (`timestamp_ms`, `started_ms`, `min_timestamp_ms`) are the gateway's clock and only for
   display/filtering, never for freshness (which uses the envelope's session clock).
6. **Limits are PROPOSED** (page 50 items, body 4000 chars, cursor 64 B, 256 ranges, …); tune with device data.
7. For WS-T: the gateway side must persist `event_seq` and cursors per pairing, keep the journal with
   `OperationIntent`, check `features`/roles at execution time, refuse emergency numbers with the platform API,
   and use only `sendUssdRequest`.
