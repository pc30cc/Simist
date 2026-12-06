#!/usr/bin/env python3
"""Independent reference implementation of MF1 media frames and of the media jitter buffer
(packages/protocol/FRAMING.md section 7; WS-A, PROPOSED), and generator of the cross-language vectors.

Deterministic: payload bytes are fixed synthetic patterns (never audio, keys or real identifiers); the
jitter scenarios are built from fixed formulas, no random source. Run via scripts/generate-vectors.sh;
output is committed and must not be hand-edited. `--check` verifies the committed file is up to date.

`--trace-check` (audio r2 U6, a decision gate, PROPOSED): the reference QuietDetector and the playout rules "r2" are
prototyped here only (media-v1.json is still generated with r1, nothing in Kotlin or Swift changes) and compared with
r1 on deterministic synthetic arrival traces modelled on another project's device numbers. Synthetic energies only;
never call audio, never evidence for G2-MEDIA. It prints the r1/r2 table and the gate decision (PASS or FAIL with every
failed bound). It exits 1 when the detector self-check or the r2 invariant (no frame without the QUIET hint is drained
outside a forced drop) fails, or when its output differs from the pinned output in media/trace-check-r1-r2.txt
(review round 1: any change of a number, of the verdict or of the failed bounds), and 0 otherwise: a FAIL verdict is
recorded, not a test failure. `--trace-check --require-pass` also exits 1 when a bound fails (the condition for
starting U7). The generator writes the pinned file next to media-v1.json, and `--check` compares both.
"""
from __future__ import annotations

import json
import math
import struct
import sys
from collections import OrderedDict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
M = CONSTANTS["media"]
J = M["jitter"]
OPUS = M["opus"]

VERSION = M["version"]
HEADER = M["header_bytes"]
MIN_PAYLOAD = M["min_payload_bytes"]
MAX_PAYLOAD = M["max_payload_bytes"]
CODECS = set(M["codecs"].values())
STREAMS = set(M["streams"].values())
DOWNLINK = M["streams"]["downlink"]
UPLINK = M["streams"]["uplink"]
OPUS_ID = M["codecs"]["opus"]
FLAG_DISC = M["flag_discontinuity"]
RESERVED = M["reserved_flag_mask"]
TICKS = OPUS["timestamp_ticks_per_frame"]
TICKS_PER_MS = M["timestamp_hz"] // 1000
FRAME_MS = OPUS["frame_ms"]
FRAME_SAMPLES = OPUS["frame_samples"]

DEST = ROOT / "packages/test-vectors/media/media-v1.json"
TRACE_DEST = ROOT / "packages/test-vectors/media/trace-check-r1-r2.txt"

assert HEADER == 12 and M["byte_order"] == "big"
assert FLAG_DISC & RESERVED == 0 and FLAG_DISC | RESERVED == 0xFF
assert TICKS == M["timestamp_hz"] * FRAME_MS // 1000
assert OPUS["frame_samples"] == OPUS["sample_rate_hz"] * FRAME_MS // 1000
# FRAMING.md 7.7: the send queue's bounds (no vectors of their own; Kotlin and Swift test MediaSendQueue directly).
SEND = M["send"]
assert 1 <= SEND["max_backlog_frames"] <= SEND["max_queued_frames"] and SEND["max_age_ms"] >= FRAME_MS


# ---------------------------------------------------------------- MF1

class FrameError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def encode(codec: int, flags: int, stream: int, seq: int, ts: int, payload: bytes) -> bytes:
    """FRAMING.md 7.2: refusals in this order; nothing is produced on a refusal."""
    if codec not in CODECS:
        raise FrameError("UNKNOWN_CODEC")
    if flags & RESERVED:
        raise FrameError("RESERVED_FLAGS")
    if stream not in STREAMS:
        raise FrameError("BAD_STREAM")
    if len(payload) < MIN_PAYLOAD:
        raise FrameError("EMPTY_PAYLOAD")
    if len(payload) > MAX_PAYLOAD:
        raise FrameError("PAYLOAD_TOO_LONG")
    assert 0 <= seq <= 0xFFFF and 0 <= ts <= 0xFFFFFFFF
    return struct.pack(">BBBBHIH", VERSION, codec, flags, stream, seq, ts, len(payload)) + payload


def decode(record: bytes, expected_stream: int | None) -> dict:
    """FRAMING.md 7.3: checks in this order; the first failing check is the error."""
    if len(record) < HEADER:
        raise FrameError("TOO_SHORT")
    version, codec, flags, stream, seq, ts, length = struct.unpack(">BBBBHIH", record[:HEADER])
    if version != VERSION:
        raise FrameError("BAD_VERSION")
    if codec not in CODECS:
        raise FrameError("UNKNOWN_CODEC")
    if flags & RESERVED:
        raise FrameError("RESERVED_FLAGS")
    if stream not in STREAMS:
        raise FrameError("BAD_STREAM")
    if expected_stream is not None and stream != expected_stream:
        raise FrameError("WRONG_STREAM")
    if length < MIN_PAYLOAD:
        raise FrameError("EMPTY_PAYLOAD")
    if length > MAX_PAYLOAD:
        raise FrameError("PAYLOAD_TOO_LONG")
    if len(record) - HEADER != length:
        raise FrameError("LENGTH_MISMATCH")
    return OrderedDict([("codec", codec), ("flags", flags), ("stream", stream), ("seq", seq), ("ts", ts),
                        ("payload", record[HEADER:].hex())])


def pattern(n: int, salt: int = 0) -> bytes:
    return bytes(((i * 37 + 11 + salt) & 0xFF) for i in range(n))


def frame_cases() -> tuple[list, list]:
    enc = []
    for cid, codec, flags, stream, seq, ts, payload in [
        ("downlink-first", OPUS_ID, FLAG_DISC, DOWNLINK, 0, 0, pattern(3)),
        ("uplink-mid", OPUS_ID, 0, UPLINK, 0x1234, 0x00ABCDEF, pattern(80)),
        ("seq-ts-max", OPUS_ID, 0, DOWNLINK, 0xFFFF, 0xFFFFFFFF, pattern(1)),
        ("max-payload", OPUS_ID, 0, UPLINK, 7, 960 * 7, pattern(MAX_PAYLOAD, 5)),
        ("refuse-empty", OPUS_ID, 0, DOWNLINK, 1, 960, b""),
        ("refuse-too-long", OPUS_ID, 0, DOWNLINK, 1, 960, pattern(MAX_PAYLOAD + 1)),
        ("refuse-codec-0", 0, 0, DOWNLINK, 1, 960, pattern(4)),
        ("refuse-codec-2", 2, 0, DOWNLINK, 1, 960, pattern(4)),
        ("refuse-flag-2", OPUS_ID, 2, DOWNLINK, 1, 960, pattern(4)),
        ("refuse-flag-80", OPUS_ID, 0x80, DOWNLINK, 1, 960, pattern(4)),
        ("refuse-stream-0", OPUS_ID, 0, 0, 1, 960, pattern(4)),
        ("refuse-stream-3", OPUS_ID, 0, 3, 1, 960, pattern(4)),
    ]:
        case = OrderedDict([("id", cid), ("codec", codec), ("flags", flags), ("stream", stream), ("seq", seq),
                            ("ts", ts), ("payload", payload.hex())])
        try:
            case["record"] = encode(codec, flags, stream, seq, ts, payload).hex()
        except FrameError as e:
            case["error"] = e.code
        enc.append(case)

    good = encode(OPUS_ID, 0, DOWNLINK, 0x0102, 0x03040506, pattern(10))
    disc = encode(OPUS_ID, FLAG_DISC, UPLINK, 0, 0, pattern(2))
    big = encode(OPUS_ID, 0, UPLINK, 9, 9 * 960, pattern(MAX_PAYLOAD, 1))

    def patch(rec: bytes, off: int, val: bytes) -> bytes:
        return rec[:off] + val + rec[off + len(val):]

    dec_inputs = [
        ("ok-downlink", good, None),
        ("ok-downlink-expected", good, DOWNLINK),
        ("ok-uplink-discontinuity", disc, UPLINK),
        ("ok-max-payload", big, UPLINK),
        ("empty-record", b"", None),
        ("short-1", good[:1], None),
        ("short-11", good[:11], None),
        ("header-only-declared-0", patch(good[:12], 10, b"\x00\x00"), None),
        ("header-only-declared-10", good[:12], None),
        ("bad-version-0", patch(good, 0, b"\x00"), None),
        ("bad-version-2", patch(good, 0, b"\x02"), None),
        ("bad-version-ff", patch(good, 0, b"\xff"), None),
        ("unknown-codec-0", patch(good, 1, b"\x00"), None),
        ("unknown-codec-9", patch(good, 1, b"\x09"), None),
        ("reserved-flag-2", patch(good, 2, b"\x02"), None),
        ("reserved-flags-all", patch(good, 2, b"\xff"), None),
        ("bad-stream-0", patch(good, 3, b"\x00"), None),
        ("bad-stream-ff", patch(good, 3, b"\xff"), None),
        ("wrong-stream", good, UPLINK),
        ("wrong-stream-uplink-on-downlink", disc, DOWNLINK),
        ("declared-too-long", patch(good, 10, struct.pack(">H", MAX_PAYLOAD + 1)), None),
        ("declared-ffff", patch(good, 10, b"\xff\xff"), None),
        ("length-short-by-1", good[:-1], None),
        ("length-long-by-1", good + b"\x00", None),
        ("length-long-max", big + b"\x00", None),
        # Order: version before codec before flags before stream before length.
        ("order-version-first", b"\x02\x00\xff\x00" + good[4:], DOWNLINK),
        ("order-codec-before-flags", b"\x01\x00\xff\x00" + good[4:], DOWNLINK),
        ("order-flags-before-stream", b"\x01\x01\xff\x00" + good[4:], DOWNLINK),
        ("order-stream-before-length", patch(b"\x01\x01\x00\x00" + good[4:], 10, b"\x00\x00"), DOWNLINK),
        ("order-wrong-stream-before-length", patch(good, 10, b"\x00\x00"), UPLINK),
        ("order-empty-before-mismatch", patch(good, 10, b"\x00\x00") + b"\x00", None),
    ]
    dec = []
    for cid, rec, expected in dec_inputs:
        case = OrderedDict([("id", cid), ("record", rec.hex()), ("expected_stream", expected)])
        try:
            case["frame"] = decode(rec, expected)
        except FrameError as e:
            case["error"] = e.code
        dec.append(case)
    return enc, dec


# ---------------------------------------------------------------- jitter buffer (FRAMING.md 7.5)

# ---------------------------------------------------------------- QUIET hint and playout rules r2 (audio r2 U6)
# Prototype only: these values live here until U7 (which runs only if the --trace-check gate passes) moves them to
# constants.json. Integer arithmetic throughout, so Kotlin (Long) and Swift (Int64) can match it bit for bit.
QUIET_INITIAL_FLOOR = 1074          # about -60 dBFS (full scale 32768^2 = 1073741824)
QUIET_MAX_ENERGY = 1073741          # -30 dBFS: never quiet at or above
QUIET_ABSOLUTE_ENERGY = 10737       # -50 dBFS: quiet below (when under the maximum)
QUIET_FLOOR_RATIO = 6               # quiet below 6 x the noise floor (about +7.8 dB)
QUIET_FLOOR_RISE_DIVISOR = 100      # the floor rises by floor // 100 + 1 per louder frame (about 2 dB/s)
QUIET_FLOOR_CAP = 1073741
R2_DEFAULTS = OrderedDict([("max_quiet_drops_per_pull", 2), ("forced_drop_window_pulls", 250),
                           ("forced_excess_frames", 10)])


def frame_energy(samples) -> int:
    """Mean square of one 20 ms frame of 16-bit samples, an integer."""
    assert len(samples) == FRAME_SAMPLES
    return sum(s * s for s in samples) // FRAME_SAMPLES


class QuietDetector:
    """The sender's QUIET hint: a pause or background, judged against a noise floor that falls at once to a quieter
    frame and rises slowly. For delay control only, never a security or telephony signal."""

    def __init__(self) -> None:
        self.floor = QUIET_INITIAL_FLOOR

    def classify(self, e: int) -> bool:
        if e < self.floor:
            self.floor = max(e, 1)
        else:
            self.floor = min(self.floor + self.floor // QUIET_FLOOR_RISE_DIVISOR + 1, QUIET_FLOOR_CAP)
        return e < QUIET_MAX_ENERGY and (e < QUIET_ABSOLUTE_ENERGY or e < QUIET_FLOOR_RATIO * self.floor)


class Jitter:
    """FRAMING.md 7.5. rules "r1" (the contract, used for media-v1.json) or "r2" (U6 prototype: pull step 2 only)."""

    def __init__(self, rules: str = "r1", r2: dict | None = None) -> None:
        assert rules in ("r1", "r2")
        self.rules = rules
        self.r2 = OrderedDict(R2_DEFAULTS)
        self.r2.update(r2 or {})
        self.quiet: dict[int, bool] = {}
        self.since_drop = 0
        self.excess_run = 0
        self.last_played_quiet = False
        self.last_dropped: list = []
        self.last_forced = False
        self.r2c = OrderedDict([("quiet_drops", 0), ("forced_drops", 0)])
        self.target = J["initial_target_frames"]
        self.buf: dict[int, str] = {}
        self.started = False
        self.next: int | None = None
        self.highest: int | None = None
        self.conceal_run = 0
        self.over_depth_run = 0
        self.under_depth_run = 0
        self.clean_pulls = 0
        self.prev_arrival: tuple[int, int] | None = None  # (now_ms, ts)
        self.jitter_q4 = 0  # RFC 3550 interarrival jitter, timestamp ticks * 16
        self.c = OrderedDict((k, 0) for k in [
            "received", "accepted", "late", "duplicate", "overflow", "resets", "played", "fec", "plc", "lost",
            "skipped", "drift_drops", "stretched", "underruns", "buffering"])

    def unwrap(self, seq: int) -> int:
        if self.highest is None:
            return seq
        delta = (seq - (self.highest & 0xFFFF)) & 0xFFFF
        if delta >= 0x8000:
            delta -= 0x10000
        return self.highest + delta

    def _forget(self) -> None:
        self.buf.clear()
        self.started = False
        self.next = None
        self.highest = None
        self.conceal_run = 0
        self.over_depth_run = 0
        self.under_depth_run = 0
        self.clean_pulls = 0
        self.prev_arrival = None
        self.quiet.clear()
        self.since_drop = 0
        self.excess_run = 0

    def _note_arrival(self, ts: int, now: int) -> None:
        if self.prev_arrival is not None:
            p_now, p_ts = self.prev_arrival
            ts_delta = (ts - p_ts) & 0xFFFFFFFF
            if ts_delta >= 0x80000000:
                ts_delta -= 0x100000000
            d = abs((now - p_now) * TICKS_PER_MS - ts_delta)
            self.jitter_q4 += d - ((self.jitter_q4 + 8) >> 4)
        self.prev_arrival = (now, ts)

    def push(self, seq: int, ts: int, flags: int, tag, now: int, quiet: bool = False) -> str:
        self.c["received"] += 1
        result = "ACCEPTED"
        if flags & FLAG_DISC and self.highest is not None:
            self._forget()
            self.c["resets"] += 1
            result = "RESET"
        ext = self.unwrap(seq)
        if self.next is not None and ext < self.next:
            self.c["late"] += 1
            self.target = min(J["max_target_frames"], self.target + 1)
            self.clean_pulls = 0
            self._note_arrival(ts, now)
            return "LATE"
        if ext in self.buf:
            self.c["duplicate"] += 1
            return "DUPLICATE"
        if self.next is not None and ext >= self.next + J["capacity_frames"]:
            self._forget()
            self.c["resets"] += 1
            result = "RESET"
        self._note_arrival(ts, now)
        self.buf[ext] = tag
        self.quiet[ext] = quiet
        self.highest = ext if self.highest is None else max(self.highest, ext)
        self.c["accepted"] += 1
        if len(self.buf) > J["capacity_frames"]:
            del self.buf[min(self.buf)]
            self.c["overflow"] += 1
        return result

    def pull(self, now: int) -> OrderedDict:
        if not self.started:
            if self.buf and len(self.buf) >= self.target:
                self.started = True
                self.next = min(self.buf)
                self.conceal_run = 0
                self.over_depth_run = 0
                self.under_depth_run = 0
            else:
                self.c["buffering"] += 1
                return OrderedDict([("action", "BUFFERING")])
        assert self.next is not None
        # Drift (7.5 step 2): a depth above target + slack for drift_window pulls in a row drops the head frame;
        # a depth below target for drift_window pulls in a row inserts one concealed frame without advancing.
        depth = len(self.buf)
        self.over_depth_run = self.over_depth_run + 1 if depth > self.target + J["drift_slack_frames"] else 0
        self.under_depth_run = self.under_depth_run + 1 if depth < self.target else 0
        self.last_dropped = []
        self.last_forced = False
        if self.rules == "r2":
            stretch = self._r2_depth_control(depth)
            if stretch is not None:
                return stretch
        elif self.over_depth_run >= J["drift_window_pulls"]:
            self.over_depth_run = 0
            if self.next in self.buf:
                self.last_dropped.append(self.buf.pop(self.next))
            self.c["drift_drops"] += 1
            self.next += 1
        elif self.under_depth_run >= J["drift_window_pulls"] and self.conceal_run == 0:
            self.under_depth_run = 0
            self.c["stretched"] += 1
            return OrderedDict([("action", "STRETCH"), ("seq", self.next & 0xFFFF)])
        if self.next not in self.buf and (self.next + 1) not in self.buf and self.conceal_run >= J["max_conceal_frames"]:
            if not self.buf:
                # Underrun: the concealed frames may still come (a paused sender); give their numbers back.
                self.next -= self.conceal_run
                self.started = False
                self.c["underruns"] += 1
                self.target = min(J["max_target_frames"], self.target + 1)
                self.conceal_run = 0
                self.clean_pulls = 0
                self.c["buffering"] += 1
                return OrderedDict([("action", "BUFFERING")])
            first = min(self.buf)
            self.c["skipped"] += first - self.next
            self.c["lost"] += first - self.next
            self.next = first
        seq = self.next
        if seq in self.buf:
            tag = self.buf.pop(seq)
            self.last_played_quiet = self.quiet.get(seq, False)
            self.next += 1
            self.conceal_run = 0
            self.c["played"] += 1
            self.clean_pulls += 1
            if self.clean_pulls >= J["shrink_after_pulls"]:
                self.clean_pulls = 0
                if self.target > J["min_target_frames"]:
                    self.target -= 1
            return OrderedDict([("action", "PLAY"), ("seq", seq & 0xFFFF), ("tag", tag)])
        self.next += 1
        self.c["lost"] += 1
        self.clean_pulls = 0
        if (seq + 1) in self.buf:
            self.c["fec"] += 1
            return OrderedDict([("action", "FEC"), ("seq", seq & 0xFFFF), ("tag", self.buf[seq + 1])])
        self.conceal_run += 1
        self.c["plc"] += 1
        return OrderedDict([("action", "PLC"), ("seq", seq & 0xFFFF)])

    def _r2_depth_control(self, depth: int):
        """r2 pull step 2. Quiet drain: once the over-depth run reaches the window, drop QUIET head frames while the
        depth stays above target + slack (at most max_quiet_drops_per_pull). Forced drop, QUIET or not: no drop for
        forced_drop_window_pulls over-depth pulls, or for drift_window_pulls pulls above target + slack +
        forced_excess_frames; the run restarts after it. STRETCH: the under-depth run reached the window, no
        concealment runs, and the last played frame was QUIET or the run reached twice the window."""
        slack, window = J["drift_slack_frames"], J["drift_window_pulls"]
        over = depth > self.target + slack
        self.since_drop = self.since_drop + 1 if over else 0
        excess = depth > self.target + slack + self.r2["forced_excess_frames"]
        self.excess_run = self.excess_run + 1 if excess else 0
        if self.over_depth_run >= window:
            while (len(self.last_dropped) < self.r2["max_quiet_drops_per_pull"] and self.next in self.buf
                   and self.quiet.get(self.next, False) and len(self.buf) > self.target + slack):
                self.last_dropped.append(self.buf.pop(self.next))
                self.next += 1
                self.c["drift_drops"] += 1
                self.r2c["quiet_drops"] += 1
        if self.last_dropped:
            self.since_drop = 0
            self.excess_run = 0
        elif self.since_drop >= self.r2["forced_drop_window_pulls"] or self.excess_run >= window:
            if self.next in self.buf:
                self.last_dropped.append(self.buf.pop(self.next))
            self.last_forced = True
            self.next += 1
            self.r2c["forced_drops"] += 1
            self.since_drop = 0
            self.excess_run = 0
            self.over_depth_run = 0
        elif (self.under_depth_run >= window and self.conceal_run == 0
              and (self.last_played_quiet or self.under_depth_run >= 2 * window)):
            self.under_depth_run = 0
            self.c["stretched"] += 1
            return OrderedDict([("action", "STRETCH"), ("seq", self.next & 0xFFFF)])
        return None

    def snapshot(self) -> OrderedDict:
        s = OrderedDict(self.c)
        s["depth"] = len(self.buf)
        s["target"] = self.target
        s["started"] = self.started
        s["jitter_q4"] = self.jitter_q4
        return s


def run(steps: list) -> list:
    """Each step: ["push", seq, ts, flags, at_ms] or ["pull", at_ms]; the expectation is appended."""
    jb = Jitter()
    out = []
    for st in steps:
        if st[0] == "push":
            _, seq, ts, flags, at = st
            r = jb.push(seq, ts, flags, f"s{seq}", at)
            out.append(OrderedDict([("op", "push"), ("seq", seq), ("ts", ts), ("flags", flags), ("at", at),
                                    ("expect", r)]))
        else:
            _, at = st
            out.append(OrderedDict([("op", "pull"), ("at", at), ("expect", jb.pull(at))]))
    return out, jb.snapshot()


def sender(n: int, *, start_seq: int = 0, start_ts: int = 0, period_ms: float = FRAME_MS, offset: int = 0,
           delays=None, drop=(), first_flags: int = 0):
    """(at_ms, seq, ts, flags) for n frames sent every period_ms, delivered after delays(i) ms."""
    evs = []
    for i in range(n):
        if i in drop:
            continue
        at = offset + int(i * period_ms) + (delays(i) if delays else 0)
        evs.append((at, (start_seq + i) & 0xFFFF, (start_ts + i * TICKS) & 0xFFFFFFFF, first_flags if i == 0 else 0))
    return evs


def schedule(frames, pulls_from: int, *, pull_period: float = FRAME_MS, max_ms: int = 60_000) -> list:
    """Merges frame arrivals and pulls (every pull_period ms from pulls_from) in time order, arrivals first at equal
    times. Pulls stop at the first pull after the last arrival that leaves the buffer empty (a stream that ends
    is not followed by a tail of concealment)."""
    pending = sorted(((at, i, seq, ts, fl) for i, (at, seq, ts, fl) in enumerate(frames)))
    sim = Jitter()
    steps: list = []
    k = 0
    t = float(pulls_from)
    while t <= max_ms:
        while k < len(pending) and pending[k][0] <= int(t):
            at, _, seq, ts, fl = pending[k]
            steps.append(("push", seq, ts, fl, at))
            sim.push(seq, ts, fl, "", at)
            k += 1
        steps.append(("pull", int(t)))
        sim.pull(int(t))
        if k == len(pending) and not sim.buf and sim.started:
            break
        t += pull_period
    assert k == len(pending), "scenario ended before every frame arrived"
    return steps


def scenarios() -> list:
    sc = []

    def add(sid: str, desc: str, steps: list) -> None:
        out, snap = run(steps)
        sc.append(OrderedDict([("id", sid), ("description", desc), ("steps", out), ("final", snap)]))

    add("in-order", "steady 20 ms arrivals, no loss: buffers to the target then plays every frame",
        schedule(sender(40, offset=5), 0))
    add("reorder-within-target", "pairs swapped on the way: every frame still plays in order",
        schedule(sender(40, offset=5, delays=lambda i: 25 if i % 4 == 1 else 0), 0))
    add("single-loss-fec", "frame 10 never arrives: concealed from frame 11's in-band FEC",
        schedule(sender(30, offset=5, drop={10}), 0))
    add("burst-loss-plc", "frames 10-13 never arrive: PLC for the first three, FEC for the last",
        schedule(sender(30, offset=5, drop={10, 11, 12, 13}), 0))
    add("late-frame", "frame 12 arrives 200 ms late: concealed in time, dropped as LATE, target grows",
        schedule(sender(40, offset=5, delays=lambda i: 200 if i == 12 else 0), 0))
    add("duplicate", "frame 5 delivered twice: the copy is a DUPLICATE",
        schedule(sender(12, offset=5) + [(5 + 5 * 20 + 1, 5, 5 * TICKS, 0)], 0))
    add("sequence-wrap", "sequence numbers wrap from 65535 to 0 in order",
        schedule(sender(20, start_seq=65530, start_ts=0xFFFFFFFF - 5 * TICKS, offset=5), 0))
    add("underrun-rebuffer", "the sender stops for 400 ms: PLC, then BUFFERING again with a deeper target",
        schedule(sender(15, offset=5) + sender(15, start_seq=15, start_ts=15 * TICKS, offset=705), 0))
    add("long-gap-skip", "frames 8-17 lost while later frames are queued: PLC up to the limit, then skip ahead",
        schedule(sender(40, offset=5, drop=set(range(8, 18)), delays=lambda i: -200 if i >= 18 else 0), 0))
    add("drift-fast-sender", "sender 2 % fast (19.6 ms): depth grows, drift drops keep it bounded",
        schedule(sender(400, offset=5, period_ms=19.6), 0))
    add("drift-slow-sender", "sender 2 % slow (20.4 ms): PLC fills the gaps, depth never runs away",
        schedule(sender(300, offset=5, period_ms=20.4), 0))
    add("burst-overflow", "70 frames delivered at once before any pull: bounded to capacity, oldest dropped",
        schedule([(10, i, i * TICKS, 0) for i in range(70)], 20))
    add("discontinuity-reset", "the sender restarts (DISCONTINUITY flag, new numbering): the buffer starts over",
        schedule(sender(15, offset=5) + sender(15, start_seq=40000, start_ts=123456, offset=305, first_flags=FLAG_DISC), 0))
    add("far-jump-reset", "sequence jumps 1000 ahead without the flag: treated as a new stream",
        schedule(sender(15, offset=5) + sender(15, start_seq=1015, start_ts=1015 * TICKS, offset=305), 0))
    add("jitter-spread", "arrival delays cycle 0/15/35/5 ms: interarrival jitter estimate",
        schedule(sender(60, offset=5, delays=lambda i: (0, 15, 35, 5)[i % 4]), 0))
    add("target-shrink", "after a late frame raises the target, 500 clean pulls lower it again",
        schedule(sender(560, offset=5, delays=lambda i: 150 if i == 4 else 0), 0))
    add("pull-before-any-frame", "pulls with nothing queued answer BUFFERING",
        [("pull", 0), ("pull", 20), ("push", 0, 0, 0, 25), ("pull", 40)])
    return sc


# ---------------------------------------------------------------- --trace-check (audio r2 U6 decision gate)
# Deterministic synthetic traces modelled on 2tell-old's device numbers (docs/devices/galaxy-a54.md and the
# PlayoutTraceTests header, read only): frames produced every 20 ms on the sender's clock (+-100 ppm, +-2 %),
# delivered at the next 15 ms BLE connection event; 7 hold-ups of 60-77 ms per 20 s; a start-up hold-up of 265 ms;
# tethering stalls of 300, 435 and 880 ms. A hold-up or stall delivers the frames it held together at its end.
# Per-frame energies (integers, as frame_energy gives them) run through the sender's QuietDetector.
TRACE_MS = 60_000
BLE_EVENT_MS = 15
STARTUP_HOLD = (300, 265)
STALLS = ((12_000, 300), (27_000, 435), (42_000, 880))
TALK_FRAMES, PAUSE_FRAMES = 80, 40          # 1.6 s talk / 0.8 s pause
MONOLOGUE_FRAMES = 300                      # 6 s
FULL_SCALE_ENERGY = 32768 * 32768


def db_energy(db: float) -> int:
    return int(FULL_SCALE_ENERGY * 10 ** (db / 10))


def periodic_holdups(duration: int):
    out, k = [], 0
    while True:
        start = 1500 + k * 2857 + (k * 37) % 400
        if start >= duration:
            return out
        out.append((start, 60 + (k * 7) % 18))
        k += 1


def content(kind: str, n: int, mono_from: int | None = None):
    """(energy, speech) per frame. speech is the ground truth: a talk spurt, or any frame of the never-quiet trace."""
    out = []
    for i in range(n):
        if kind == "never-quiet":
            out.append((db_energy(-24.0 + 1.5 * ((i * 7) % 5 - 2) / 2), True))
            continue
        talk = i % (TALK_FRAMES + PAUSE_FRAMES) < TALK_FRAMES
        if mono_from is not None and mono_from <= i < mono_from + MONOLOGUE_FRAMES:
            talk = True
        if talk:
            # Syllables every 200 ms between about -36 and -12 dBFS, never near the noise.
            phase = (i % 10) / 10
            db = -12.0 - 24.0 * (0.5 - 0.5 * math.cos(2 * math.pi * phase)) + ((i * 13) % 5 - 2) * 0.5
            out.append((db_energy(db), True))
        else:
            out.append((db_energy(-56.0 + ((i * 11) % 5 - 2)), False))
    return out


def make_trace(kind: str, drift: float, stalls: bool, n: int = TRACE_MS // FRAME_MS):
    """Frames as (arrival_ms, index, quiet, speech), plus the stall list."""
    holds = [STARTUP_HOLD] + periodic_holdups(TRACE_MS) + (list(STALLS) if stalls else [])
    mono_from = STALLS[2][0] // FRAME_MS if kind == "monologue" else None
    det = QuietDetector()
    frames = []
    for i, (e, speech) in enumerate(content(kind, n, mono_from)):
        produced = i * FRAME_MS / (1 + drift) + 0.5
        a = -(-produced // BLE_EVENT_MS) * BLE_EVENT_MS
        for start, length in holds:
            if start <= a < start + length:
                a = start + length
        frames.append((a, i, det.classify(e), speech))
    return frames, (list(STALLS) if stalls else [])


def run_trace(frames, rules: str, r2: dict | None = None, duration: int = TRACE_MS) -> OrderedDict:
    jb = Jitter(rules, r2)
    order = sorted(frames)
    k = 0
    pulls = []
    for t in range(0, duration, FRAME_MS):
        while k < len(order) and order[k][0] <= t:
            at, i, quiet, speech = order[k]
            jb.push(i & 0xFFFF, (i * TICKS) & 0xFFFFFFFF, 0, (i, quiet, speech), int(at), quiet=quiet)
            k += 1
        r = jb.pull(t)
        if rules == "r2" and not jb.last_forced and not all(tag[1] for tag in jb.last_dropped):
            # Invariant: a quiet drain never takes a frame without the QUIET hint (only a forced drop may).
            raise AssertionError(f"r2 drained a frame without the QUIET hint at {t} ms")
        pulls.append((t, r["action"], len(jb.buf), jb.target, list(jb.last_dropped), jb.next, jb.started))
        if k == len(order) and jb.started and not jb.buf:
            break  # the stream ended: no tail of silence is counted as concealment (as schedule() does)
    return OrderedDict([("pulls", pulls), ("jb", jb)])


def metrics(frames, stalls, res: OrderedDict, rules: str) -> OrderedDict:
    jb, pulls = res["jb"], res["pulls"]
    slack = J["drift_slack_frames"]
    first = next((n for n, p in enumerate(pulls) if p[1] == "PLAY"), len(pulls))
    after = pulls[first:]
    concealed = sum(1 for p in after if p[1] in ("PLC", "FEC", "STRETCH", "BUFFERING"))
    depths = sorted(p[2] for p in after) or [0]
    dropped = [tag for p in pulls for tag in p[4]]
    minutes = len(pulls) * FRAME_MS / 60_000
    m = OrderedDict()
    m["concealed_ms_min"] = round(concealed * FRAME_MS / minutes, 1)
    m["speech_dropped"] = sum(1 for tag in dropped if tag[2])
    m["drops"] = jb.c["drift_drops"] + jb.r2c["forced_drops"]
    m["quiet_drops"] = jb.r2c["quiet_drops"] if rules == "r2" else 0
    m["forced_drops"] = jb.r2c["forced_drops"]
    m["mean_depth_ms"] = round(sum(depths) / len(depths) * FRAME_MS, 1)
    m["p95_depth_ms"] = depths[min(len(depths) - 1, int(0.95 * len(depths)))] * FRAME_MS
    m["s_over_slack"] = round(sum(1 for p in after if p[2] > p[3] + slack) * FRAME_MS / 1000, 2)
    m["s_over_slack_10"] = round(sum(1 for p in after if p[2] > p[3] + slack + 10) * FRAME_MS / 1000, 2)
    m["underruns"] = jb.c["underruns"]
    m["max_depth"] = max(p[2] for p in pulls)
    # After each tethering stall: the pauses (ground truth, by frame index) reached in playback before the depth is
    # back to <= target + slack, counting a pause already under way. None: never back before the trace ended.
    speech = {i: s for _, i, _, s in frames}
    pauses, start = [], None
    for i in range(len(frames) + 1):
        quiet_content = i < len(frames) and not speech[i]
        if quiet_content and start is None:
            start = i
        if not quiet_content and start is not None:
            pauses.append((start, i - 1))
            start = None
    rec = []
    for s0, length in stalls:
        end = s0 + length
        idx = next((n for n, p in enumerate(pulls) if p[0] >= end), None)
        if idx is None:
            rec.append(None)
            continue
        head = pulls[idx][5] if pulls[idx][5] is not None else 0
        back = next((p for p in pulls[idx + 1:] if p[6] and p[2] <= p[3] + slack), None)
        if back is None:
            rec.append(None)
            continue
        h_back = back[5]
        rec.append(sum(1 for a, b in pauses if b >= head and a < h_back))
    m["pauses_to_recover"] = rec
    return m


TRACES = [  # (name, content, sender clock, stalls, kind of bounds)
    ("holdups", "conversation", 100e-6, False, "conversation"),
    ("holdups-100ppm-slow", "conversation", -100e-6, False, "conversation"),
    ("holdups-2pc-fast", "conversation", 0.02, False, "conversation"),
    ("holdups-2pc-slow", "conversation", -0.02, False, "conversation"),
    ("stalls", "conversation", 100e-6, True, "conversation"),
    ("stalls-2pc-fast", "conversation", 0.02, True, "conversation"),
    ("stalls-2pc-slow", "conversation", -0.02, True, "conversation"),
    ("monologue", "monologue", 100e-6, True, "monologue"),
    ("never-quiet", "never-quiet", 100e-6, True, "never-quiet"),
]


def detector_self_check() -> list:
    """Silence, steps at -60, -50 and -30 dBFS and a speech-like sequence classify as intended; frame_energy matches
    the dBFS of a full sine."""
    errs = []
    sine = [int(round(32767 * math.sin(2 * math.pi * 400 * n / 16000))) for n in range(FRAME_SAMPLES)]
    db = 10 * math.log10(frame_energy(sine) / FULL_SCALE_ENERGY)
    if abs(db - (-3.01)) > 0.05:
        errs.append(f"frame_energy of a full-scale sine is {db:.2f} dBFS, not -3.01")
    if frame_energy([0] * FRAME_SAMPLES) != 0:
        errs.append("frame_energy of silence is not 0")

    def run(levels):
        d = QuietDetector()
        return [d.classify(e) for e in levels]
    if not all(run([0] * 100)):
        errs.append("silence is not quiet")
    if not all(run([db_energy(-60)] * 100)):
        errs.append("steady -60 dBFS is not quiet")
    if not all(run([db_energy(-50)] * 400)[200:]):
        errs.append("steady -50 dBFS is not quiet once the floor has followed it")
    if any(run([db_energy(-30)] * 400)):
        errs.append("steady -30 dBFS is quiet")
    if any(run([db_energy(-29)] * 50 + [db_energy(-25)] * 50)):
        errs.append("levels above -30 dBFS are quiet")
    seq = content("conversation", 600)
    flags = run([e for e, _ in seq])
    wrong = sum(1 for (e, sp), q in zip(seq, flags) if q == sp)
    if wrong:
        errs.append(f"{wrong} frames of the speech-like sequence misclassified")
    if any(run([e for e, _ in content("never-quiet", 600)])):
        errs.append("the never-quiet sequence has a quiet frame")
    return errs


def trace_check(r2: dict | None = None, verbose: bool = True) -> tuple[list, list, OrderedDict]:
    """Runs r1 and r2 on every trace; returns (self-check errors, gate failures, table)."""
    errs = detector_self_check()
    table = OrderedDict()
    for name, kind, drift, stalls, bounds in TRACES:
        frames, st = make_trace(kind, drift, stalls)
        row = OrderedDict()
        for rules in ("r1", "r2"):
            row[rules] = metrics(frames, st, run_trace(frames, rules, r2), rules)
        row["bounds"] = bounds
        row["stalls"] = bool(st)
        table[name] = row
    # r1 here must be the contract: the trace loop's r1 equals Jitter() as media-v1.json uses it.
    if Jitter().rules != "r1":
        errs.append("the default rules are not r1")
    fails = []
    for name, row in table.items():
        a, b = row["r1"], row["r2"]
        if b["max_depth"] > J["capacity_frames"] or a["max_depth"] > J["capacity_frames"]:
            fails.append(f"{name}: depth above capacity")
        if b["concealed_ms_min"] > a["concealed_ms_min"] + 20:
            fails.append(f"{name}: r2 concealed {b['concealed_ms_min']} ms/min > r1 {a['concealed_ms_min']} + 20")
        if row["bounds"] == "conversation":
            if b["speech_dropped"] != 0:
                fails.append(f"{name}: r2 dropped {b['speech_dropped']} speech frames")
            for k, n in enumerate(b["pauses_to_recover"]):
                if n is None or n > 2:
                    fails.append(f"{name}: after stall {k + 1} r2 needed {n} pauses to get back to target + slack")
        else:
            if b["speech_dropped"] > a["drops"]:
                fails.append(f"{name}: r2 dropped {b['speech_dropped']} speech frames > r1's {a['drops']} drift drops")
            if b["s_over_slack_10"] > a["s_over_slack_10"]:
                fails.append(f"{name}: r2 {b['s_over_slack_10']} s over target + slack + 10 > r1's {a['s_over_slack_10']}")
        if row["stalls"] and not b["s_over_slack"] < a["s_over_slack"]:
            fails.append(f"{name}: r2 {b['s_over_slack']} s over target + slack, not below r1's {a['s_over_slack']}")
    if verbose:
        print("\n".join(trace_report(fails, table, r2)))
    return errs, fails, table


def trace_report(fails: list, table: OrderedDict, r2: dict | None = None) -> list:
    """The table, the recorded hold-up concealment, the r2 constants, every failed bound and the verdict."""
    cols = ["concealed_ms_min", "speech_dropped", "drops", "quiet_drops", "forced_drops", "mean_depth_ms",
            "p95_depth_ms", "s_over_slack", "s_over_slack_10", "underruns", "max_depth", "pauses_to_recover"]
    out = ["trace | rules | " + " | ".join(cols)]
    for name, row in table.items():
        for rules in ("r1", "r2"):
            out.append(f"{name} | {rules} | " + " | ".join(str(row[rules][c]) for c in cols))
    out.append(f"hold-up trace concealment (recorded, not gated; above 300 ms/min opens the A21 revisit): r1 "
               f"{table['holdups']['r1']['concealed_ms_min']} ms/min, r2 {table['holdups']['r2']['concealed_ms_min']} ms/min")
    used = OrderedDict(R2_DEFAULTS)
    used.update(r2 or {})
    out.append("r2 constants: " + ", ".join(f"{k}={v}" for k, v in used.items()))
    out += [f"GATE BOUND FAILED: {f}" for f in fails]
    out.append("GATE: " + ("PASS (r2 meets every bound)" if not fails else f"FAIL ({len(fails)} bounds): U7 is not started"))
    return out


def trace_text() -> tuple:
    """(the pinned --trace-check output, problems, gate failures); the text is None when the detector self-check or
    the r2 invariant failed (then nothing is written or compared)."""
    try:
        errs, fails, table = trace_check(verbose=False)
    except AssertionError as e:
        return None, [f"INVARIANT FAILED: {e}"], []
    if errs:
        return None, [f"SELF-CHECK FAILED: {e}" for e in errs], []
    head = ("# Generated by packages/test-vectors/generator/gen_media_vectors.py (audio r2 U6, the r1/r2 decision gate on "
            "synthetic traces; never evidence for G2-MEDIA). Do not edit by hand: scripts/generate-vectors.sh writes "
            "it, --check and --trace-check compare it.")
    return "\n".join([head] + trace_report(fails, table)) + "\n", [], fails


def build() -> OrderedDict:
    enc, dec = frame_cases()
    return OrderedDict([
        ("$comment", "Generated by packages/test-vectors/generator/gen_media_vectors.py (FRAMING.md section 7, MF1 and "
                     "the media jitter buffer). Synthetic payload patterns only. Do not edit by hand."),
        ("version", 1),
        ("constants", OrderedDict([("media", M)])),
        ("encode", enc),
        ("decode", dec),
        ("jitter", scenarios()),
    ])


def main() -> int:
    args = sys.argv[1:]
    trace, problems, fails = trace_text()
    for line in problems:
        print(line)
    if trace is None:
        return 1
    pinned = TRACE_DEST.read_text() if TRACE_DEST.exists() else None
    if "--trace-check" in args:
        sys.stdout.write(trace.split("\n", 1)[1])
        if pinned != trace:
            print(f"STALE: {TRACE_DEST.relative_to(ROOT)}: the r1/r2 table, the gate verdict or the failed bounds differ "
                  "from the pinned output (after a deliberate change, run scripts/generate-vectors.sh)")
            return 1
        print(f"matches the pinned output: {TRACE_DEST.relative_to(ROOT)}")
        return 1 if fails and "--require-pass" in args else 0
    text = json.dumps(build(), indent=1) + "\n"
    if "--check" in args:
        status = 0
        for dest, want in ((DEST, text), (TRACE_DEST, trace)):
            if not dest.exists() or dest.read_text() != want:
                print(f"STALE: {dest.relative_to(ROOT)} (run scripts/generate-vectors.sh)")
                status = 1
            else:
                print(f"up to date: {dest.relative_to(ROOT)}")
        return status
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    TRACE_DEST.write_text(trace)
    js = build()["jitter"]
    print(f"wrote {DEST.relative_to(ROOT)}: {len(build()['encode'])} encode, {len(build()['decode'])} decode, "
          f"{len(js)} jitter scenarios ({sum(len(s['steps']) for s in js)} steps)")
    print(f"wrote {TRACE_DEST.relative_to(ROOT)}: {trace.splitlines()[-1]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
