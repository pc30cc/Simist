#!/usr/bin/env python3
"""Independent reference implementation of LF1 (packages/protocol/FRAMING.md) and
generator of cross-language test vectors.

Deterministic: uses a fixed-seed PRNG for synthetic record bytes only (test data, never
keys). Run via scripts/generate-vectors.sh; output is committed and must not be hand-edited.
"""
from __future__ import annotations

import json
import random
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
LF = CONSTANTS["link_framing"]
LIM = CONSTANTS["limits"]

VERSION = LF["version"]
FIRST_HDR = LF["first_header_bytes"]
CONT_HDR = LF["continuation_header_bytes"]
MIN_UNIT = LF["min_unit_bytes"]
F_FIRST = LF["flag_first"]
F_LAST = LF["flag_last"]
RESERVED = LF["reserved_flag_mask"]
CHANNELS = set(LF["channels"].values())
MAX_INDEX = LF["max_fragment_index"]

DEFAULT_LIMITS = {
    "max_record_bytes": LIM["max_record_bytes"],
    "max_reassembly_bytes": LIM["max_reassembly_bytes_per_peer"],
    "max_concurrent_incomplete": LIM["max_concurrent_incomplete_records"],
}


class FramingError(Exception):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def encode(channel: int, record_seq: int, record: bytes, max_unit_size: int,
           max_record_bytes: int = DEFAULT_LIMITS["max_record_bytes"]) -> list[bytes]:
    if channel not in CHANNELS:
        raise ValueError("channel")
    if not 0 <= record_seq <= 0xFFFF:
        raise ValueError("record_seq")
    if max_unit_size < MIN_UNIT:
        raise ValueError("max_unit_size")
    if not 1 <= len(record) <= max_record_bytes:
        raise ValueError("record length")
    units: list[bytes] = []
    pos = 0
    index = 0
    while pos < len(record):
        first = index == 0
        room = max_unit_size - (FIRST_HDR if first else CONT_HDR)
        chunk = record[pos:pos + room]
        pos += len(chunk)
        flags = (F_FIRST if first else 0) | (F_LAST if pos == len(record) else 0)
        if index > MAX_INDEX:
            raise ValueError("too many fragments")
        hdr = struct.pack(">BBHH", (VERSION << 4) | flags, channel, record_seq, index)
        if first:
            hdr += struct.pack(">I", len(record))
        units.append(hdr + chunk)
        index += 1
    return units


class Reassembler:
    def __init__(self, max_record_bytes: int, max_reassembly_bytes: int,
                 max_concurrent_incomplete: int):
        self.max_record = max_record_bytes
        self.max_budget = max_reassembly_bytes
        self.max_incomplete = max_concurrent_incomplete
        self.expected = {c: 0 for c in CHANNELS}
        self.partial: dict[int, dict] = {}
        self.failed = False

    def reserved(self) -> int:
        return sum(p["length"] for p in self.partial.values())

    def accept(self, unit: bytes):
        """Returns ("record", ch, seq, bytes) | ("pending",) | ("error", code)."""
        try:
            return self._accept(unit)
        except FramingError as e:
            self.failed = True
            self.partial.clear()
            return ("error", e.code)

    def _accept(self, u: bytes):
        if self.failed:
            raise FramingError("FAILED")
        if len(u) < CONT_HDR:
            raise FramingError("TRUNCATED_HEADER")
        vf, ch, seq, idx = struct.unpack(">BBHH", u[:6])
        if vf >> 4 != VERSION:
            raise FramingError("UNSUPPORTED_VERSION")
        flags = vf & 0x0F
        if flags & RESERVED:
            raise FramingError("RESERVED_FLAGS")
        if ch not in CHANNELS:
            raise FramingError("UNKNOWN_CHANNEL")
        first = bool(flags & F_FIRST)
        last = bool(flags & F_LAST)
        if first:
            if len(u) < FIRST_HDR:
                raise FramingError("TRUNCATED_HEADER")
            if idx != 0:
                raise FramingError("BAD_FRAGMENT_INDEX")
            if ch in self.partial:
                raise FramingError("INTERLEAVED_FIRST")
            if seq != self.expected[ch]:
                raise FramingError("UNEXPECTED_RECORD_SEQ")
            (length,) = struct.unpack(">I", u[6:10])
            data = u[10:]
            if length == 0:
                raise FramingError("EMPTY_RECORD")
            if length > self.max_record:
                raise FramingError("RECORD_TOO_LARGE")
            if len(data) == 0:
                raise FramingError("EMPTY_FRAGMENT")
            if len(data) > length:
                raise FramingError("LENGTH_OVERFLOW")
            if not last:
                if len(self.partial) >= self.max_incomplete:
                    raise FramingError("TOO_MANY_INCOMPLETE")
                if self.reserved() + length > self.max_budget:
                    raise FramingError("REASSEMBLY_BUDGET")
            received = len(data)
            if last != (received == length):
                raise FramingError("LENGTH_MISMATCH")
            if last:
                self.expected[ch] = (seq + 1) & 0xFFFF
                return ("record", ch, seq, bytes(data))
            self.partial[ch] = {"seq": seq, "length": length, "index": 0, "buf": bytearray(data)}
            return ("pending",)
        p = self.partial.get(ch)
        if p is None:
            raise FramingError("ORPHAN_CONTINUATION")
        if seq != p["seq"]:
            raise FramingError("UNEXPECTED_RECORD_SEQ")
        if idx != p["index"] + 1:
            raise FramingError("BAD_FRAGMENT_INDEX")
        data = u[6:]
        if len(data) == 0:
            raise FramingError("EMPTY_FRAGMENT")
        if len(p["buf"]) + len(data) > p["length"]:
            raise FramingError("LENGTH_OVERFLOW")
        p["buf"] += data
        p["index"] = idx
        complete = len(p["buf"]) == p["length"]
        if last != complete:
            raise FramingError("LENGTH_MISMATCH")
        if last:
            del self.partial[ch]
            self.expected[ch] = (seq + 1) & 0xFFFF
            return ("record", ch, seq, bytes(p["buf"]))
        return ("pending",)


def hx(b: bytes) -> str:
    return b.hex()


def unit(flags: int, ch: int, seq: int, idx: int, data: bytes, length: int | None = None,
         version: int = VERSION) -> bytes:
    hdr = struct.pack(">BBHH", (version << 4) | flags, ch, seq, idx)
    if length is not None:
        hdr += struct.pack(">I", length)
    return hdr + data


def main() -> int:
    rng = random.Random(0x5C0FFEE)  # synthetic test bytes only

    def rbytes(n: int) -> bytes:
        return bytes(rng.getrandbits(8) for _ in range(n))

    C, B, M = LF["channels"]["control"], LF["channels"]["bulk"], LF["channels"]["media"]
    cases: list[dict] = []

    # ---------- encode cases ----------
    enc_specs = [
        ("enc-single-1byte", C, 0, b"\x42", 11),
        ("enc-single-exact-fit", C, 7, rbytes(10), 20),
        ("enc-two-units", B, 1, rbytes(15), 20),
        ("enc-many-units-small-mtu", C, 65535, rbytes(100), 11),
        ("enc-ble-default-att-20", B, 3, rbytes(64), 20),
        ("enc-ble-mtu-185", C, 2, rbytes(1000), 182),
        ("enc-ble-mtu-517-max-record", B, 9, rbytes(LIM["max_record_bytes"]), 514),
    ]
    for cid, ch, seq, rec, mus in enc_specs:
        cases.append({"type": "encode", "id": cid, "channel": ch, "record_seq": seq,
                      "max_unit_size": mus, "record_hex": hx(rec),
                      "units_hex": [hx(x) for x in encode(ch, seq, rec, mus)]})

    # ---------- decode cases ----------
    def decode_case(cid: str, units: list[bytes], limits: dict | None = None,
                    note: str = "") -> None:
        lim = dict(DEFAULT_LIMITS)
        lim.update(limits or {})
        r = Reassembler(lim["max_record_bytes"], lim["max_reassembly_bytes"],
                        lim["max_concurrent_incomplete"])
        events = []
        for x in units:
            ev = r.accept(x)
            if ev[0] == "record":
                events.append({"record": {"channel": ev[1], "record_seq": ev[2], "hex": hx(ev[3])}})
            elif ev[0] == "pending":
                events.append({"pending": True})
            else:
                events.append({"error": ev[1]})
        c = {"type": "decode", "id": cid, "limits": lim, "units_hex": [hx(x) for x in units],
             "events": events}
        if note:
            c["note"] = note
        cases.append(c)

    r1 = rbytes(50)
    decode_case("dec-roundtrip-multi", encode(C, 0, r1, 20))
    decode_case("dec-two-records-seq", encode(C, 0, b"a", 11) + encode(C, 1, b"bc", 11))
    decode_case("dec-interleaved-channels",
                [encode(B, 0, rbytes(30), 20)[0], encode(C, 0, b"ctl", 20)[0]]
                + encode(B, 0, bytes(30), 20)[1:],
                note="bulk record pre-empted by a control record; bulk continuation bytes differ from its FIRST unit by construction, which is legal for LF1 (opaque data)")
    decode_case("dec-seq-increments",
                [unit(F_FIRST | F_LAST, C, s, 0, b"x", 1) for s in range(0, 3)],
                note="sequence starts at 0 and increments; 65535->0 wrap is covered by per-language unit tests")
    decode_case("err-truncated-header", [b"\x13\x01\x00"])
    decode_case("err-truncated-first-header", [unit(F_FIRST | F_LAST, C, 0, 0, b"")[:8]])
    decode_case("err-unsupported-version", [unit(F_FIRST | F_LAST, C, 0, 0, b"x", 1, version=2)])
    decode_case("err-reserved-flags", [unit(F_FIRST | F_LAST | 0x4, C, 0, 0, b"x", 1)])
    decode_case("err-unknown-channel-0", [unit(F_FIRST | F_LAST, 0, 0, 0, b"x", 1)])
    decode_case("err-unknown-channel-4", [unit(F_FIRST | F_LAST, 4, 0, 0, b"x", 1)])
    decode_case("err-first-nonzero-index", [unit(F_FIRST | F_LAST, C, 0, 1, b"x", 1)])
    decode_case("err-empty-record", [unit(F_FIRST | F_LAST, C, 0, 0, b"", 0)])
    decode_case("err-record-too-large",
                [unit(F_FIRST, C, 0, 0, b"x", LIM["max_record_bytes"] + 1)])
    decode_case("err-record-length-u32-max", [unit(F_FIRST, C, 0, 0, b"x", 0xFFFFFFFF)])
    decode_case("err-first-empty-fragment", [unit(F_FIRST, C, 0, 0, b"", 5)])
    decode_case("err-first-overflow", [unit(F_FIRST | F_LAST, C, 0, 0, b"abcdef", 3)])
    decode_case("err-first-last-short", [unit(F_FIRST | F_LAST, C, 0, 0, b"ab", 3)])
    decode_case("err-first-complete-without-last", [unit(F_FIRST, C, 0, 0, b"abc", 3)])
    decode_case("err-orphan-continuation", [unit(F_LAST, C, 0, 1, b"x")])
    decode_case("err-unexpected-seq-first", [unit(F_FIRST | F_LAST, C, 5, 0, b"x", 1)])
    decode_case("err-unexpected-seq-continuation",
                [unit(F_FIRST, C, 0, 0, b"ab", 4), unit(F_LAST, C, 1, 1, b"cd")])
    decode_case("err-fragment-gap",
                [unit(F_FIRST, C, 0, 0, b"ab", 6), unit(0, C, 0, 2, b"cd")])
    decode_case("err-fragment-repeat",
                [unit(F_FIRST, C, 0, 0, b"ab", 6), unit(0, C, 0, 1, b"cd"), unit(0, C, 0, 1, b"cd")])
    decode_case("err-continuation-empty",
                [unit(F_FIRST, C, 0, 0, b"ab", 4), unit(F_LAST, C, 0, 1, b"")])
    decode_case("err-continuation-overflow",
                [unit(F_FIRST, C, 0, 0, b"ab", 3), unit(F_LAST, C, 0, 1, b"cd")])
    decode_case("err-last-missing-bytes",
                [unit(F_FIRST, C, 0, 0, b"ab", 5), unit(F_LAST, C, 0, 1, b"cd")])
    decode_case("err-complete-without-last",
                [unit(F_FIRST, C, 0, 0, b"ab", 4), unit(0, C, 0, 1, b"cd")])
    decode_case("err-interleaved-first",
                [unit(F_FIRST, C, 0, 0, b"ab", 4), unit(F_FIRST | F_LAST, C, 1, 0, b"z", 1)])
    decode_case("err-too-many-incomplete",
                [unit(F_FIRST, C, 0, 0, b"a", 2), unit(F_FIRST, B, 0, 0, b"a", 2),
                 unit(F_FIRST, M, 0, 0, b"a", 2)],
                limits={"max_concurrent_incomplete": 2})
    decode_case("err-reassembly-budget",
                [unit(F_FIRST, C, 0, 0, b"a", 600), unit(F_FIRST, B, 0, 0, b"a", 500)],
                limits={"max_reassembly_bytes": 1000})
    decode_case("err-failed-is-sticky",
                [unit(F_FIRST | F_LAST, C, 0, 0, b"x", 1, version=3),
                 unit(F_FIRST | F_LAST, C, 0, 0, b"x", 1)])
    decode_case("ok-budget-exact",
                [unit(F_FIRST, C, 0, 0, b"a", 600), unit(F_FIRST, B, 0, 0, b"a", 400),
                 unit(F_LAST, C, 0, 1, rbytes(599)), unit(F_LAST, B, 0, 1, rbytes(399))],
                limits={"max_reassembly_bytes": 1000})

    out = {
        "$comment": "GENERATED by packages/test-vectors/generator/gen_link_framing_vectors.py — do not edit.",
        "spec": "packages/protocol/FRAMING.md",
        "link_framing_version": VERSION,
        "constants_version": CONSTANTS["constants_version"],
        "cases": cases,
    }
    dest = ROOT / "packages/test-vectors/framing/link-framing-v1.json"
    dest.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(out, indent=1, sort_keys=False) + "\n"
    if "--check" in sys.argv:
        if not dest.exists() or dest.read_text() != text:
            print(f"STALE: {dest} differs from generator output", file=sys.stderr)
            return 1
        print(f"OK: {dest} is up to date ({len(cases)} cases)")
        return 0
    dest.write_text(text)
    print(f"wrote {dest} ({len(cases)} cases)")
    # Self-check: every encode case decodes back to its record.
    for c in cases:
        if c["type"] == "encode":
            r = Reassembler(**{"max_record_bytes": DEFAULT_LIMITS["max_record_bytes"],
                               "max_reassembly_bytes": DEFAULT_LIMITS["max_reassembly_bytes"],
                               "max_concurrent_incomplete": DEFAULT_LIMITS["max_concurrent_incomplete"]})
            r.expected[c["channel"]] = c["record_seq"]
            evs = [r.accept(bytes.fromhex(u)) for u in c["units_hex"]]
            assert evs[-1][0] == "record" and evs[-1][3].hex() == c["record_hex"], c["id"]
            assert all(e[0] == "pending" for e in evs[:-1]), c["id"]
    print("self-check: all encode cases round-trip")
    return 0


if __name__ == "__main__":
    sys.exit(main())
