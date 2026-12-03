# Envelope validation contract — protocol 1.0 (EV1)

Status: IMPLEMENTED (contract). Normative for `envelope.proto` receivers in every language.
Limits come from `constants.json` (`limits`, `envelope_rejections`). Vectors:
`packages/test-vectors/envelope/envelope-v1.json` (generated; do not hand-edit).

## 1. Position in the receive pipeline (spec §12)

```
LF1 reassembly (FRAMING.md) → secure-record authentication (WP-B02, not yet selected)
  → EV1 envelope validation (this file) → message handler
```
EV1 input is the **authenticated** plaintext of one record plus the session context. EV1 must
never run on unauthenticated bytes in production; host tests feed it directly.

The **receiver** is stateful and owned by the session: it holds `session_id` (16 bytes),
the local role, `last_sequence` (initially 0) and a state `OPEN | FAILED`.
`FAILED` is sticky: every later input returns `FAILED`. Context per input: the LF1 channel
the record arrived on.

## 2. Outcomes
- `ACCEPT(envelope)` — hand to the handler; `last_sequence := sequence`.
- `REJECT_MESSAGE(reason, field)` — binding checks passed, the body is unusable. The
  receiver sets `last_sequence := sequence`, stays OPEN and SHOULD answer with an
  `ErrorReport{code: MALFORMED_MESSAGE, category: PROTOCOL, retryable: false,
  recovery_action: UPDATE_APP}` whose `correlation_id` is the rejected `message_id`
  (never echoing rejected field contents).
- `REJECT_FATAL(reason)` — the receiver enters FAILED; the session owner closes the
  session (`Close{PROTOCOL_ERROR}`). For `PROTOCOL_MAJOR_UNSUPPORTED` it first sends
  `ErrorReport{code: PROTOCOL_INCOMPATIBLE, recovery_action: UPDATE_APP}`.

## 3. Ordered checks (first failure wins)

| # | Reason | Outcome | Rule |
|---|--------|---------|------|
| 0 | `FAILED` | fatal | receiver already FAILED |
| 1 | `PAYLOAD_TOO_LARGE` | fatal | input length > `max_logical_payload_bytes` (checked before parsing) |
| 2 | `MALFORMED_ENCODING` | fatal | protobuf decoding fails (truncation, bad tag, invalid UTF-8 in a string field, …) |
| 3 | `PROTOCOL_MAJOR_UNSUPPORTED` | fatal | `protocol_major != 1`. Any `protocol_minor` is accepted; unknown fields are ignored |
| 4 | `BAD_MESSAGE_ID` | fatal | `len(message_id) != message_id_bytes` |
| 5 | `BAD_CORRELATION_ID` | fatal | `len(correlation_id)` not in {0, `message_id_bytes`} |
| 6 | `SESSION_MISMATCH` | fatal | `session_id` differs from the receiver's (length included) |
| 7 | `BAD_DIRECTION` | fatal | direction is UNSPECIFIED/unknown, or not the inbound direction for the local role (companion receives `GATEWAY_TO_COMPANION`; gateway receives `COMPANION_TO_GATEWAY`) |
| 8 | `BAD_CHANNEL` | fatal | channel is UNSPECIFIED/unknown, or differs from the LF1 arrival channel |
| 9 | `SEQUENCE_REPLAY` | fatal | `sequence == 0` or `sequence <= last_sequence` (unsigned 64-bit) |
| 10 | `BAD_OPERATION_ID` | fatal | `len(operation_id)` not in {0, `operation_id_bytes`} |
| 11 | `MISSING_BODY` | message | no body known to this receiver is set (absent, or a body from a newer minor) |
| 12 | `BODY_NOT_ALLOWED` | message | body not allowed on this channel/direction (§4) |
| 13 | `INVALID_BODY` | message | body semantics (§5); `field` names the first failing rule |

Protobuf edge cases on which conforming runtimes may legitimately differ (a known field
sent with the wrong wire type, groups, repeated occurrences of an embedded message or of
different `oneof` members) are deliberately not in the vectors; senders never produce them.

`field` is empty except for `INVALID_BODY`. Fields not mentioned (e.g. `sent_session_ms`,
`ttl_ms`) are not validated in EV1: freshness needs the session clock (WP-B04/D01).

## 4. Body admission
All bodies defined in 1.0 are admitted on `CHANNEL_CONTROL` only. `device_status` is
admitted only in direction `GATEWAY_TO_COMPANION`. Everything else in either direction.

## 5. Body rules (checked in this order; repeated fields element by element)

Definitions: *chars* = Unicode code points. *Control character* = U+0000–U+001F, U+007F–U+009F.
*Known enum value* = a value defined in `envelope.proto` other than the 0 (`UNSPECIFIED`) value.

| Body | `field` | Rule |
|------|---------|------|
| hello | `hello.role` | known; equals the sender's role (the role opposite to the local role) |
| hello | `hello.min_protocol_major` | `1 <= min_protocol_major <= max_protocol_major` |
| hello | `hello.app_version` | 1..`max_app_version_chars` chars, no control characters |
| hello | `hello.max_record_bytes` | `min_peer_max_record_bytes <= v <= max_record_bytes` |
| capabilities | `capabilities.reports` | count <= `max_capability_reports` |
| capabilities | `capabilities.reports.id` | known; not repeated within the message |
| capabilities | `capabilities.reports.state` | known |
| capabilities | `capabilities.reports.missing_prerequisites` | count <= `max_capability_prerequisites`; each 1..`max_prerequisite_key_chars` chars from `[A-Za-z0-9_:.-]` |
| close | `close.reason` | known |
| ping | `ping.nonce` | 1..`max_ping_nonce_bytes` bytes |
| pong | `pong.nonce` | 1..`max_ping_nonce_bytes` bytes |
| pong | `pong.correlation_id` | envelope `correlation_id` is non-empty |
| error | `error.code` | known |
| error | `error.category` | known |
| error | `error.operation_id` | length 0 or `operation_id_bytes` |
| error | `error.safe_user_message_key` | 1..`max_user_message_key_chars` chars from `[a-z0-9_.]` |
| error | `error.recovery_action` | known |
| error | `error.diagnostic_id` | 0..`max_diagnostic_id_chars` chars from `[A-Za-z0-9_-]` |
| device_status | `device_status.battery_percent` | if present, <= 100 |
| device_status | `device_status.sims` | count <= `max_sims` |
| device_status | `device_status.sims.sim_ref` | `min_sim_ref_bytes`..`max_sim_ref_bytes` bytes; not repeated |
| device_status | `device_status.sims.user_label` | <= `max_sim_label_chars` chars, no control characters |
| device_status | `device_status.sims.service_state` | known |
| ready, heartbeat, revoke | — | no rules |

Within one element, rules apply in the table's order (e.g. `id` before `state`).

## 6. Change rules
Adding a body, rule or limit: update this file, `constants.json`, the Python reference
(`gen_envelope_vectors.py`) and both validators in one change; all vector suites must pass.
A rule change that rejects previously accepted input requires a protocol-major review.
