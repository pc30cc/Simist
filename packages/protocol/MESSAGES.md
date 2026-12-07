# Application message catalogue — protocol 1.1 (MC1)

Status: IMPLEMENTED (schema, validation) and AUTOMATED_TEST_VERIFIED on the host in Kotlin, Swift and the
Python reference (WS-P, 2026-12-04). Not wired to the apps: no handler, telephony adapter or device run
exists yet (WS-T and the coordinator). Normative for every receiver of these bodies.

Sources: master spec §10 (L2CAP CoC), §12, §13, §16, §17, §18, §23. Design input (verdict ADAPT DESIGN, no
format or crypto copied): 2tell-old `protocol/PROTOCOL.md` §5–7 and `protocol/fixtures` — sync paging,
`sync.ids` id reconciliation, send result then delivery report, call events and commands, USSD, status.

Schema: `proto/simcompanion/v1/envelope.proto` (section "Application message catalogue"). Limits and the
admission table: `constants.json` → `catalogue`. Reference rules: `packages/test-vectors/generator/
catalogue_reference.py`. Vectors: `packages/test-vectors/catalogue/catalogue-v1.json` (generated; do not
hand-edit). Validators: `CatalogueValidator.kt` (`apps/android/protocol`), `CatalogueValidator.swift`
(`apps/ios/Sources/SimCompanionProtocol`), both called by `EnvelopeReceiver`.

## 1. Position

The catalogue bodies are members of `Envelope.body`. They travel only inside the authenticated LK1 session
(Noise, ADR-0005) and pass the full EV1 pipeline first (ENVELOPE.md §4 checks 0–10: size, decoding, major,
ids, session, direction, channel, sequence, operation id length). LF1 framing, the Noise session and NV1
are unchanged. The catalogue adds three EV1 steps for its bodies: admission (§2, `BODY_NOT_ALLOWED`) and
the body rules (§4, `INVALID_BODY` with `field`). A rejected body never reaches a handler, never triggers
telephony, SMS, storage or a retry, and the session stays open (ENVELOPE.md §2 `REJECT_MESSAGE`).

## 2. Version and admission

- The catalogue is **protocol minor 1** (C1 in NEGOTIATION.md: additive). `constants.json` →
  `catalogue.protocol_minor = 1`. The build constant `protocol.minor` is **1** since WS-C (2026-12-04): both
  apps handle the catalogue (gateway `CommandRouter`, companion `SimCompanionCommands`). A sender sends a
  catalogue body only when the negotiated minor is >= 1.
- **Admission** (checked in this order of evidence, one verdict `BODY_NOT_ALLOWED`, `field` empty):
  1. the envelope's `channel` is in the body's channel set;
  2. the envelope's `direction` matches the body's flow;
  3. the envelope's `protocol_minor >= 1`.
- A receiver built before minor 1 sees catalogue bodies as unknown: `MISSING_BODY` (ENVELOPE.md §4 #11).

| Body | Field | Flow | Channels |
|---|---|---|---|
| `l2cap_offer` | 26 | G→C | control |
| `l2cap_bind` | 27 | C→G | control, bulk, media (see §10) |
| `l2cap_release` | 28 | both | control |
| `operation_update` | 41 | G→C | control |
| `status_request` | 51 | C→G | control |
| `sms_page` | 60 | G→C | control, bulk |
| `sms_event` | 61 | G→C | control |
| `sms_send` | 62 | C→G | control |
| `sms_modify` | 63 | C→G | control |
| `call_state` | 80 | G→C | control |
| `call_snapshot` | 81 | G→C | control |
| `call_command` | 82 | C→G | control |
| `call_dial` | 83 | C→G | control |
| `missed_call` | 84 | G→C | control |
| `sync_request` | 120 | C→G | control, bulk |
| `reconcile_request` | 121 | C→G | control, bulk |
| `reconcile_result` | 122 | G→C | control, bulk |
| `dataset_changed` | 123 | G→C | control |
| `contacts_page` | 124 | G→C | control, bulk |
| `call_log_page` | 125 | G→C | control, bulk |
| `ussd_request` | 150 | C→G | control |
| `ussd_response` | 151 | G→C | control |
| `ussd_session_ended` | 152 | G→C | control |
| `synthetic_event` | 32 | G→C | control (debug builds only, §10a) |

G = Android gateway, C = iPhone companion. Commands and live events are control-only; bulk pages may use the
bulk channel so they never hold up call events (spec §10 priority: security → call controls → call events →
SMS → status → bulk sync). `device_status` (50, EV1 1.0) keeps its 1.0 admission (G→C, control).

## 3. Conventions

- *chars* = Unicode code points. *Control character* = U+0000–U+001F, U+007F–U+009F.
- **plain text** (`min..max`): code points within bounds, no control characters.
- **body text** (`min..max`): code points within bounds; control characters other than TAB, LF, CR are not
  allowed (SMS and USSD texts keep their line breaks).
- **ref**: opaque reference minted by the gateway, `min_ref_bytes..max_ref_bytes` (8..16) random bytes.
  `sim_ref` and `call_ref` are never IMSI, ICCID, IMEI, subscription id, line number or call log row id.
  *optional ref*: empty or a ref.
- **operation id**: exactly `operation_id_bytes` (16).
- **cursor**: opaque bytes minted by the gateway, `0..max_cursor_bytes` (64); *required cursor*: `1..64`.
- **id range** list: at most `max_id_ranges` (256) ranges; each `1 <= first <= last`; strictly ascending and
  not overlapping (`first > previous last`); inside the window when one is given (`window.first <= first`,
  `last <= window.last`). A **window** is present and has `1 <= first <= last`.
- **Number charsets** (all ASCII):
  - *observed number* (`call_state`, `missed_call`, call log): `[0-9+*#]`, at most `max_number_chars` (40),
    may be empty; **must be empty unless `presentation == ALLOWED`** (a withheld number is never carried).
  - *stored number* (contacts, as typed by the user): `[0-9+*#,;() ./-]`, 1..40.
  - *destination* (`sms_send`, `call_dial`): `^\+?[0-9]{1,20}$`. No `*`/`#` (MMI and USSD go through
    `ussd_request` only; spec §16), no pause characters (in-call digits go through DTMF).
  - *DTMF*: `[0-9*#A-D]`, 1..`max_dtmf_digits` (32).
  - *USSD code*: `^[*#][0-9*#]+#$`, at most `max_ussd_code_chars` (32), so at least 3 chars.
- **Enums.** Every enum's 0 is `UNSPECIFIED` and is rejected where the field is required.
  - **Binding** enums must hold a value this receiver knows; unknown values reject the message, so a command
    or event from a newer peer is never mapped to another action: `sync_request.dataset`,
    `reconcile_request.dataset`, `reconcile_result.dataset`, `sms_event.kind`, `sms_modify.action`,
    `call_command.action`, `l2cap_offer.purpose`, `l2cap_bind.purpose`. Adding a value to one of these needs
    a new minor **and** senders must not use it unless the peer's negotiated minor includes it.
  - **Informational** enums: unknown non-zero values are accepted; the handler applies this fallback, which
    never triggers an action:

| Field | Fallback for an unknown value |
|---|---|
| `operation_update.kind` | match the operation by `operation_id` only |
| `operation_update.state` | treat as `OUTCOME_UNKNOWN` (never as success, never resubmit) |
| `operation_update.error_code`, `error.code` | generic error, no automatic retry |
| `sms_page.messages.box`, `sms_event.message.box` | show in "other" |
| `call_state.direction` / `status` | show the call as "unknown state", offer no action |
| `call_state.supported_actions` (element) | ignore that element |
| `call_state.end_cause` | "call ended" |
| `*.presentation` | treat as `UNKNOWN` (no number shown) |
| `dataset_changed.dataset` | ignore the message |
| `contacts_page.contacts.phones.type` | "other" |
| `call_log_page.entries.type` | show without a type icon |
| `ussd_session_ended.reason`, `l2cap_release.reason` | "ended" |
| `device_status.roles_held`, `device_status.features` (element) | ignore that element |

## 4. Body rules (first failure wins; `field` names the rule)

Before the body's own rules, two envelope-level rules (in this order):
1. `sms_send`, `sms_modify`, `call_command`, `call_dial`, `ussd_request` (journaled commands): the envelope
   `operation_id` is required (16 bytes) → field `<body>.operation_id`.
2. `sms_page`, `contacts_page`, `call_log_page`, `reconcile_result` (answers): the envelope
   `correlation_id` is required (the request's `message_id`) → field `<body>.correlation_id`.

Repeated fields are checked element by element; within an element in the order listed.

| Body | `field` | Rule |
|---|---|---|
| l2cap_offer | `.offer_id` | 16 bytes |
| | `.psm` | `l2cap_min_psm..l2cap_max_psm` (0x80..0xFF, LE dynamic range) |
| | `.purpose` | binding: BULK or MEDIA |
| | `.valid_for_ms` | `1..max_l2cap_offer_valid_ms` (30 000) |
| l2cap_bind | `.offer_id`, `.purpose` | 16 bytes; binding |
| l2cap_release | `.offer_id`, `.reason` | 16 bytes; non-zero |
| synthetic_event | `.seq` | >= 1 (debug builds only, §10a) |
| operation_update | `.operation_id` | 16 bytes; if the envelope `operation_id` is set it is equal |
| | `.kind`, `.state` | non-zero |
| | `.revision` | >= 1 |
| | `.error_code` | non-zero if state is FAILED or REFUSED; zero if state is ACCEPTED..DELIVERY_REPORTED; free for OUTCOME_UNKNOWN and unknown states |
| | `.call_ref` | optional ref |
| | `.segment_count` | <= `max_sms_segments` (255) |
| | `.segments` | sent, delivered, failed each <= segment_count; sent + failed <= segment_count |
| status_request | — | no rules |
| sms_page | `.messages` | count <= `max_page_items` (50) |
| | `.messages.*` | SmsMessage rules below; `id` unique in the page |
| | `.next_cursor` | required cursor |
| sms_event | `.kind` | binding |
| | `.message` | RECEIVED/CHANGED: present, SmsMessage rules (prefix `sms_event.message`); REMOVED: absent |
| | `.removed_id` | RECEIVED/CHANGED: 0; REMOVED: >= 1 |
| | `.event_seq` | >= 1 |
| sms_send | `.sim_ref` | ref (an explicitly selected SIM) |
| | `.destination` | destination |
| | `.body` | body text 1..`max_sms_body_chars` (4000) |
| sms_modify | `.action` | binding |
| | `.ids` | 1..`max_modify_ids` (100), each >= 1, unique |
| call_state | (CallState) | rules below, prefix `call_state` |
| call_snapshot | `.calls` | count <= `max_calls` (4); CallState rules, prefix `call_snapshot.calls`; `call_ref` unique |
| call_command | `.call_ref` | ref |
| | `.action` | binding |
| | `.dtmf_digits` | DTMF if action is DTMF; empty otherwise |
| call_dial | `.sim_ref`, `.number` | ref; destination |
| missed_call | `.call_ref` | ref |
| | `.number`, `.presentation` | observed number; presentation non-zero; number empty unless ALLOWED (reported as `.number`) |
| | `.sim_ref`, `.started_ms` | optional ref; >= 1 |
| sync_request | `.dataset` | binding |
| | `.cursor` | cursor (0..64) |
| | `.page_size` | `1..max_page_items` |
| | `.fetch_ids` | id range list; not together with a non-empty cursor |
| reconcile_request | `.dataset`, `.window`, `.held` | binding; window; id range list inside the window |
| reconcile_result | `.dataset`, `.window`, `.removed`, `.missing` | binding; window; id range lists inside the window |
| dataset_changed | `.dataset`, `.event_seq` | non-zero; >= 1 |
| contacts_page | `.contacts` | count <= 50 |
| | `.contacts.id` | >= 1, unique |
| | `.contacts.display_name`, `.organization` | plain text 0..`max_name_chars` (128) |
| | `.contacts.phones` | count <= `max_contact_phones` (16) |
| | `.contacts.phones.number`, `.type`, `.label` | stored number; non-zero; plain text 0..`max_label_chars` (32), non-empty only with CUSTOM |
| | `.contacts.stable_id` | empty or `contact_stable_id_bytes` (16), unique among the non-empty ones of the page |
| | `.next_cursor` | required cursor |
| call_log_page | `.entries` | count <= 50 |
| | `.entries.id` | >= 1, unique |
| | `.entries.number`, `.presentation` | as missed_call |
| | `.entries.type`, `.started_ms`, `.sim_ref` | non-zero; >= 1; optional ref |
| | `.next_cursor` | required cursor |
| ussd_request | `.sim_ref`, `.code` | ref; USSD code |
| ussd_response | `.operation_id`, `.text` | 16 bytes; body text 0..`max_ussd_text_chars` (512) |
| ussd_session_ended | `.operation_id`, `.reason` | 16 bytes; non-zero |

**SmsMessage** (prefix `sms_page.messages` or `sms_event.message`): `id` >= 1 (unique in a page) →
`address` plain text 0..`max_address_chars` (64; alphanumeric sender ids and short codes are kept as they
are) → `box` non-zero → `body` body text 0..4000 → `timestamp_ms` >= 1 → `sim_ref` optional ref →
`operation_id` empty or 16 bytes → `segment_count` <= 255.

**CallState**: `call_ref` ref (unique in a snapshot) → `revision` >= 1 → `direction` non-zero → `status`
non-zero → `sim_ref` optional ref → `number` observed-number charset → `presentation` non-zero → `number`
empty unless ALLOWED → `supported_actions` <= `max_call_actions` (8), non-zero, unique → `end_cause`
non-zero if status is ENDED, zero if status is another known value (free for an unknown status) →
`operation_id` empty or 16 bytes → `emergency` implies no `supported_actions`.

### 4.1 device_status, minor-1 fields

EV1 1.0 rules first (ENVELOPE.md §7), then, per SIM: `slot_index` (if present) <= `max_slot_index` (3);
`carrier_name` plain text 0..`max_carrier_name_chars` (64); `signal_level` (if present) <=
`max_signal_level` (4); then `roles_held` <= `max_roles` (4), non-zero, unique; `features` <=
`max_features` (32), non-zero, unique. `revision` has no rule (0 = a 1.0 sender). These rules hold at any
minor (a 1.0 sender never sets the fields).

## 5. Semantics

### 5.1 Status
- After READY the gateway sends `device_status` and `call_snapshot` unasked; again on change and on
  `status_request`. `device_status.revision` increases with every snapshot (0 = a 1.0 sender); a
  receiver drops a snapshot whose revision is not higher than the last one.
- `battery_percent` is a bucket: senders round down to a multiple of 5. `signal_level` is a 0–4 bucket.
  Neither is a precise measurement.
- `roles_held`: the gateway's current Android roles (dialer, SMS, call screening). `features`: the catalogue
  families the gateway serves **now** (permission and role checks included). A companion sends a request of
  a family only when it is listed; the gateway answers anything else with `UNSUPPORTED_CAPABILITY`. The EV1
  1.0 `Capabilities` reports stay the prerequisite-level view (spec §03) and are sent at session start.

### 5.2 Operations (spec §12 delivery semantics, §13 journal)
- Journaled commands: `sms_send`, `sms_modify`, `call_dial`, `call_command`, `ussd_request`. The envelope
  carries `operation_id` (16 random bytes, minted by the companion when the user acts, persisted before
  sending). The deduplication key is `(authenticated peer identity, operation_id)`.
- The gateway answers each with `operation_update` messages for the same `operation_id`: the first is
  correlated (envelope `correlation_id` = the command's `message_id`), later ones are not. `revision` starts
  at 1 and increases; a receiver drops an update whose revision is not higher than the last one it applied.
- States: `ACCEPTED` (validated, journaled) → `SUBMITTED` (the platform side effect was attempted) →
  `COMPLETED` (observed, non-SMS) or `SENT_REPORTED` → `DELIVERY_REPORTED` (SMS). Terminal failures:
  `FAILED` (observed, with `error_code`), `REFUSED` (not executed: role, permission, SIM, expired, emergency,
  conflict; with `error_code`), `OUTCOME_UNKNOWN` (submitted, no trustworthy result: never resubmitted;
  spec §13). A transport ACK, `ACCEPTED`, `SUBMITTED`, `SENT_REPORTED` and `DELIVERY_REPORTED` keep their own
  meanings and are never shown as one "success".
- A repeated `operation_id` with the same intent (§6) returns the recorded state with `duplicate = true`;
  with a different intent it is refused with `OPERATION_CONFLICT` and nothing runs.
- Freshness: the gateway refuses (`COMMAND_EXPIRED`) a command whose envelope `ttl_ms` has passed by its
  session clock (ENVELOPE.md: freshness is not an EV1 check). Commands are never replayed automatically
  after a reconnect (spec §13).
- SMS multipart: `segment_count` and the per-state segment counters; a partly failed message is not resent
  automatically.

### 5.3 Sync: pages, cursors, reconciliation, events
- **Gateway ids** (`SmsMessage.id`, `Contact.id`, `CallLogEntry.id`) are the gateway's stable local row ids
  (>= 1), meaningful only inside one pairing. They are not phone numbers and never a global message id.
- **Paging.** `sync_request{dataset, cursor, page_size, min_timestamp_ms}` → one page of that dataset
  (`sms_page`, `call_log_page`, `contacts_page`), correlated. `next_cursor` is always set: with `has_more` the
  companion asks again with it; without, it stores it as the resume point for the next incremental sync.
  The gateway applies `min_timestamp_ms` (SMS, call log) in its read before paging, so rows dated before it
  neither take a place in a page nor count for `has_more`. For SMS, and for the call log after a cursor,
  `next_cursor` never passes a row inside the window that was not sent (a page with none leaves the cursor
  unchanged). Exception: a call-log request with an empty cursor is the gateway's "recent calls" read (spec
  §18): one page of the newest rows inside the window, `has_more = false`; older calls inside the window are
  not sent, and `next_cursor` is the call log's highest id at the read (the last row sent if the byte budget
  cut the page; unchanged if the page is empty), so a sync from it brings only calls written after the read.
  Pages hold at most `max_page_items` and must fit `max_logical_payload_bytes`: the gateway stops filling a
  page before the byte budget (a page over 64 KiB is a fatal EV1 rejection, vector
  `rej-sms-page-over-payload-limit`). Pages are lower priority than call traffic.
- **Cursors** are opaque, gateway-minted, persisted by the companion per dataset and pairing. A cursor the
  gateway cannot honour (unknown, expired, history deleted, store reset) is answered with `ErrorReport{code:
  CURSOR_INVALID, recovery_action: RETRY_LATER}` correlated to the request; the companion then restarts with
  an empty cursor and reconciles (no silent gap).
- **Explicit fetch.** `sync_request.fetch_ids` (no cursor) asks for exactly those ids (`min_timestamp_ms` does
  not apply).
- **Reconciliation** (2tell `sync.ids`, redesigned): `reconcile_request{dataset, window, held}` lists the ids
  the companion holds inside a window; `reconcile_result` (correlated, same window) lists `removed` (delete
  locally) and `missing` (fetch with `fetch_ids`). Large id sets are split into several windows by the
  companion. Deleting a companion cache never deletes on the gateway (spec §12).
- **Events.** `sms_event` (RECEIVED, CHANGED, REMOVED) and `dataset_changed` carry `event_seq`, one
  increasing sequence per gateway and pairing (persisted; removed at Unpair, so a new pairing starts again at 1). A gap
  (`event_seq != last + 1`) or a restart makes the companion sync from its cursor; duplicates (`event_seq <= last`)
  are dropped.
- **Gateway behaviour: which SMS rows become events** (gateway, PRIVACY_DATA_MAP RG10 and RG18; no wire change;
  host-tested only, not checked on a device). `sms_event` RECEIVED is sent only for a new inbox row (`box` INBOX).
  Sent, outbox, draft, failed, queued and other rows (the gateway's own sends among them) are never sent as events,
  take no `event_seq`, and reach the companion with the cursor sync. The gateway reports each provider row once, in id
  order. Within one pairing, rows that arrive while no authorized session runs (out of range, link drop, restart) are
  sent as events when the next session becomes active, before anything else of that session: since 89da8ca they leave
  before the device status, the call snapshot and the answer to any request the link handles after the session became
  active (before it they were queued behind those answers). Unpair, and a new pairing's first authorized session, make
  every SMS on the phone at that moment history: no event is ever sent for it (the pairing's sync lists it). The
  gateway keeps the time of that moment; when its SMS store could not be read then, or was answered as empty
  (permission missing, provider error, a read the system answers with no rows), it sends events only for SMS dated at
  or after that time once a read works, so history dated before it is not sent as events and an SMS that arrives after
  the boundary still gets its event (one dated before it, by a clock set back, gets none; the sync lists it). Since
  a2076da the first read that works then decides every row up to the newest one at that read: only those dated at or
  after the boundary's time and at most 2 minutes after the read's own time become events (history dated ahead by a
  clock that ran fast, or by a network timestamp, does not; history dated between the boundary and that read still
  does), and later rows are taken by id. One exception: when 200 or more rows up to that newest one are dated at or
  after the boundary's time, that read decides only the rows up to the 200th of them, and the rows after it are taken
  by id, whatever their date (PRIVACY_DATA_MAP RG18 residual (b)). Since 8a7e053 the boundary is on disk before the new
  pairing's epoch is stored.
- **Companion behaviour: a message whose event was lost** (iPhone; no wire change; host-tested only). A lost
  `sms_event` is not re-sent; the message comes back with a later page, and the iPhone notifies it then, once: a page
  message that is new to the iPhone (not held, not notified from its event: same id and timestamp), in the inbox,
  unread, above its *notice mark* (the highest gateway id its SMS sync of this pairing has delivered or found to be
  history; ids follow insertion order) and not older than the mark's *time floor* (the iPhone's clock at the first
  page of the pairing's first full sync; pulled back to the clock if the clock is later seen behind it, but only when
  the explicit fetch below has just shown no row above the mark, never while the mark may be below history). The first
  page of a first full sync (no mark: fresh pairing, reinstall, after `CURSOR_INVALID`, which forgets the mark) never
  notifies and sets the mark and the floor, stored at once; the rest of that sync is history by the floor, so it stays
  silent across sessions and relaunches while a message that arrives meanwhile is recovered. That first page holds
  the oldest rows of the 90-day window, or none when no SMS is dated inside it (empty, `has_more` false, cursor
  unchanged: Paging above); a gateway built before the window moved into its read (merge 6c3e2c2) applied
  `min_timestamp_ms` after its row limit and took `has_more` from the filtered rows, so its first page could also be
  empty or short with `has_more` false while rows inside the window remained. Either way the mark is left below
  history. Once per authenticated session, first in each round of requests, the iPhone asks for the rows above the
  mark with an explicit fetch (`fetch_ids` [mark + 1, 2^63 - 1], page after page, at most 10 pages per session); when
  a page of it is all older than the floor, it searches for the floor's first row with one-row fetches (`page_size` 1,
  about 2·log2 of the rows above the mark, at most 64 per session, each one that finds history raising the stored
  mark) and pages from there; rows of its pages older than the floor (also of a page asked again or answered late) and
  the one-row answers are not listed, except that its last page (no `has_more`: no row above it) lists its rows inside
  the 90-day window (a new message dated below the floor by clock skew, silent, is listed when it comes); the answers
  to its requests in flight when a `CURSOR_INVALID` forgets the mark are ignored. A `CURSOR_INVALID` does not renew a
  session's 10 pages and 64 one-row fetches. So a relaunched app (empty cursor) gets the gap in its first session when
  it is within 10 pages of the mark (after the search, if the mark was low); a larger gap goes on in later sessions.
  The messages recovered by one sync or fetch are posted at its end (also when the fetch can ask nothing more in the
  session), within a bound per authenticated session: at most 3 get a notice each (the newest of each recovery while
  the session has room) and one summary counts the others (a later recovery of the same session posts it again, same
  identifier, with the session's total). The mark (ids and times, no content) is kept in an app file excluded from
  backups; it is deleted on unpair and at a new pairing. The iPhone's cursors stay in memory with its message store;
  they go on unpair and at a new pairing (a cursor names the gateway's epoch and its last row ids).
- **Companion behaviour: events for SMS received before the session** (iPhone, PRIVACY_DATA_MAP RG18; no wire change;
  this rule needs no gateway change; host-tested only). When a session becomes active the gateway sends, as `sms_event`
  RECEIVED, every SMS its observer has not reported yet, which can include those received while no authorized session
  ran (a long time out of range; on a gateway built before ca2859a also those received before a new pairing, which the
  gateway's boundary above now makes history); it sends them before it answers the iPhone's first request (up to 200
  rows; the rest at its next provider change). That order holds on gateways since 89da8ca; an earlier gateway queued
  them behind the answer to a request the link handled right after the session became active, so they could arrive
  after the opening. Wall clocks are never assumed in sync, so the iPhone sorts a RECEIVED event for
  an unread inbox message by where it arrives as well as by its date. The *session start* is the iPhone's own clock when
  it first sees the session; the session's *opening* lasts until its first answer to a sync or fetch request, at most 15
  seconds; the *date bound* is max(session start − 2 minutes, pairing time), the pairing time being the notice mark's
  time floor, or the session start when there is no mark or its floor is later (the pairing's first session). In the
  opening, an event dated before the bound is backlog, and in the pairing's first session every event of the opening is.
  After the opening, an event dated at or after the bound is notified from its event at once. An event whose arrival and
  date disagree (clock skew of more than 2 minutes, an SMS received during a short link drop, the rest of a large
  backlog) is notified at once, at most 3 per session, and is backlog beyond that; since 4ffb829 one beyond the 3 that is
  dated before the pairing's time floor (which the recovery never passes: a gateway clock behind, near the pairing) is
  counted at once in the session's one summary instead (a count, no sender or text; the recovery's summary, posted again
  with the new count), never notified one by one. A backlog event lists the message but
  does not notify it. The next page of the explicit fetch above the mark or of the cursor sync that brings the message
  treats it as not yet known to the iPhone, so it is notified as the message of a lost event would be (above the mark,
  unread, not older than the floor; within the per-session bound above), and never twice (the mark then covers it). So
  the first session of a new pairing notifies none of the gateway's backlog from its events (with the gateway's clock
  ahead, rows received within that lead before the pairing can still be recovered by the first full sync's later pages,
  within the per-session bound), and a long absence gives at most 3 event notices of the backlog, and 3 recovered
  notices and one summary, per session (PRIVACY_DATA_MAP RG18 lists what is left). The 2 minutes cover the time from
  receipt to the session (a background relaunch, the handshake) and a small skew.
- **Companion behaviour: the 90-day window and older messages** (iPhone, WS-I §8.11–§8.14; no wire change, no
  gateway change; host-tested only). The iPhone sends `min_timestamp_ms` (its clock − 90 days) with each SMS cursor
  request until a page of that sync has brought at least one row since its cursor was last empty (first sync, relaunch,
  `CURSOR_INVALID`); then 0. When no SMS is dated inside the window, each sync therefore costs one empty page and the
  cursor stays where it was (Paging above), instead of paging the older history. Against a gateway built before merge
  6c3e2c2, an empty answer to a windowed request sent after an SMS dated inside that window had been seen by the iPhone
  (a page or an event; the answer to that request itself, by its correlation) means the window was applied after the row
  limit: the iPhone drops the window for that cursor and asks again at once (the sync then pages from the start, as
  before). A relaunched iPhone that has seen no SMS row asks, once its fetch above the notice mark found nothing and an
  SMS cursor page came back (empty), for the row at the mark (`fetch_ids` of that one id, `page_size` 1; when it comes
  back empty, the 50 ids up to the mark, `page_size` 50; once per session until a row is seen): only their dates are
  used, the rows are neither listed nor notified. The window is per pairing. The call log keeps its rule (the window
  only with an empty cursor, which is the recent-calls read above; none after "Load older calls"). "Load older messages"
  is an explicit fetch of one id range just below the oldest gateway id the iPhone holds (`fetch_ids` one range, no
  cursor, `min_timestamp_ms` 0, `page_size` at most 50), one page per tap; with no SMS held, the first range ends at the
  notice mark once the fetch above the mark has found nothing there; at the cursor sync's session cap a tap also lets
  that sync go on, and the tap is offered there whatever is older; a range that comes back empty is followed in the
  same tap by one 8 times wider just below it, at most 5 times, the last down to id 1. The gateway reads a fetched
  range upwards from its first id, so a range wider than the page brings its lowest rows with `has_more`; the iPhone
  asks the rest of that range first at the next tap (also after `CURSOR_INVALID`), and does not list a late answer of
  an earlier range that came with `has_more`. These pages are history: they never notify and never move the cursor,
  the notice mark or its floor; a row above the mark dated at or after the floor is not listed from them (the sync
  above the mark lists it, and notifies it if it is a lost message).
- **Contacts: identity, revision and changes** (D22 switch 3, ADR-0010 B; gateway and iPhone host-tested only, not
  checked on a device). `Contact.id` is the Android aggregate contact's row id: good for paging and `fetch_ids`, but
  Android may give the same person a new row id when it re-aggregates raw contacts (an account sync, a join or split).
  `Contact.stable_id` (field 7, added to minor 1 as an additive field under the pre-release exception of §9: a
  receiver built before it ignores it, a gateway built before it leaves it empty) is the lasting identity: 16 bytes,
  the first half of SHA-256 over `"sc-contact-id-v2"`, a 0 byte, the gateway's salt, the pairing's epoch id (UTF-8), a
  0 byte and the contact's Android `LOOKUP_KEY` (UTF-8). The salt is 32 random bytes the gateway makes for itself, kept
  in its no-backup storage and deleted at Unpair; the epoch id is the gateway's random id of the pairing, also removed
  at Unpair. Neither is key material, and neither leaves the gateway. A new pairing gets new ids (also when a read that
  raced Unpair made a new salt, since the epoch differs), so the stable ids of two pairings cannot be linked by
  themselves. `Contact.id` (the aggregate row id) is the same across pairings; the gain is that `LOOKUP_KEY` never
  leaves the gateway (it cannot be read back from the id). The id survives syncs and re-aggregation as long as Android
  keeps the lookup key, which changes when a person joins or splits contacts or renames a contact stored only on the
  phone (the companion then sees one contact go and one come). It is empty when the gateway could not read a lookup
  key; a receiver then falls back to `id`. Two aggregates can share a lookup key: the gateway then sends the id only
  with the lowest row id of its read and leaves it empty on the others, so no page repeats one (§4). `Contact.revision`
  changes whenever the contact or one of its raw contacts changes: 63 bits of SHA-256 over `"sc-contact-rev-v1"`, a 0
  byte, the same salt and epoch id, a 0 byte and the raw contacts' row ids and `VERSION` values, never 0. It is
  opaque: compared for equality, never ordered, and it carries no edit time; 0 = not known (a gateway built before it).
  `dataset_changed(CONTACTS)`: the gateway watches the contacts provider; after a change it waits until no change came
  for 3 s (at most 30 s after the first change of a burst), then compares a version of the whole address book (a hash
  of every raw contact's contact id, row id and `VERSION`) with the last one it saw for the pairing (kept per pairing,
  removed at Unpair) and sends one `dataset_changed(CONTACTS)` only when it moved. It records the new version only
  once the event was handed to the link, so an event that could not be sent is sent at the next check. It compares
  again when a session becomes active, so an edit made while no session ran is reported then; the pairing's first
  session only records the version. Provider changes that move no version (usage counters, sync state) send nothing. A contacts read the
  gateway is refused (permission revoked, provider failing) is answered with `ErrorReport{PERMISSION_REVOKED}` to the
  `sync_request` or `reconcile_request`, never with an empty page or a `reconcile_result` that removes everything.
  The pages of one fetch series come from one read of the address book while its version stays the same (at most
  60 s; dropped after a last page, at the session's end and at Unpair).
- **Companion behaviour: the contacts list for the Contacts app** (iPhone, D22 switch 3; no further wire change;
  host-tested only). With switch 3 on, the iPhone re-reads every contact with an explicit fetch (`fetch_ids`
  [1, 2^63 - 1], then [last id + 1, 2^63 - 1] page after page until a page has no `has_more`) when the switch is turned
  on, on `dataset_changed(CONTACTS)`, on pull to refresh, and at a session's start when it has no complete read or the
  last one is older than 7 days. Only a complete read changes the stored list: an `ErrorReport`, the end of the
  session or a new request before the read ended drops it, and a complete read with no contact keeps the list (an
  Android phone whose contacts permission was revoked, or an old gateway, must not empty it). Items are keyed by
  `stable_id` (else by `id`), under a random scope token minted with the list, so ids never cross pairings. The iPhone
  does not use `reconcile_request` for contacts: it cannot see edits, and an aggregate id that moved would read as a
  deletion. It starts the first page only after the session's authorization is complete (this session's
  `device_status` came), waits at most 15 s for each page (then the read ends as interrupted and is wanted again), and
  also re-reads after a gap in `event_seq` (a `dataset_changed` may have been lost).

### 5.4 SMS (spec §17)
- `sms_send`: an explicitly selected SIM (`sim_ref`), a destination, the body, and whether a delivery report
  is wanted. The gateway checks role, permission, SIM, consent and freshness at execution time.
- `sms_modify` (MARK_READ, DELETE) needs the default SMS role on the gateway; without it the answer is
  `REFUSED` + `ROLE_REQUIRED` (recovery `REQUEST_ROLE`). It is never done through other means.
- MMS and RCS are not represented (deferred, spec §17).

### 5.5 Calls (spec §16)
- `call_state` is the gateway's observed, authoritative state; `revision` increases per `call_ref`; stale
  revisions are dropped. After ENDED the companion drops further events for that `call_ref`. A `call_ref` is
  never reused, so a late command cannot reach a later call.
- `call_command` refers to a `call_ref`, never a number. `expected_revision` lets the gateway refuse
  (`TARGET_NOT_FOUND`) a command for a call that has ended. The gateway executes only actions listed in the
  call's current `supported_actions`. DTMF digits are never logged on either side.
- `call_dial`: the gateway refuses emergency numbers with `EMERGENCY_NUMBER_REFUSED` (it checks with the
  platform's emergency-number API, not a fixed list) and never redials automatically.
- `missed_call` is sent when an incoming call ends unanswered (also reflected in the call log).
- Mute and audio routing belong to the media work (WP-C03) and are not in 1.1.

### 5.6 USSD
`ussd_request` → `operation_update` (ACCEPTED, SUBMITTED, REFUSED with `BUSY` while another USSD runs) →
`ussd_response` (the network's text) → `ussd_session_ended` (reason). Only the system API
(`TelephonyManager.sendUssdRequest`) is used: one request, one response. Interactive menus, screen reading and
dialing the code as a call are excluded (D18, 2tell's fallback is not taken). A code is never sent twice
automatically (it may buy a package).

### 5.7 L2CAP offer (spec §10 "BLE L2CAP CoC")
1. The gateway opens an LE CoC listener and sends `l2cap_offer{offer_id (16 random bytes), psm, purpose,
   valid_for_ms}` inside the authenticated session. An offer is single use and belongs to this session only:
   it dies with the session, at `valid_for_ms`, or on `l2cap_release`.
2. The companion connects to the PSM and sends `l2cap_bind{offer_id, purpose}` as the first authenticated
   record that concerns the new channel. Admission allows `l2cap_bind` on control, bulk and media so the
   coordinator can carry it either on the control channel or as the first record on the new channel.
3. The gateway accepts the channel only if `offer_id` names an open offer of this session with the same
   purpose, not yet used; otherwise it closes the channel and sends `l2cap_release{BIND_REFUSED}`. Bytes on
   the channel before the bind are untrusted and bounded.
4. Either side ends it with `l2cap_release`. The PSM is never taken from discovery data or outside the
   session. Stream semantics, partial reads, EOF and reconnect are the transport's (coordinator).

## 6. Operation intent (ENVELOPE.md §9)

The intent fields compared, as parsed values, when an operation id is seen again (`OperationIntent` in
Kotlin and Swift):

| Command | Intent fields |
|---|---|
| `sms_send` | `sim_ref`, `destination`, `body`, `request_delivery_report` |
| `sms_modify` | `action`, the **set** of `ids` |
| `call_command` | `call_ref`, `action`, `dtmf_digits` |
| `call_dial` | `sim_ref`, `number` |
| `ussd_request` | `sim_ref`, `code` |

The journal keeps only what spec §18 allows for tombstones (operation id, kind, outcome); a hash of
serialized protobuf bytes is never the identity.

## 7. Error codes (spec §12)

`ErrorReport` (EV1 1.0) and `operation_update.error_code` use `ErrorCode`. Added in minor 1:

| Code | Meaning | Typical recovery |
|---|---|---|
| `OPERATION_CONFLICT` (13) | operation id reused with another intent; not executed | NONE |
| `TARGET_NOT_FOUND` (14) | call ended, message gone, offer unknown | NONE |
| `CURSOR_INVALID` (15) | cursor unknown or expired: restart and reconcile | RETRY_LATER |
| `BUSY` (16) | one at a time (USSD) | RETRY_LATER |
| `CARRIER_REJECTED` (17) | the network refused | NONE |
| `NO_SERVICE` (18) | no cellular service on that SIM | SELECT_SIM / RETRY_LATER |
| `EMERGENCY_NUMBER_REFUSED` (19) | never through the remote executor | USE_ANDROID_PHONE |
| `INVALID_TARGET` (20) | number or code the platform rejects | NONE |
| `CONSENT_REQUIRED` (21) | a separately consented capability (USSD) without the user's consent on the gateway | NONE |

`PEER_UNPAIRED` (4, EV1 1.0) answers, in an `ErrorReport`, a command whose operation id the gateway knows from
an earlier pairing (another authorization epoch): it neither runs nor replays (WS-C, `docs/workstreams/WS-C.md`).
An `ErrorReport` (not an `operation_update`) also answers `OPERATION_CONFLICT` and a journal that cannot be
written (`STORE_UNAVAILABLE`), so the recorded state of the original operation is never overwritten.

Existing codes keep their meaning (`ROLE_REQUIRED`, `PERMISSION_REVOKED`, `SIM_UNAVAILABLE`,
`UNSUPPORTED_CAPABILITY`, `COMMAND_EXPIRED`, `OUTCOME_UNKNOWN`, `RATE_LIMITED`, …). Errors carry no free
text: `safe_user_message_key` is a localization key (`[a-z0-9_.]`), `diagnostic_id` is opaque
(`[A-Za-z0-9_-]`); raw platform exceptions, numbers and message text never appear in an error.

## 10a. Synthetic test event (debug builds only; ADR-0009 decision 8)

`synthetic_event` (field 32, in the diagnostics range 30-39 next to Ping/Pong) is a test event for the background and
lock-screen device runs of ADR-0009. It is **not** an application message:

- Only **debug** builds send or act on it. The gateway sends it from an adb-triggered debug action
  (`--ei sc_synthetic_event N`, refused in release builds; once per `am start`, never again when the gateway's activity
  is recreated or relaunched from Recents) over the authenticated session, one at a time, each with
  `LinkDriver.sendAcknowledged` (the event, then a probe Ping whose Pong must come within `link.liveness.probe_reply_ms`,
  LINK.md 5.1), and logs `SYNTH queued seq=… t=…` (the link took the record), then `SYNTH acked seq=… after_ms=…`,
  `SYNTH not acknowledged seq=…: no Pong by the probe deadline (after_ms=…)` or `SYNTH not acknowledged seq=…: session
  ended before the Pong` (before device run 20261205-125741 it logged `SYNTH sent` at the queued point). `after_ms` is
  the time since that event was queued: when the oldest waiting probe's deadline passes, every probe still waiting is
  missed with it, so in a series a later event's line can show less than `probe_reply_ms` (the first form of this line,
  `no Pong within 10000 ms`, claimed the full window for each). A Pong shows only that the iPhone's link received the
  record. A debug iPhone build logs `SYNTH recv seq=… state=… authenticated=… app=…` and posts a local notification
  "Test event N"; a release build ignores the body.
- `seq` (>= 1) numbers the events of one debug action; `sent_session_ms` repeats the gateway's session clock at sending.
  It carries no user data, never stands for an SMS or a call, and its result is never reported as one: the capability
  rows for locked or suspended delivery move only for the synthetic event (ADR-0009 Consequences).
- **Timed series (BAT-1 battery run, owner decision D26; debug gateway builds only):** a debug gateway can also be armed
  once over adb with `--es sc_synthetic_series "settle=<s>;gaps=<s>,…"` (stopped with `--ez sc_synthetic_series_stop
  true`; both act once per launch, like every launch extra). Each event is then fired by its own exact allow-while-idle
  alarm and sent as one `synthetic_event` like any other, with `seq = 1000·id + k`: `id` (1…99, then 1 again) numbers
  the series on that install, `k` (1…24) the event in it, so the third event of series 2 is `seq` 2003. Events of
  `sc_synthetic_event N` stay 1…N. The wire format, the probe, the `SYNTH` send lines and the iPhone's handling are
  the same; the series adds no field. A refused series event (no authenticated READY session, or no LK1 session in the
  process the alarm started) is logged `SYNTH not sent seq=N: …` and never re-sent. Events are matched by
  (`seq`, `sent_session_ms`), never by `seq` alone.
- A debug iPhone build's notification id is `sc-synthetic-<seq>-<sent_session_ms>-<uptime ns>`
  (`SyntheticNotificationId`), so delivered notifications match events by (`seq`, `sent_session_ms`) without a clock.
- Admission and validation are the catalogue's (§2, §4): G→C, control, `protocol_minor >= 1`. The validators accept it
  in every build, so a release receiver drops it at the application, not as a protocol error.

## 8. Privacy (spec §23)

- Message bodies, numbers, names and USSD texts exist only inside the authenticated session and the
  apps' protected stores. They are never logged, never put in an `ErrorReport`, a `diagnostic_id`, a
  capability key or a support bundle. Validators report only the rule's `field` name, never the value.
- A withheld caller's number is never carried (`presentation != ALLOWED` → empty number).
- DTMF digits and USSD codes are not logged.
- Opaque refs and gateway ids are local to one pairing and carry no device or subscriber identifier.
- No contact photos, e-mail addresses or account data in 1.1 (not needed; smaller exposure).
- `Contact.stable_id` is a hash of Android's lookup key keyed with the gateway's salt and the pairing's epoch id,
  never the key itself; both stay on the gateway and go at Unpair, so the id names a contact only inside one pairing.
  `Contact.revision` is keyed the same way. `Contact.id` (the aggregate row id) is the same across pairings; the gain
  is that `LOOKUP_KEY` never leaves the gateway.
- Vectors and tests use synthetic data only: numbers in the fictional +1 555-01xx range, made-up texts.

## 9. Change rules

As ENVELOPE.md §11, plus: a new catalogue body or field is a minor change (update `envelope.proto`,
`constants.json` `catalogue`, this file, `catalogue_reference.py`, `gen_catalogue_vectors.py`, both validators
and regenerate with `scripts/generate-vectors.sh` and `scripts/generate-swift-proto.sh`). A new value of a
binding enum is a minor change whose senders must check the negotiated minor. Deleted fields go to
`reserved`.

**Pre-release exception.** Until the first public release, additive optional fields that a peer can ignore stay in
minor 1: they are added to minor 1 itself instead of opening minor 2, because no released build exists whose minor 1
lacks them. The field must be optional and additive (an older receiver ignores it, an older sender leaves it empty or
absent, and the meaning of the empty value is defined), and the validators must accept a message without it. Cases so
far:

- `synthetic_event` (envelope field 32, commit 8ea5db7, §10a): a debug-builds-only body added to minor 1.
- `Contact.stable_id` (field 7, D22 switch 3, §5.3): empty = not known (a gateway built before it). (`Contact.revision`,
  field 6, was already in minor 1; D22 only gave it a value.)

The exception ends at the first public release: from then on every new field or body opens a new minor as above.
NEGOTIATION.md §2 points here.
