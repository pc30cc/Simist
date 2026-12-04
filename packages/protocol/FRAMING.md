# Link Framing v1 (LF1) — fragmented-unit transport

Status: IMPLEMENTED (Kotlin, Swift, Python reference) + AUTOMATED_TEST_VERIFIED on host
only where `docs/TEST_RESULTS.md` says so. Not DEVICE_VERIFIED. Owner: protocol.
Constants: `packages/protocol/constants.json` (single source of truth).

## 1. Purpose and layering

```
+--------------------------------------------------------------+
| Envelope (protobuf, proto/simcompanion/v1/envelope.proto)    |  typed payload, parsed ONLY
|                                                              |  after authentication
+--------------------------------------------------------------+
| Secure record layer  (NOT SELECTED — WP-B02, ADR pending)    |  authenticates/encrypts one
|                                                              |  record; owns nonces/counters
+--------------------------------------------------------------+
| LF1 link framing (this document)                             |  splits one opaque record into
|                                                              |  bounded "link units"
+--------------------------------------------------------------+
| Transport: BLE GATT write / notification (one ATT value =    |
| one link unit). Stream transports use LS1 (section 5).       |
+--------------------------------------------------------------+
```

LF1 carries **opaque records**. Every byte LF1 reads is untrusted: LF1 metadata may only
affect a small bounded reassembly allocation. It must never trigger a telephony, SMS,
filesystem, or license operation (master spec §12). Authentication, replay protection and
session binding belong to the secure record layer above; LF1's sequence checks only detect
loss early.

A "link session" begins when a transport connection is established and ends when it is
torn down. All LF1 state (expected sequence numbers, partial records) is per link session
and is discarded on teardown. A previous session's state must never be reused.

## 2. Unit format

All multi-byte integers are unsigned, big-endian (network byte order).

| Offset | Size | Field              | Notes |
|-------:|-----:|--------------------|-------|
| 0      | 1    | `version_flags`    | high nibble = LF version (`1`); low nibble = flags |
| 1      | 1    | `channel`          | `1` control, `2` bulk, `3` media (reserved in v1 core) |
| 2      | 2    | `record_seq`       | per-channel record counter, starts at 0 each link session, wraps mod 65536 |
| 4      | 2    | `fragment_index`   | 0 for the FIRST unit, +1 for each following unit |
| 6      | 4    | `record_length`    | **FIRST units only**: total record length in bytes |
| 6 / 10 | n≥1  | `data`             | fragment bytes |

Flags (low nibble of byte 0): `0x1` FIRST, `0x2` LAST, `0xC` reserved (must be 0).
A single-unit record has FIRST|LAST and `record_length == len(data)`.

Header sizes: FIRST = 10 bytes, continuation = 6 bytes. A sender's maximum unit size
must be at least 11 bytes (`min_unit_bytes`). The actual unit size comes from the
transport's current payload limit (e.g. negotiated ATT MTU − 3 for notifications); LF1
never assumes a fixed MTU.

## 3. Sender rules

1. `1 <= record_length <= max_record_bytes` (66 560 = 64 KiB payload + 1 KiB overhead budget).
2. Fill each unit as fully as `max_unit_size` permits; every unit carries ≥ 1 data byte.
3. `fragment_index` must not exceed 65 535; a record that would need more units is rejected
   by the sender (raise unit size or reject the record).
4. `record_seq` for a channel increments by one per record, wrapping 65535 → 0.
5. Units of different channels may interleave (control can pre-empt bulk); units of one
   channel are never interleaved between two records.

## 4. Receiver rules (fail-closed)

The receiver keeps, per channel: `expected_seq` (initially 0) and at most one in-progress
record. Processing a unit applies the checks below **in order**; the first failing check
produces the listed error code.

| # | Check | Error |
|---|-------|-------|
| 0 | Receiver already failed | `FAILED` |
| 1 | unit length < 6 | `TRUNCATED_HEADER` |
| 2 | version nibble ≠ 1 | `UNSUPPORTED_VERSION` |
| 3 | reserved flag bits set | `RESERVED_FLAGS` |
| 4 | channel ∉ {1,2,3} | `UNKNOWN_CHANNEL` |
| 5 | FIRST: unit length < 10 | `TRUNCATED_HEADER` |
| 6 | FIRST: `fragment_index ≠ 0` | `BAD_FRAGMENT_INDEX` |
| 7 | FIRST: channel already has an in-progress record | `INTERLEAVED_FIRST` |
| 8 | FIRST: `record_seq ≠ expected_seq[channel]` | `UNEXPECTED_RECORD_SEQ` |
| 9 | FIRST: `record_length == 0` | `EMPTY_RECORD` |
| 10 | FIRST: `record_length > max_record_bytes` | `RECORD_TOO_LARGE` |
| 11 | FIRST: data length == 0 | `EMPTY_FRAGMENT` |
| 12 | FIRST: data length > `record_length` | `LENGTH_OVERFLOW` |
| 13 | FIRST & not LAST: in-progress count ≥ `max_concurrent_incomplete` | `TOO_MANY_INCOMPLETE` |
| 14 | FIRST & not LAST: reserved bytes + `record_length` > `max_reassembly_bytes` | `REASSEMBLY_BUDGET` |
| 15 | continuation: no in-progress record on channel | `ORPHAN_CONTINUATION` |
| 16 | continuation: `record_seq` ≠ in-progress seq | `UNEXPECTED_RECORD_SEQ` |
| 17 | continuation: `fragment_index ≠ previous + 1` | `BAD_FRAGMENT_INDEX` |
| 18 | continuation: data length == 0 | `EMPTY_FRAGMENT` |
| 19 | received + data length > `record_length` | `LENGTH_OVERFLOW` |
| 20 | after append: LAST set but received ≠ `record_length`, or LAST not set but received == `record_length` | `LENGTH_MISMATCH` |

On success with LAST set, the receiver emits `(channel, record_seq, record bytes)`,
releases the channel's reservation and increments `expected_seq[channel]` (mod 65536).

**On any error** the receiver discards all partial records, releases all reservations and
enters the FAILED state; every later unit returns `FAILED` until the owner discards the
receiver. The connection owner must treat a framing error as fatal for the link session
and establish a fresh authenticated session (secure ordered record layers cannot skip a
lost record). No error path allocates more than the configured budgets.

Budget accounting reserves the *declared* `record_length` of each in-progress
multi-unit record. Single-unit records are emitted immediately and are bounded by
`max_record_bytes`.

## 5. LS1 — stream framing for L2CAP CoC channels (ADR-0008, PROPOSED)

Status: IMPLEMENTED on host (Python reference, Kotlin `StreamFraming`, Swift `StreamFraming`) and
AUTOMATED_TEST_VERIFIED only where a test record says so; not DEVICE_VERIFIED. Constants: `constants.json` → `l2cap`.

An L2CAP CoC channel (and any later byte-stream transport) is a reliable, ordered byte stream with no
message boundaries. LS1 restores record boundaries. LF1 is **not** used on a channel: one channel carries
one purpose (LINK.md 5.3), so nothing interleaves and no channel byte or sequence number is needed.

### 5.1 Wire format

```
record frame = length (u32, big-endian, 4 bytes) || record (length bytes)
```

- `1 <= length <= limit`. A length of 0 is an error (`ZERO_LENGTH`), never an empty record or a keepalive.
- `limit` is `l2cap.max_channel_handshake_record_bytes` (256) **until the channel handshake has finished**,
  then `limits.max_record_bytes` (66 560). A length above the current limit is an error (`TOO_LONG`).
- Frames follow each other with no padding and no trailer.

### 5.2 Encoder

`encode(record, limit)` returns `u32_be(len(record)) || record`; it refuses an empty record (`ZERO_LENGTH`) and
a record longer than `limit` (`TOO_LONG`); nothing is written then. The sender writes frames through a bounded
queue and resumes after a partial write at the first unwritten byte (the platform adapters, LINK.md 6).

### 5.3 Decoder (incremental, fail-closed)

The decoder is fed the chunks the platform reads, in order, of any size including 0 and 1, and is told when
the stream ended. It delivers each complete record in order, synchronously.

1. **Partial reads accumulate.** A header split over chunks is kept (at most 3 bytes); a record body split
   over chunks is appended. A chunk may hold the end of one record, any number of whole records and the start
   of the next.
2. **The limit is read when a header completes.** The receiver switches the limit (`handshakeFinished()`) while
   it handles the record that finished its handshake, before the decoder parses the next header, even inside
   the same chunk. A record already accepted keeps the limit it was accepted under.
3. **No allocation beyond the allowed length.** The decoder checks the length against `1..limit` as soon as the
   four header bytes are known and only then reserves the body, of exactly `length` bytes. A forged length
   (e.g. `0xFFFFFFFF`) is refused before any allocation; at most `4 + limit` bytes are ever buffered.
4. **End of stream.** At a frame boundary the end is clean (`end`). Inside a header it is `TRUNCATED_HEADER`;
   after a complete header (also with 0 body bytes) it is `TRUNCATED_RECORD`. The partial record is dropped.
5. **Fail closed.** The first error ends the decoder: records delivered before it stay delivered, the partial
   record is dropped, and every later chunk or end signal answers `FAILED`. Bytes or an end signal after a
   clean end answer `AFTER_END` (trailing bytes after close are never delivered). Any error ends the channel
   (LINK.md 5.3); it never ends the GATT control session.

Errors (`l2cap.stream_errors`): `ZERO_LENGTH`, `TOO_LONG`, `TRUNCATED_HEADER`, `TRUNCATED_RECORD`, `AFTER_END`,
`FAILED`.

### 5.4 Vectors

`packages/test-vectors/framing/stream-framing-v1.json` (generator `gen_stream_framing_vectors.py`). A decode case
gives `handshake_records` (the limit switches after that many records were delivered; `null`: never; `0`:
switched from the start), `steps` (byte strings, or `"end"`) and the flattened `events`: `{"record": bytes}`,
`{"end": true}`, `{"error": code}`. The same file carries the channel prologue and the offer scenarios of
LINK.md 5.3.

## 6. Test vectors

`packages/test-vectors/framing/link-framing-v1.json` is produced by the independent Python
reference implementation `packages/test-vectors/generator/gen_link_framing_vectors.py`.
Kotlin (`apps/android/protocol`) and Swift (`apps/ios/Sources/SimCompanionProtocol`) tests
must reproduce every `encode` case byte-for-byte and every `decode` case event-for-event.
Regenerate with `scripts/generate-vectors.sh`; never edit the JSON by hand.

Vector case format:

```json
{"type":"encode","id":"...","channel":1,"record_seq":0,"max_unit_size":20,
 "record_hex":"...","units_hex":["...", "..."]}
{"type":"decode","id":"...","limits":{...},"units_hex":["..."],
 "events":[{"record":{"channel":1,"record_seq":0,"hex":"..."}},{"error":"LENGTH_MISMATCH"}]}
```

A decode case produces exactly one event per input unit: `record`, `pending`, or `error`.
