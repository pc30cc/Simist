#!/usr/bin/env python3
"""Independent reference implementation of MF1 media frames and of the media jitter buffer
(packages/protocol/FRAMING.md section 7; WS-A, PROPOSED), and generator of the cross-language vectors.

Deterministic: payload bytes are fixed synthetic patterns (never audio, keys or real identifiers); the
jitter scenarios are built from fixed formulas, no random source. Run via scripts/generate-vectors.sh;
output is committed and must not be hand-edited. `--check` verifies the committed file is up to date.
"""
from __future__ import annotations

import json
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

DEST = ROOT / "packages/test-vectors/media/media-v1.json"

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

class Jitter:
    def __init__(self) -> None:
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

    def _note_arrival(self, ts: int, now: int) -> None:
        if self.prev_arrival is not None:
            p_now, p_ts = self.prev_arrival
            ts_delta = (ts - p_ts) & 0xFFFFFFFF
            if ts_delta >= 0x80000000:
                ts_delta -= 0x100000000
            d = abs((now - p_now) * TICKS_PER_MS - ts_delta)
            self.jitter_q4 += d - ((self.jitter_q4 + 8) >> 4)
        self.prev_arrival = (now, ts)

    def push(self, seq: int, ts: int, flags: int, tag: str, now: int) -> str:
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
        if self.over_depth_run >= J["drift_window_pulls"]:
            self.over_depth_run = 0
            if self.next in self.buf:
                del self.buf[self.next]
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
    text = json.dumps(build(), indent=1) + "\n"
    if "--check" in sys.argv[1:]:
        if not DEST.exists() or DEST.read_text() != text:
            print(f"STALE: {DEST.relative_to(ROOT)} (run scripts/generate-vectors.sh)")
            return 1
        print(f"up to date: {DEST.relative_to(ROOT)}")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    js = build()["jitter"]
    print(f"wrote {DEST.relative_to(ROOT)}: {len(build()['encode'])} encode, {len(build()['decode'])} decode, "
          f"{len(js)} jitter scenarios ({sum(len(s['steps']) for s in js)} steps)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
