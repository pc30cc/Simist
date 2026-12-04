#!/usr/bin/env python3
"""Independent reference implementation of LS1 stream framing (packages/protocol/FRAMING.md section 5),
the L2CAP channel prologue and the offer rules (packages/protocol/LINK.md sections 5.3 and 6; ADR-0008
PROPOSED), and generator of the cross-language vectors.

Deterministic: every byte is a fixed synthetic pattern (test data, never keys or real identifiers).
Run via scripts/generate-vectors.sh; output is committed and must not be hand-edited. `--check`
verifies the committed file is up to date.
"""
from __future__ import annotations

import json
import struct
import sys
from collections import OrderedDict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
L2 = CONSTANTS["l2cap"]
LIM = CONSTANTS["limits"]
CAT = CONSTANTS["catalogue"]
LK1_PROLOGUE = b"SimCompanion LK1 Noise v0"  # LINK.md 5.2

PREFIX = L2["length_prefix_bytes"]
MIN_RECORD = L2["min_record_bytes"]
HANDSHAKE_LIMIT = L2["max_channel_handshake_record_bytes"]
MAX_RECORD = LIM["max_record_bytes"]
SESSION_ID_BYTES = LIM["session_id_bytes"]
OFFER_ID_BYTES = L2["offer_id_bytes"]
CHANNEL_MODE = L2["channel_mode"]
MARKER = L2["binding_marker"].encode("ascii")
PURPOSES = set(L2["purposes"].values())
MIN_PSM = CAT["l2cap_min_psm"]
MAX_PSM = CAT["l2cap_max_psm"]
MAX_VALID_MS = CAT["max_l2cap_offer_valid_ms"]
MAX_TRACKED = L2["max_tracked_offers"]
BIND_TO_RELEASE = L2["bind_refusals"]

DEST = ROOT / "packages/test-vectors/framing/stream-framing-v1.json"

assert PREFIX == 4 and L2["length_byte_order"] == "big"


# ---------------------------------------------------------------- LS1

class StreamError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def encode(record: bytes, limit: int) -> bytes:
    if len(record) < MIN_RECORD:
        raise StreamError("ZERO_LENGTH")
    if len(record) > limit:
        raise StreamError("TOO_LONG")
    return struct.pack(">I", len(record)) + record


class Deframer:
    """Incremental LS1 decoder. The limit is read when a header completes, so a switch made while a
    record is being delivered applies to the next header (FRAMING.md 5.3)."""

    def __init__(self, handshake_records: int | None):
        # handshake_records: the limit switches after this many records were delivered; None: never.
        self.handshake_records = handshake_records
        self.delivered = 0
        self.header = b""
        self.body: bytearray | None = None
        self.need = 0
        self.state = "OPEN"  # OPEN | ENDED | FAILED

    def limit(self) -> int:
        if self.handshake_records is not None and self.delivered >= self.handshake_records:
            return MAX_RECORD
        return HANDSHAKE_LIMIT

    def _fail(self, code: str, events: list) -> list:
        self.state = "FAILED"
        self.header = b""
        self.body = None
        events.append({"error": code})
        return events

    def feed(self, data: bytes) -> list:
        events: list = []
        if self.state == "FAILED":
            return self._fail("FAILED", events)
        if self.state == "ENDED":
            return self._fail("AFTER_END", events)
        i = 0
        while i < len(data):
            if self.body is None:
                take = min(PREFIX - len(self.header), len(data) - i)
                self.header += data[i:i + take]
                i += take
                if len(self.header) < PREFIX:
                    break
                (length,) = struct.unpack(">I", self.header)
                if length < MIN_RECORD:
                    return self._fail("ZERO_LENGTH", events)
                if length > self.limit():
                    return self._fail("TOO_LONG", events)
                self.body = bytearray()
                self.need = length
            else:
                take = min(self.need - len(self.body), len(data) - i)
                self.body += data[i:i + take]
                i += take
            if self.body is not None and len(self.body) == self.need:
                events.append({"record": bytes(self.body)})
                self.delivered += 1
                self.header = b""
                self.body = None
        return events

    def end(self) -> list:
        events: list = []
        if self.state == "FAILED":
            return self._fail("FAILED", events)
        if self.state == "ENDED":
            return self._fail("AFTER_END", events)
        if self.body is not None:
            return self._fail("TRUNCATED_RECORD", events)
        if self.header:
            return self._fail("TRUNCATED_HEADER", events)
        self.state = "ENDED"
        events.append({"end": True})
        return events


# ---------------------------------------------------------------- channel prologue

class PrologueError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def channel_prologue(control_session_id: bytes, offer_id: bytes, purpose: int) -> bytes:
    if len(control_session_id) != SESSION_ID_BYTES:
        raise PrologueError("BAD_SESSION_ID")
    if len(offer_id) != OFFER_ID_BYTES:
        raise PrologueError("BAD_OFFER_ID")
    if purpose not in PURPOSES:
        raise PrologueError("UNKNOWN_PURPOSE")
    out = LK1_PROLOGUE + bytes([CHANNEL_MODE]) + MARKER + control_session_id + offer_id + bytes([purpose])
    assert len(out) == L2["prologue_bytes"]
    return out


# ---------------------------------------------------------------- offers

def expired(now: int, start: int, valid_for: int) -> bool:
    # Monotonic clock: a clock that went backwards fails closed (counts as expired).
    return now < start or now - start >= valid_for


class Dead:
    """Ids of offers that ended in this session, oldest evicted first (max_tracked_offers)."""

    def __init__(self):
        self.ids: OrderedDict[bytes, str] = OrderedDict()

    def add(self, oid: bytes, why: str):
        self.ids.pop(oid, None)
        self.ids[oid] = why
        while len(self.ids) > MAX_TRACKED:
            self.ids.popitem(last=False)


class OfferBook:
    """Gateway side (LINK.md 5.3)."""

    def __init__(self):
        self.active = False
        self.offers: OrderedDict[bytes, dict] = OrderedDict()
        self.dead = Dead()

    def start_session(self):
        self.active = True
        self.offers.clear()
        self.dead = Dead()

    def end_session(self) -> list[bytes]:
        closed = list(self.offers.keys())
        self.active = False
        self.offers.clear()
        self.dead = Dead()
        return closed

    def open(self, now: int, purpose: int, psm: int, valid_for: int, draws: list[bytes]) -> dict:
        if not self.active:
            return {"result": "NO_SESSION"}
        if purpose not in PURPOSES:
            return {"result": "UNKNOWN_PURPOSE"}
        if not MIN_PSM <= psm <= MAX_PSM:
            return {"result": "BAD_PSM"}
        if not 1 <= valid_for <= MAX_VALID_MS:
            return {"result": "BAD_VALIDITY"}
        for o in self.offers.values():
            if o["purpose"] == purpose and (o["state"] == "BOUND" or not expired(now, o["start"], o["valid_for"])):
                return {"result": "PURPOSE_BUSY"}
        for _ in range(3):
            oid = draws.pop(0)
            assert len(oid) == OFFER_ID_BYTES
            if oid not in self.offers and oid not in self.dead.ids:
                self.offers[oid] = {"purpose": purpose, "psm": psm, "valid_for": valid_for, "start": now,
                                    "state": "OPEN"}
                return {"result": "OK", "offer_id": oid.hex(), "expires_at": now + valid_for}
        return {"result": "ID_COLLISION"}

    def bind(self, now: int, channel_offer_id: bytes, offer_id: bytes, purpose: int) -> dict:
        r = self._bind(now, channel_offer_id, offer_id, purpose)
        return {"result": r} if r == "OK" else {"result": r, "release_reason": BIND_TO_RELEASE[r]}

    def _bind(self, now, channel_offer_id, offer_id, purpose) -> str:
        if not self.active:
            return "NO_SESSION"
        if channel_offer_id in self.dead.ids:
            return self.dead.ids[channel_offer_id]
        o = self.offers.get(channel_offer_id)
        if o is None:
            return "UNKNOWN_OFFER"
        if o["state"] == "BOUND":
            return "ALREADY_USED"
        if expired(now, o["start"], o["valid_for"]):
            del self.offers[channel_offer_id]
            self.dead.add(channel_offer_id, "EXPIRED")
            return "EXPIRED"
        if offer_id != channel_offer_id:
            del self.offers[channel_offer_id]
            self.dead.add(channel_offer_id, "ALREADY_USED")
            return "OFFER_MISMATCH"
        if purpose != o["purpose"]:
            del self.offers[channel_offer_id]
            self.dead.add(channel_offer_id, "ALREADY_USED")
            return "PURPOSE_MISMATCH"
        o["state"] = "BOUND"
        return "OK"

    def release(self, offer_id: bytes) -> bool:
        if offer_id not in self.offers:
            return False
        del self.offers[offer_id]
        self.dead.add(offer_id, "ALREADY_USED")
        return True

    def in_use(self) -> bool:
        """A bound channel counts as "in use" for the control session's renewal policy (LINK.md 5.3)."""
        return any(o["state"] == "BOUND" for o in self.offers.values())

    def expire(self, now: int) -> list[bytes]:
        gone = [k for k, o in self.offers.items()
                if o["state"] == "OPEN" and expired(now, o["start"], o["valid_for"])]
        for k in gone:
            del self.offers[k]
            self.dead.add(k, "EXPIRED")
        return gone


class OfferCheck:
    """Companion side (LINK.md 5.3)."""

    def __init__(self):
        self.active = False
        self.pending: OrderedDict[bytes, dict] = OrderedDict()
        self.taken: set[bytes] = set()  # channels opened from a taken offer, until released
        self.dead = Dead()

    def start_session(self):
        self.active = True
        self.pending.clear()
        self.taken.clear()
        self.dead = Dead()

    def end_session(self):
        self.active = False
        self.pending.clear()
        self.taken.clear()
        self.dead = Dead()

    def in_use(self) -> bool:
        return bool(self.taken)

    def receive(self, now: int, offer_id: bytes, psm: int, purpose: int, valid_for: int) -> dict:
        if not self.active:
            return {"result": "NO_SESSION"}
        if len(offer_id) != OFFER_ID_BYTES:
            return {"result": "BAD_OFFER_ID"}
        if not MIN_PSM <= psm <= MAX_PSM:
            return {"result": "BAD_PSM"}
        if purpose not in PURPOSES:
            return {"result": "UNKNOWN_PURPOSE"}
        if not 1 <= valid_for <= MAX_VALID_MS:
            return {"result": "BAD_VALIDITY"}
        if offer_id in self.pending or offer_id in self.dead.ids:
            return {"result": "DUPLICATE_OFFER"}
        if len(self.pending) >= MAX_TRACKED:
            return {"result": "TOO_MANY_OFFERS"}
        self.pending[offer_id] = {"psm": psm, "purpose": purpose, "valid_for": valid_for, "start": now}
        return {"result": "OK", "deadline": now + valid_for}

    def take(self, now: int, offer_id: bytes) -> dict:
        if not self.active:
            return {"result": "NO_SESSION"}
        if offer_id in self.dead.ids:
            return {"result": self.dead.ids[offer_id]}
        o = self.pending.get(offer_id)
        if o is None:
            return {"result": "UNKNOWN_OFFER"}
        del self.pending[offer_id]
        if expired(now, o["start"], o["valid_for"]):
            self.dead.add(offer_id, "EXPIRED")
            return {"result": "EXPIRED"}
        self.dead.add(offer_id, "ALREADY_USED")
        self.taken.add(offer_id)
        return {"result": "OK", "psm": o["psm"], "purpose": o["purpose"]}

    def release(self, offer_id: bytes) -> bool:
        """The offer or its channel ended (l2cap_release either way, or the channel closed)."""
        if offer_id in self.taken:
            self.taken.discard(offer_id)
            return True
        if offer_id not in self.pending:
            return False
        del self.pending[offer_id]
        self.dead.add(offer_id, "ALREADY_USED")
        return True


# ---------------------------------------------------------------- byte specs

FILL_THRESHOLD = 512  # records longer than this are written as {"fill", "len"} instead of hex


def spec(b: bytes):
    if len(b) > FILL_THRESHOLD and len(set(b)) == 1:
        return {"fill": b[0], "len": len(b)}
    return b.hex()


def unspec(s) -> bytes:
    if isinstance(s, str):
        return bytes.fromhex(s)
    return bytes([s["fill"]]) * s["len"]


def pattern(n: int, start: int = 1) -> bytes:
    return bytes((start + i) & 0xFF for i in range(n))


def oid(tag: int) -> bytes:
    """Synthetic offer id: 16 bytes, tag in the first byte."""
    return bytes([tag]) + pattern(15, 0xA0)


SID = pattern(SESSION_ID_BYTES, 0x10)


# ---------------------------------------------------------------- cases

def encode_cases():
    out = []

    def ok(cid, desc, record, limit):
        out.append({"id": cid, "description": desc, "record": spec(record), "limit": limit,
                    "frame": spec(encode(record, limit)) if len(record) <= FILL_THRESHOLD else None,
                    "header": encode(record, limit)[:PREFIX].hex()})

    def bad(cid, desc, length, limit, code):
        try:
            encode(b"\x5a" * length, limit)
            raise AssertionError(cid)
        except StreamError as e:
            assert e.code == code
        out.append({"id": cid, "description": desc, "record": spec(b"\x5a" * length) if length <= FILL_THRESHOLD
                    else {"fill": 0x5a, "len": length}, "limit": limit, "error": code})

    ok("one-byte", "smallest record", b"\x00", HANDSHAKE_LIMIT)
    ok("handshake-48", "a KK message 1 sized record", pattern(48), HANDSHAKE_LIMIT)
    ok("handshake-limit", "exactly max_channel_handshake_record_bytes", pattern(HANDSHAKE_LIMIT), HANDSHAKE_LIMIT)
    ok("after-switch-257", "one byte over the handshake limit, after the switch", pattern(257), MAX_RECORD)
    ok("max-record", "exactly max_record_bytes", b"\x5a" * MAX_RECORD, MAX_RECORD)
    bad("zero", "an empty record is never framed", 0, HANDSHAKE_LIMIT, "ZERO_LENGTH")
    bad("over-handshake-limit", "257 bytes during the handshake", HANDSHAKE_LIMIT + 1, HANDSHAKE_LIMIT, "TOO_LONG")
    bad("over-max-record", "max_record_bytes + 1", MAX_RECORD + 1, MAX_RECORD, "TOO_LONG")
    for c in out:
        if c.get("frame") is None:
            c.pop("frame", None)
    return out


def run_decode(steps, handshake_records):
    d = Deframer(handshake_records)
    events = []
    for s in steps:
        if s == "end":
            events += d.end()
        else:
            events += d.feed(unspec(s))
    return [{"record": spec(e["record"])} if "record" in e else e for e in events]


def chunked(data: bytes, sizes):
    out, i, k = [], 0, 0
    while i < len(data):
        n = sizes[k % len(sizes)]
        out.append(data[i:i + n].hex())
        i += n
        k += 1
    return out


def decode_cases():
    a = encode(pattern(48, 0x30), HANDSHAKE_LIMIT)       # KK message 1 sized
    b = encode(pattern(48, 0x60), HANDSHAKE_LIMIT)       # KK message 2 sized
    big = encode(pattern(300, 0x01), MAX_RECORD)         # a record only allowed after the switch
    tiny = encode(b"\x7f", HANDSHAKE_LIMIT)
    hs_max = encode(pattern(HANDSHAKE_LIMIT, 0x02), HANDSHAKE_LIMIT)
    hdr_over_hs = struct.pack(">I", HANDSHAKE_LIMIT + 1)
    hdr_max = struct.pack(">I", MAX_RECORD)
    hdr_over_max = struct.pack(">I", MAX_RECORD + 1)
    hdr_huge = struct.pack(">I", 0xFFFFFFFF)
    cases = []

    def add(cid, desc, steps, hs=None):
        cases.append({"id": cid, "description": desc, "handshake_records": hs, "steps": steps,
                      "events": run_decode(steps, hs)})

    add("one-shot", "two handshake records in one chunk, then a clean end", [(a + b).hex(), "end"])
    add("one-byte-chunks", "every byte in its own chunk", [bytes([x]).hex() for x in a + b] + ["end"])
    add("header-split", "header split 1+3, body in two pieces", [a[:1].hex(), a[1:4].hex(), a[4:20].hex(),
                                                              a[20:].hex(), "end"])
    add("header-split-2-2", "header split 2+2, then the rest", [a[:2].hex(), a[2:].hex(), "end"])
    add("record-and-header", "a record and the next header's first byte in one chunk",
        [(a + b[:1]).hex(), b[1:].hex(), "end"])
    add("empty-chunk", "an empty chunk changes nothing", ["", a.hex(), "", "end"])
    add("handshake-limit-exact", "a record of exactly 256 bytes before the switch", [hs_max.hex(), "end"])
    add("switch-then-big", "two handshake records, then a 300-byte record after the switch, all in one chunk",
        [(a + b + big).hex(), "end"], hs=2)
    add("switch-mixed-chunks", "the switch happens between records split over odd chunks",
        chunked(a + b + big + tiny, [5, 7, 3]) + ["end"], hs=2)
    add("switched-from-start", "limit already switched (handshake_records = 0)", [big.hex(), "end"], hs=0)
    add("max-record", "exactly max_record_bytes after the switch",
        [hdr_max.hex(), {"fill": 0x5a, "len": MAX_RECORD}, "end"], hs=0)
    add("err-zero-length", "length 0", ["00000000"])
    add("err-zero-after-record", "a record, then length 0 in the same chunk; the record stays delivered",
        [(a + b"\x00\x00\x00\x00").hex()])
    add("err-over-handshake-limit", "257 bytes before the switch is refused at the header",
        [hdr_over_hs.hex()])
    add("err-big-before-switch", "a 300-byte record while the handshake limit holds (no switch)",
        [(a + b + big).hex()])
    add("err-switch-one-late", "the switch after 3 records does not cover the third",
        [(a + b + big).hex()], hs=3)
    add("err-over-max", "max_record_bytes + 1 after the switch", [hdr_over_max.hex()], hs=0)
    add("err-huge-length", "0xFFFFFFFF: refused before any allocation", [hdr_huge.hex()], hs=0)
    add("err-eof-in-header", "the stream ends after 3 header bytes", [a[:3].hex(), "end"])
    add("err-eof-in-record", "the stream ends inside a record", [a[:20].hex(), "end"])
    add("err-eof-after-header", "the stream ends right after a header", [a[:4].hex(), "end"])
    add("err-after-end", "bytes after the stream ended", [a.hex(), "end", tiny.hex()])
    add("err-end-twice", "the end signalled twice", ["end", "end"])
    add("err-input-after-error", "input after an error fails again", ["00000000", a.hex(), "end"])
    return cases


def prologue_cases():
    out = []
    for cid, sid, o, p in [
        ("bulk", SID, oid(0x01), 1),
        ("media", SID, oid(0x02), 2),
        ("zeros", bytes(16), bytes(16), 1),
        ("ones", b"\xff" * 16, b"\xff" * 16, 2),
    ]:
        out.append({"id": cid, "control_session_id": sid.hex(), "offer_id": o.hex(), "purpose": p,
                    "prologue": channel_prologue(sid, o, p).hex()})
    for cid, sid, o, p, code in [
        ("session-15", SID[:15], oid(1), 1, "BAD_SESSION_ID"),
        ("session-17", SID + b"\x00", oid(1), 1, "BAD_SESSION_ID"),
        ("session-empty", b"", oid(1), 1, "BAD_SESSION_ID"),
        ("offer-15", SID, oid(1)[:15], 1, "BAD_OFFER_ID"),
        ("offer-17", SID, oid(1) + b"\x00", 1, "BAD_OFFER_ID"),
        ("purpose-0", SID, oid(1), 0, "UNKNOWN_PURPOSE"),
        ("purpose-3", SID, oid(1), 3, "UNKNOWN_PURPOSE"),
        ("purpose-255", SID, oid(1), 255, "UNKNOWN_PURPOSE"),
    ]:
        try:
            channel_prologue(sid, o, p)
            raise AssertionError(cid)
        except PrologueError as e:
            assert e.code == code
        out.append({"id": cid, "control_session_id": sid.hex(), "offer_id": o.hex(), "purpose": p, "error": code})
    return out


def book_scenarios():
    """Each op carries its inputs and the expected result; `draws` are the random offer ids, in order."""
    X, Y, Z = oid(0x11), oid(0x22), oid(0x33)

    def S(*ops):
        return list(ops)

    scen = {
        "open-bind-release": S(
            {"op": "start_session"},
            {"op": "open", "now": 1000, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "in_use"},
            {"op": "bind", "now": 2000, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "in_use"},
            {"op": "bind", "now": 2001, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "release", "offer_id": X},
            {"op": "in_use"},
            {"op": "bind", "now": 2002, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "release", "offer_id": X},
        ),
        "no-session": S(
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 1000, "draws": [X]},
            {"op": "bind", "now": 0, "channel_offer_id": X, "offer_id": X, "purpose": 1},
        ),
        "open-validation": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 0, "psm": 0x80, "valid_for_ms": 1000, "draws": []},
            {"op": "open", "now": 0, "purpose": 3, "psm": 0x80, "valid_for_ms": 1000, "draws": []},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x7F, "valid_for_ms": 1000, "draws": []},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x100, "valid_for_ms": 1000, "draws": []},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 0, "draws": []},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": MAX_VALID_MS + 1, "draws": []},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0xFF, "valid_for_ms": MAX_VALID_MS, "draws": [X]},
        ),
        "one-open-offer-per-purpose": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 5000, "draws": [X]},
            {"op": "open", "now": 1, "purpose": 1, "psm": 0x81, "valid_for_ms": 5000, "draws": [Y]},
            {"op": "open", "now": 2, "purpose": 2, "psm": 0x82, "valid_for_ms": 5000, "draws": [Y]},
            {"op": "bind", "now": 3, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "open", "now": 4, "purpose": 1, "psm": 0x83, "valid_for_ms": 5000, "draws": [Z]},
            {"op": "release", "offer_id": X},
            {"op": "open", "now": 5, "purpose": 1, "psm": 0x83, "valid_for_ms": 5000, "draws": [Z]},
        ),
        "expiry-boundary": S(
            {"op": "start_session"},
            {"op": "open", "now": 100, "purpose": 1, "psm": 0x80, "valid_for_ms": 1000, "draws": [X]},
            {"op": "expire", "now": 1099},
            {"op": "bind", "now": 1100, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "bind", "now": 1101, "channel_offer_id": X, "offer_id": X, "purpose": 1},
        ),
        "bind-just-in-time": S(
            {"op": "start_session"},
            {"op": "open", "now": 100, "purpose": 2, "psm": 0x80, "valid_for_ms": 1000, "draws": [X]},
            {"op": "bind", "now": 1099, "channel_offer_id": X, "offer_id": X, "purpose": 2},
            {"op": "expire", "now": 5000},
        ),
        "expire-sweep": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 1000, "draws": [X]},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0x81, "valid_for_ms": 3000, "draws": [Y]},
            {"op": "open", "now": 999, "purpose": 1, "psm": 0x82, "valid_for_ms": 1000, "draws": [Z]},
            {"op": "open", "now": 1000, "purpose": 1, "psm": 0x82, "valid_for_ms": 1000, "draws": [Z]},
            {"op": "expire", "now": 1000},
            {"op": "expire", "now": 2999},
            {"op": "expire", "now": 3000},
            {"op": "bind", "now": 3000, "channel_offer_id": Y, "offer_id": Y, "purpose": 2},
            {"op": "release", "offer_id": Y},
        ),
        "clock-regression": S(
            {"op": "start_session"},
            {"op": "open", "now": 5000, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "bind", "now": 4999, "channel_offer_id": X, "offer_id": X, "purpose": 1},
        ),
        "purpose-mismatch-consumes": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "bind", "now": 1, "channel_offer_id": X, "offer_id": X, "purpose": 2},
            {"op": "bind", "now": 2, "channel_offer_id": X, "offer_id": X, "purpose": 1},
        ),
        "offer-mismatch-consumes": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0x81, "valid_for_ms": 30000, "draws": [Y]},
            {"op": "bind", "now": 1, "channel_offer_id": X, "offer_id": Y, "purpose": 2},
            {"op": "bind", "now": 2, "channel_offer_id": Y, "offer_id": Y, "purpose": 2},
            {"op": "bind", "now": 3, "channel_offer_id": X, "offer_id": X, "purpose": 1},
        ),
        "unknown-offer": S(
            {"op": "start_session"},
            {"op": "bind", "now": 0, "channel_offer_id": Z, "offer_id": Z, "purpose": 1},
            {"op": "release", "offer_id": Z},
        ),
        "session-end-clears": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0x81, "valid_for_ms": 30000, "draws": [Y]},
            {"op": "bind", "now": 1, "channel_offer_id": Y, "offer_id": Y, "purpose": 2},
            {"op": "in_use"},
            {"op": "end_session"},
            {"op": "in_use"},
            {"op": "bind", "now": 2, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "start_session"},
            {"op": "bind", "now": 3, "channel_offer_id": X, "offer_id": X, "purpose": 1},
            {"op": "open", "now": 4, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
        ),
        "id-collision": S(
            {"op": "start_session"},
            {"op": "open", "now": 0, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [X]},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0x81, "valid_for_ms": 30000, "draws": [X, X, Y]},
            {"op": "release", "offer_id": Y},
            {"op": "open", "now": 0, "purpose": 2, "psm": 0x81, "valid_for_ms": 30000, "draws": [X, Y, X]},
        ),
    }
    out = []
    for cid, ops in scen.items():
        book = OfferBook()
        rows = []
        for op in ops:
            row = {k: (v.hex() if isinstance(v, bytes) else v) for k, v in op.items() if k != "draws"}
            if "draws" in op:
                row["draws"] = [d.hex() for d in op["draws"]]
            k = op["op"]
            if k == "start_session":
                book.start_session()
                row["expect"] = {}
            elif k == "end_session":
                row["expect"] = {"closed": [x.hex() for x in book.end_session()]}
            elif k == "open":
                row["expect"] = book.open(op["now"], op["purpose"], op["psm"], op["valid_for_ms"], list(op["draws"]))
            elif k == "bind":
                row["expect"] = book.bind(op["now"], op["channel_offer_id"], op["offer_id"], op["purpose"])
            elif k == "release":
                row["expect"] = {"released": book.release(op["offer_id"])}
            elif k == "expire":
                row["expect"] = {"expired": [x.hex() for x in book.expire(op["now"])]}
            elif k == "in_use":
                row["expect"] = {"in_use": book.in_use()}
            rows.append(row)
        out.append({"id": cid, "ops": rows})
    # Tracked-id eviction: bind refusals for ids beyond max_tracked_offers fall back to UNKNOWN_OFFER.
    book, rows = OfferBook(), [{"op": "start_session", "expect": {}}]
    book.start_session()
    ids = [bytes([0x40, i]) + pattern(14, 0xC0) for i in range(MAX_TRACKED + 1)]
    for i, x in enumerate(ids):
        rows.append({"op": "open", "now": i, "purpose": 1, "psm": 0x80, "valid_for_ms": 30000, "draws": [x.hex()],
                     "expect": book.open(i, 1, 0x80, 30000, [x])})
        rows.append({"op": "release", "offer_id": x.hex(), "expect": {"released": book.release(x)}})
    for x in (ids[0], ids[1], ids[-1]):
        rows.append({"op": "bind", "now": 100, "channel_offer_id": x.hex(), "offer_id": x.hex(), "purpose": 1,
                     "expect": book.bind(100, x, x, 1)})
    out.append({"id": "tracked-ids-bounded", "ops": rows})
    return out


def check_scenarios():
    X, Y = oid(0x51), oid(0x52)
    scen = {
        "receive-take": [
            {"op": "start_session"},
            {"op": "receive", "now": 10, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 30000},
            {"op": "in_use"},
            {"op": "take", "now": 20, "offer_id": X},
            {"op": "in_use"},
            {"op": "take", "now": 21, "offer_id": X},
            {"op": "release", "offer_id": X},
            {"op": "in_use"},
            {"op": "release", "offer_id": X},
            {"op": "receive", "now": 22, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 30000},
        ],
        "no-session": [
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "take", "now": 0, "offer_id": X},
        ],
        "validation": [
            {"op": "start_session"},
            {"op": "receive", "now": 0, "offer_id": X[:15], "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X + b"\x00", "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x7F, "purpose": 1, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x100, "purpose": 1, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 0, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 3, "valid_for_ms": 1000},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 0},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": MAX_VALID_MS + 1},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0xFF, "purpose": 2, "valid_for_ms": MAX_VALID_MS},
            {"op": "receive", "now": 1, "offer_id": X, "psm": 0xFF, "purpose": 2, "valid_for_ms": MAX_VALID_MS},
        ],
        "expiry-own-clock": [
            {"op": "start_session"},
            {"op": "receive", "now": 500, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "receive", "now": 500, "offer_id": Y, "psm": 0x81, "purpose": 2, "valid_for_ms": 1000},
            {"op": "take", "now": 1500, "offer_id": X},
            {"op": "take", "now": 1499, "offer_id": Y},
            {"op": "take", "now": 1501, "offer_id": X},
        ],
        "clock-regression": [
            {"op": "start_session"},
            {"op": "receive", "now": 500, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "take", "now": 499, "offer_id": X},
        ],
        "release-and-session-end": [
            {"op": "start_session"},
            {"op": "receive", "now": 0, "offer_id": X, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "release", "offer_id": X},
            {"op": "release", "offer_id": X},
            {"op": "take", "now": 1, "offer_id": X},
            {"op": "receive", "now": 1, "offer_id": Y, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
            {"op": "take", "now": 1, "offer_id": Y},
            {"op": "in_use"},
            {"op": "end_session"},
            {"op": "in_use"},
            {"op": "take", "now": 2, "offer_id": Y},
            {"op": "start_session"},
            {"op": "take", "now": 3, "offer_id": Y},
            {"op": "receive", "now": 3, "offer_id": Y, "psm": 0x80, "purpose": 1, "valid_for_ms": 1000},
        ],
    }
    out = []
    for cid, ops in scen.items():
        chk = OfferCheck()
        rows = []
        for op in ops:
            row = {k: (v.hex() if isinstance(v, bytes) else v) for k, v in op.items()}
            k = op["op"]
            if k == "start_session":
                chk.start_session()
                row["expect"] = {}
            elif k == "end_session":
                chk.end_session()
                row["expect"] = {}
            elif k == "receive":
                row["expect"] = chk.receive(op["now"], op["offer_id"], op["psm"], op["purpose"], op["valid_for_ms"])
            elif k == "take":
                row["expect"] = chk.take(op["now"], op["offer_id"])
            elif k == "release":
                row["expect"] = {"released": chk.release(op["offer_id"])}
            elif k == "in_use":
                row["expect"] = {"in_use": chk.in_use()}
            rows.append(row)
        out.append({"id": cid, "ops": rows})
    # Too many pending offers: max_tracked_offers are kept, the next is refused.
    chk, rows = OfferCheck(), [{"op": "start_session", "expect": {}}]
    chk.start_session()
    for i in range(MAX_TRACKED + 1):
        x = bytes([0x60, i]) + pattern(14, 0xD0)
        rows.append({"op": "receive", "now": i, "offer_id": x.hex(), "psm": 0x80, "purpose": 1,
                     "valid_for_ms": 30000, "expect": chk.receive(i, x, 0x80, 1, 30000)})
    out.append({"id": "too-many-pending", "ops": rows})
    return out


def self_check():
    """Random chunking equals one-shot decoding (a property the host tests repeat)."""
    import random
    rng = random.Random(0x5C)
    stream = b"".join(encode(pattern(rng.randint(1, HANDSHAKE_LIMIT), i), HANDSHAKE_LIMIT) for i in range(20))
    whole = run_decode([stream.hex(), "end"], None)
    for _ in range(200):
        cuts = sorted(rng.sample(range(1, len(stream)), rng.randint(1, 30)))
        parts = [stream[a:b].hex() for a, b in zip([0] + cuts, cuts + [len(stream)])]
        assert run_decode(parts + ["end"], None) == whole


def main() -> int:
    self_check()
    out = {
        "$comment": "Generated by packages/test-vectors/generator/gen_stream_framing_vectors.py from FRAMING.md "
                    "section 5 (LS1) and LINK.md section 5.3 (channel prologue, offers). Do not edit. Byte "
                    "patterns are synthetic. A byte string is hex, or {\"fill\": byte, \"len\": n} for a long "
                    "run of one byte. A decode step is a byte string or \"end\" (the stream ended).",
        "format": "stream-framing-v1",
        "max_channel_handshake_record_bytes": HANDSHAKE_LIMIT,
        "max_record_bytes": MAX_RECORD,
        "encode": encode_cases(),
        "decode": decode_cases(),
        "prologue": prologue_cases(),
        "offer_book": book_scenarios(),
        "offer_check": check_scenarios(),
    }
    text = json.dumps(out, indent=1, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not DEST.exists() or DEST.read_text() != text:
            print(f"{DEST.relative_to(ROOT)} is stale; run scripts/generate-vectors.sh", file=sys.stderr)
            return 1
        print(f"{DEST.relative_to(ROOT)} is up to date")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    print(f"wrote {DEST.relative_to(ROOT)} ({len(out['encode'])} encode, {len(out['decode'])} decode, "
          f"{len(out['prologue'])} prologue, {len(out['offer_book'])} offer book, "
          f"{len(out['offer_check'])} offer check cases)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
