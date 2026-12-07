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

## 7. MF1 — media frames on the `media` channel (WS-A, PROPOSED)

Status: IMPLEMENTED on host (Python reference `gen_media_vectors.py`, Kotlin `core/media/MediaFrame.kt`, Swift
`SimCompanionMedia/MediaFrame.swift`) and AUTOMATED_TEST_VERIFIED only where a test record says so. Nothing of it
has run on a phone; **no host result here is evidence for G2-MEDIA** (spec §19: synthetic tones, loopback and
simulators never are). Constants: `constants.json` → `media`.

### 7.1 Layering

One MF1 frame is one record on the channel whose purpose is `MEDIA` (`l2cap.purposes.media`; LF1 channel `media`
when carried over GATT units, LS1 on an L2CAP channel). The record is already inside the authenticated session
(ADR-0005, ADR-0008): MF1 adds **no** cryptography, no authentication and no replay protection of its own, and its
fields are trusted only as far as the bounds below. A media frame never triggers a telephony, SMS, storage or
licence operation; an invalid frame is counted and dropped, it never ends the channel or the control session.

### 7.2 Wire format

All multi-byte integers are unsigned, big-endian.

| Offset | Size | Field            | Rule |
|-------:|-----:|------------------|------|
| 0      | 1    | `version`        | `media.version` (1) |
| 1      | 1    | `codec`          | `media.codecs`: `1` Opus; 0 and every other value unknown |
| 2      | 1    | `flags`          | `0x01` DISCONTINUITY (first frame of a new or restarted stream); `0xFE` reserved, must be 0 |
| 3      | 1    | `stream`         | `media.streams`: `1` downlink (gateway → companion, the far end's voice), `2` uplink (companion → gateway) |
| 4      | 2    | `sequence`       | +1 per frame of the stream, starts anywhere, wraps mod 65 536 |
| 6      | 4    | `timestamp`      | capture time of the first sample in `media.timestamp_hz` (48 000) ticks; +960 per 20 ms frame; wraps mod 2³² |
| 10     | 2    | `payload_length` | `1..media.max_payload_bytes` (1 275, the longest single Opus frame) |
| 12     | n    | `payload`        | exactly `payload_length` bytes: one Opus packet (RFC 6716), opaque to MF1 |

Header 12 bytes (`media.header_bytes`); the longest frame is 1 287 bytes, well inside `limits.max_record_bytes`.

**Encoder.** Refuses, in this order and producing nothing: `UNKNOWN_CODEC`, `RESERVED_FLAGS`, `BAD_STREAM`,
`EMPTY_PAYLOAD`, `PAYLOAD_TOO_LONG`. A sequence outside `0..65535` or a timestamp outside `0..2³²−1` is a
programming error (argument check), not a wire error.

### 7.3 Decoder (strict, fail-closed per frame)

`decode(record, expected_stream)` checks in this order; the first failing check is the error
(`media.frame_errors`):

1. `TOO_SHORT` — fewer than 12 bytes.
2. `BAD_VERSION` — `version != 1`.
3. `UNKNOWN_CODEC` — `codec` not in `media.codecs`.
4. `RESERVED_FLAGS` — any bit of `0xFE` set.
5. `BAD_STREAM` — `stream` not in `media.streams`.
6. `WRONG_STREAM` — `expected_stream` given and different (a gateway accepts only uplink, a companion only
   downlink).
7. `EMPTY_PAYLOAD` — `payload_length == 0`.
8. `PAYLOAD_TOO_LONG` — `payload_length > 1275`; checked from the header, before the body is looked at.
9. `LENGTH_MISMATCH` — the record holds more or fewer than `12 + payload_length` bytes.

The decoder allocates at most the payload it returns (≤ 1 275 bytes). Errors are counted per code; they never
end the channel.

### 7.4 Opus profile (PROPOSED defaults, `media.opus`)

16 kHz mono, 20 ms frames (320 samples, 960 timestamp ticks), `OPUS_APPLICATION_VOIP`, voice signal hint,
32 kbit/s constrained VBR, complexity 5, in-band FEC on with 10 % expected loss, no DTX (a playout buffer would read
DTX gaps as loss). The decoder accepts up to 120 ms (`max_decoded_samples` 1 920) per packet. iPhone: vendored
libopus 1.5.2 (`apps/ios/Sources/COpus`). Gateway: Concentus 1.0.2 (a Java port of libopus) for the JVM pump, and a
MediaCodec Opus adapter in the app (compiled, not run). Implementations are compared by a correlation score on
synthetic signals, never by bytes (encoders are free to differ).

### 7.5 Jitter buffer (`media.jitter`, both languages, scenario vectors)

The receiver keeps decoded-ready frames in a buffer driven by two calls, both with the injected monotonic clock
(`now`, ms): `push(frame, now)` on each valid MF1 frame of the expected stream, and `pull(now)` once per 20 ms
playout tick (the audio device's consumption clock drives the ticks). All counts below are frames.

State: `target` (starts at `initial_target_frames` 3, kept in `min_target_frames..max_target_frames` 2..10), the
buffer (at most `capacity_frames` 50 = 1 s), `started`, `next` (the extended sequence to play next, unset until the
first start), `highest` (highest extended sequence seen).

**Extended sequence.** The first frame's sequence is used as is; later ones are unwrapped to the value nearest to
`highest` (a 16-bit difference of 0x8000 or more counts as negative).

**push** (result in `media.push_results`):

1. A frame with DISCONTINUITY when anything was seen before: forget the buffer, `started`, `next`, `highest`, the
   depth runs and the arrival estimate (the target stays); result `RESET`.
2. Extended sequence `< next` → `LATE`: counted, `target += 1` (capped), the clean-pull run restarts, the frame is
   dropped.
3. Already buffered → `DUPLICATE`, dropped (does not update the arrival estimate).
4. `≥ next + capacity_frames` (a jump without the flag) → forget as in 1, result `RESET`, then stored.
5. Store; if the buffer now holds more than `capacity_frames`, drop the lowest (`overflow`). Result `ACCEPTED`
   unless 1 or 4 said `RESET`.

The arrival estimate is RFC 3550's interarrival jitter in timestamp ticks × 16 (`jitter_q4`):
`D = |(now − now_prev) × 48 − (ts − ts_prev)|` (timestamp difference as a signed 32-bit value),
`jitter_q4 += D − ((jitter_q4 + 8) >> 4)`; it is for logs only and never changes playout.

**pull** (action in `media.pull_actions`):

1. Not started: if the buffer holds `≥ target` frames, start with `next` = the lowest buffered; else `BUFFERING`
   (silence).
2. Depth control (clock drift, bursts): a depth `> target + drift_slack_frames` for `drift_window_pulls` (50)
   pulls in a row drops the head frame (`drift_drops`, `next += 1`); a depth `< target` for 50 pulls in a row,
   with no concealment running, answers `STRETCH` (one concealed frame, `next` unchanged).
3. If neither `next` nor `next + 1` is buffered and `max_conceal_frames` (5) frames were already concealed in a
   row: with an empty buffer this is an **underrun**: `next` goes back by the concealed run (a paused sender's
   frames may still come), `started = false`, `target += 1`, answer `BUFFERING`; else skip ahead to the lowest
   buffered (`skipped`, counted as `lost`).
4. `next` buffered → `PLAY` it. After `shrink_after_pulls` (500) clean plays in a row, `target -= 1` (not below
   the minimum).
5. Else `next + 1` buffered → `FEC`: the decoder rebuilds `next` from the in-band FEC of `next + 1` (which stays
   buffered). Else `PLC`: the decoder's loss concealment. Both advance `next` and count as `lost`.

Logs carry only these counts, sequence numbers, loss and late percentages, depth and target; never samples or
payload bytes.

### 7.6 Vectors

`packages/test-vectors/media/media-v1.json` (generator `gen_media_vectors.py`): `encode` cases (record bytes or
the refusal), `decode` cases (frame fields or the error) and `jitter` scenarios: `steps` of
`{"op":"push","seq","ts","flags","at","expect":result}` and `{"op":"pull","at","expect":{"action","seq","tag"}}`
(`tag` names the frame played or used for FEC, `s<seq>`), and the `final` counters. Kotlin
(`apps/android/core`) and Swift (`SimCompanionMedia`) replay every case. Regenerate with
`scripts/generate-vectors.sh`; never edit by hand.

### 7.7 Sending (`media.send`, both phones, PROPOSED)

Media is real time: a frame that cannot leave soon is worth less than the next one (spec §19: drop stale media
rather than accumulate it). Each sender keeps a small queue in front of the channel (`MediaSendQueue` in Kotlin
`core/media` and Swift `SimCompanionMedia`); the audio thread offers records to it, and the channel's context (the
gateway's link Handler, the iPhone's main queue) drains it in order. The thresholds are not measured on our link.

1. **Drop before sealing, never after.** A record leaves the queue only to be sealed and written at once. A sealed
   record that is dropped would break the channel's Noise nonce sequence, so the channel's own queue never drops.
2. **Age.** When the channel's context reaches a record that is older than `max_age_ms` (60), it is dropped
   (`dropped_late`). A record exactly `max_age_ms` old is still sent.
3. **Backlog.** The channel reports its send backlog: frames queued in the transport plus the frame being written
   (`ChannelStream.pendingSends`, `L2capChannel.sendBacklog`; 0 for a channel that is not bound). While it is at
   least `max_backlog_frames` (4) the head record waits (`waits`), until the backlog falls or the record ages out.
   The queue is drained when the audio side offers a record (every 20 ms while the call's audio runs), not on the
   transport's can-send signal: a waiting record leaves at the first drain after the backlog has fallen, at most one
   frame time later, or is dropped there by rule 2. Bytes already handed to the platform's Bluetooth stack are not
   visible in the backlog.
4. **Bound.** At most `max_queued_frames` (5) records wait; offering one more drops the oldest
   (`dropped_overflow`). With rules 3 and 4, media never reaches the transport's own bound (8 frames, after which
   the stream refuses and the channel closes).
5. **DISCONTINUITY carry.** A dropped record that carried DISCONTINUITY passes the flag to the next record sent:
   the MF1 `flags` byte (offset 2) of that record gets `0x01` ORed in before it is sealed (`carried_discontinuity`).
   Without this, a restarted sender whose flagged first frame was dropped (for example a new pipeline at sequence 0
   after CallKit reactivates the iPhone's audio session) is read by the receiver as a backward jump: every frame is
   then LATE and raises the target, until the sequence passes the old value.
6. **Gaps.** The sender's sequence and timestamp have already advanced for a dropped record, so the receiver
   conceals the gap with FEC or PLC (7.5); nothing is resent.
7. **Counts.** `sent`, `dropped_late`, `dropped_overflow`, `waits`, `carried_discontinuity` and the largest backlog
   seen go to the logs; never payload bytes. After `close()` nothing more is sent.
