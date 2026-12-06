# Envelope validation contract — protocol 1.0, EV1 revision 2

Status: IMPLEMENTED (contract) and host-tested in Kotlin and Swift. Normative for
`envelope.proto` receivers in every language. Limits come from `constants.json` (`limits`,
`envelope_rejections`). Vectors: `packages/test-vectors/envelope/envelope-v1.json`
(generated; do not hand-edit).

Protocol 1.1 (2026-12-04, WS-P): the application message catalogue adds bodies, their admission and their
rules in `MESSAGES.md`; this file's checks are unchanged and run first. Two 1.0 vectors were changed because
their "unknown" values became defined: the future body uses field 199 (was 60) and the unknown error code is
99 (was 13).

Revision 2 (2026-12-03, pre-release; no deployed peers, so no compatibility cost):
removed byte-equality re-serialization from the vectors, added explicit wire-acceptance
rules (§3), accepted unknown non-zero values of informational enums (§6), and added the
record-authentication and operation-deduplication rules (§8, §9).

## 1. Position in the receive pipeline (spec §12)

```
LF1 reassembly (FRAMING.md) → secure-record authentication of the transmitted bytes
  (WP-B02, library not yet accepted) → EV1 envelope validation (this file) → handler
```
EV1 input is the **authenticated plaintext exactly as transmitted** in one record, plus the
session context. EV1 must never run on unauthenticated bytes in production; host tests feed
it directly.

The **receiver** is stateful and owned by the session: it holds `session_id` (16 bytes),
the local role, `last_sequence` (initially 0) and a state `OPEN | FAILED`.
`FAILED` is sticky: every later input returns `FAILED`. Context per input: the LF1 channel
the record arrived on.

## 2. Outcomes
- `ACCEPT(envelope)` — hand the parsed message to the handler; `last_sequence := sequence`.
- `REJECT_MESSAGE(reason, field)` — binding checks passed, the body is unusable. The
  receiver sets `last_sequence := sequence`, stays OPEN and SHOULD answer with an
  `ErrorReport{code: MALFORMED_MESSAGE, category: PROTOCOL, retryable: false,
  recovery_action: UPDATE_APP}` whose `correlation_id` is the rejected `message_id`
  (never echoing rejected field contents).
- `REJECT_FATAL(reason)` — the receiver enters FAILED; the session owner closes the
  session (`Close{PROTOCOL_ERROR}`). For `PROTOCOL_MAJOR_UNSUPPORTED` it first sends
  `ErrorReport{code: PROTOCOL_INCOMPATIBLE, recovery_action: UPDATE_APP}`.

## 3. Wire acceptance — EV1 is not a canonical-encoding rule

Protobuf serialization is not canonical: equal messages may have different valid
encodings, and a runtime's deterministic output is not a cross-language or cross-version
canonical form. EV1 therefore imposes **no wire subset beyond what the protobuf runtime
parses**, and every EV1 decision is taken on parsed values:

- Any field order is accepted.
- Explicitly encoded default values are accepted and mean the same as absent fields
  (except `optional` fields, whose presence is observed — `device_status.battery_percent`,
  `device_status.charging`).
- Repeated occurrences follow protobuf parsing rules: the last value wins for a singular
  scalar or bytes/string field; occurrences of a singular embedded message are merged; if
  several members of the `body` oneof appear, the last one is the body.
- Unknown fields (e.g. added by a newer minor) are ignored for validation and never
  interpreted.
- Non-minimal varints accepted by the runtime are accepted.

Receivers MUST NOT re-serialize a message to compare, hash, sign, authenticate or
deduplicate it, and the tests do not use re-serialized byte equality as a validity or
conformance criterion. Conformance is checked semantically (§10).

Cases where runtimes may legitimately behave differently are excluded from the vectors
and never produced by our senders: a known field with an unexpected wire type, and groups
(wire types 3/4).

## 4. Ordered checks (first failure wins)

| # | Reason | Outcome | Rule |
|---|--------|---------|------|
| 0 | `FAILED` | fatal | receiver already FAILED |
| 1 | `PAYLOAD_TOO_LARGE` | fatal | input length > `max_logical_payload_bytes` (checked before parsing) |
| 2 | `MALFORMED_ENCODING` | fatal | protobuf decoding fails (truncation, field number 0, invalid wire type, invalid UTF-8 in a string field, …) |
| 3 | `PROTOCOL_MAJOR_UNSUPPORTED` | fatal | `protocol_major != 1`. Any `protocol_minor` is accepted |
| 4 | `BAD_MESSAGE_ID` | fatal | `len(message_id) != message_id_bytes` |
| 5 | `BAD_CORRELATION_ID` | fatal | `len(correlation_id)` not in {0, `message_id_bytes`} |
| 6 | `SESSION_MISMATCH` | fatal | `session_id` differs from the receiver's (length included) |
| 7 | `BAD_DIRECTION` | fatal | direction is not the inbound direction for the local role (companion receives `GATEWAY_TO_COMPANION`; gateway receives `COMPANION_TO_GATEWAY`); 0 and unknown values fail |
| 8 | `BAD_CHANNEL` | fatal | channel is 0, unknown, or differs from the LF1 arrival channel |
| 9 | `SEQUENCE_REPLAY` | fatal | `sequence == 0` or `sequence <= last_sequence` (unsigned 64-bit) |
| 10 | `BAD_OPERATION_ID` | fatal | `len(operation_id)` not in {0, `operation_id_bytes`} |
| 11 | `MISSING_BODY` | message | no body known to this receiver is set (absent, or a body from a newer minor) |
| 12 | `BODY_NOT_ALLOWED` | message | body not allowed on this channel/direction (§5); catalogue bodies also by minor (MESSAGES.md §2) |
| 13 | `INVALID_BODY` | message | body semantics (§7; catalogue bodies MESSAGES.md §4); `field` names the first failing rule |

`field` is empty except for `INVALID_BODY`. Fields not mentioned (e.g. `sent_session_ms`,
`ttl_ms`) are not validated in EV1: freshness needs the session clock (WP-B04/D01).

## 5. Body admission
All bodies defined in 1.0 are admitted on `CHANNEL_CONTROL` only. `device_status` is
admitted only in direction `GATEWAY_TO_COMPANION`. Everything else in either direction.
Catalogue bodies (minor 1) follow the table in MESSAGES.md §2 and need `protocol_minor >= 1`. That table also lists
`synthetic_event` (field 32, diagnostics range): a debug-builds-only test event (MESSAGES.md §10a, ADR-0009 decision 8),
admitted like a catalogue body (G→C, control, minor >= 1).

## 6. Enum values and schema evolution

proto3 enums are open: a receiver sees values added by a newer peer as unknown integers.

- **Binding enums** (`direction`, `channel`, `hello.role`) must equal one specific value;
  0 and unknown values fail as listed in §4/§7.
- **Informational enums** must not be 0 (`UNSPECIFIED` is a sender bug). An unknown
  non-zero value is **accepted** by EV1 and the handler applies this fallback, which never
  triggers an action:

| Field | Handler fallback for an unknown value |
|-------|---------------------------------------|
| `capabilities.reports.id` | ignore that report |
| `capabilities.reports.state` | treat as `UNKNOWN` |
| `close.reason` | close normally; log reason as unknown |
| `error.code`, `error.category` | show the generic error; no automatic retry |
| `error.recovery_action` | treat as `NONE` |
| `device_status.sims.service_state` | display as unknown |
| `device_status.roles_held`, `device_status.features` (element, minor 1) | ignore that element |

Catalogue enums (minor 1) are classified binding or informational in MESSAGES.md §3.

Adding a value to an informational enum is therefore a minor change. Adding a binding-enum
value, or giving an existing value a new meaning, requires a major change.

## 7. Body rules (checked in this order; repeated fields element by element)

Definitions: *chars* = Unicode code points. *Control character* = U+0000–U+001F, U+007F–U+009F.
*Non-zero* = any value other than the enum's 0 value.

| Body | `field` | Rule |
|------|---------|------|
| hello | `hello.role` | equals the sender's role (the role opposite to the local role) |
| hello | `hello.min_protocol_major` | `1 <= min_protocol_major <= max_protocol_major` |
| hello | `hello.app_version` | 1..`max_app_version_chars` chars, no control characters |
| hello | `hello.max_record_bytes` | `min_peer_max_record_bytes <= v <= max_record_bytes` |
| capabilities | `capabilities.reports` | count <= `max_capability_reports` |
| capabilities | `capabilities.reports.id` | non-zero; numeric value not repeated within the message |
| capabilities | `capabilities.reports.state` | non-zero |
| capabilities | `capabilities.reports.missing_prerequisites` | count <= `max_capability_prerequisites`; each 1..`max_prerequisite_key_chars` chars from `[A-Za-z0-9_:.-]` |
| close | `close.reason` | non-zero |
| ping | `ping.nonce` | 1..`max_ping_nonce_bytes` bytes |
| pong | `pong.nonce` | 1..`max_ping_nonce_bytes` bytes |
| pong | `pong.correlation_id` | envelope `correlation_id` is non-empty |
| error | `error.code` | non-zero |
| error | `error.category` | non-zero |
| error | `error.operation_id` | length 0 or `operation_id_bytes` |
| error | `error.safe_user_message_key` | 1..`max_user_message_key_chars` chars from `[a-z0-9_.]` |
| error | `error.recovery_action` | non-zero |
| error | `error.diagnostic_id` | 0..`max_diagnostic_id_chars` chars from `[A-Za-z0-9_-]` |
| device_status | `device_status.battery_percent` | if present, <= 100 |
| device_status | `device_status.sims` | count <= `max_sims` |
| device_status | `device_status.sims.sim_ref` | `min_sim_ref_bytes`..`max_sim_ref_bytes` bytes; not repeated |
| device_status | `device_status.sims.user_label` | <= `max_sim_label_chars` chars, no control characters |
| device_status | `device_status.sims.service_state` | non-zero |
| device_status | minor-1 fields | after the rules above: MESSAGES.md §4.1 (`sims.slot_index`, `sims.carrier_name`, `sims.signal_level`, `roles_held`, `features`) |
| ready, heartbeat, revoke | — | no rules |

Within one element, rules apply in the table's order (e.g. `id` before `state`).

**Revoke use (not an EV1 rule; ADR-0007 decision 10 amendment, PROPOSED, held for the owner on branch
`ws-r/refusal-owner`, host-tested only).** EV1 checks nothing in `revoke` and that does not change. The LK1 drivers
send it only sealed in the current session, only in READY or DEGRADED of an authenticated session, by the side whose
user unpairs while PAIRED, immediately before that side's existing Close. A received `revoke` is reported to the app
only over an authenticated session (otherwise logged and dropped); before READY it is a protocol failure like any
other non-negotiation body. The gateway only logs it. The companion acts on it only for its stored pairing's own
session while PAIRED: it forgets its pin and stops reconnecting. It is never a reason to delete data. PAIRING.md
section 8 and LINK.md 5.1 "Revoke on Unpair".

Version negotiation (choosing the session's protocol from two `Hello` messages) is **not
part of EV1**: EV1 only checks that `Hello` is well formed. Negotiation is NV1, specified in
`NEGOTIATION.md` and run after EV1 accepts the peer's `Hello`.

## 8. Authentication covers transmitted bytes

The secure record layer (WP-B02) authenticates the exact bytes that were transmitted. The
receiver authenticates first, then parses those same bytes. Nothing is ever authenticated,
signed or MACed over a re-serialization of a parsed message, and a sender never needs to
reproduce another implementation's encoding.

## 9. Operation identity and deduplication

Sensitive commands (SMS send, call actions; defined in WP-C01/C02/D01) carry
`operation_id` (16 random bytes). The deduplication key is
`(authenticated peer identity, operation_id)`. When an operation id is seen again, the
receiver compares an **explicit, per-command list of intent fields** (defined next to each
command message, compared as parsed values) with the recorded intent:
equal → return the recorded outcome; different → reject as a conflicting reuse. A hash of
serialized protobuf bytes is never used as an operation identity or for this comparison.

## 10. Conformance testing
- `envelope-v1.json`: each `ACCEPT` step lists the expected semantic decoding (`decoded`,
  the SF1 form defined in `packages/test-vectors/differential/README.md`); implementations
  compare parsed values, never re-serialized bytes.
- Differential tests (`scripts/differential-test.sh`): the official Python runtime, Kotlin
  (protobuf-javalite) and Swift (swift-protobuf) each encode the same semantic messages and
  each decode and validate every other implementation's bytes; results must agree
  semantically. Byte equality between producers is reported for information only.

## 11. Change rules
Adding a body, rule or limit: update this file, `constants.json`, the Python reference
(`gen_envelope_vectors.py`) and both validators in one change; all vector and differential
suites must pass. A rule change that rejects previously accepted input requires a
protocol-major review once peers are deployed.
