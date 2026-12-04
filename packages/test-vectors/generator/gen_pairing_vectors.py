#!/usr/bin/env python3
"""Independent reference implementation of PB1 (packages/protocol/PAIRING.md) and generator of the
cross-language golden vectors: payload encoding, decoding with its fail-closed rejections, the
PAIRING prologue binding and the confirmation code.

Deterministic, no randomness: the payloads are fixed byte patterns, never real keys. Run via
scripts/generate-vectors.sh; the output is committed and must not be hand-edited. `--check`
verifies the committed file is up to date.
"""
from __future__ import annotations

import base64
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
PB = CONSTANTS["pairing"]
DEST = ROOT / "packages/test-vectors/pairing/pairing-v1.json"

PREFIX = PB["text_prefix"]
FORMAT = PB["format"]
PAYLOAD = PB["payload_bytes"]
ATTEMPT = PB["attempt_id_bytes"]
KEY = PB["key_bytes"]
PSK = PB["psk_bytes"]
MAX_TEXT = PB["max_text_chars"]
MARKER = PB["prologue_marker"].encode("ascii")
NOISE_PROLOGUE = b"SimCompanion LK1 Noise v0"
PAIRING_MODE = 1
ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
assert PAYLOAD == 2 + ATTEMPT + KEY + PSK


def b32_encode(data: bytes) -> str:
    """RFC 4648 base32, upper case, no padding (written out, checked against the stdlib below)."""
    bits, value, out = 0, 0, []
    for byte in data:
        value = (value << 8) | byte
        bits += 8
        while bits >= 5:
            bits -= 5
            out.append(ALPHABET[(value >> bits) & 31])
    if bits:
        out.append(ALPHABET[(value << (5 - bits)) & 31])
    return "".join(out)


def b32_decode(text: str) -> bytes | None:
    """Strict decoding (PAIRING.md section 2, check 3): alphabet only, a length that ends on a whole
    byte, unused bits zero. None on any violation."""
    if len(text) % 8 in (1, 3, 6):
        return None
    bits, value, out = 0, 0, bytearray()
    for ch in text:
        i = ALPHABET.find(ch)
        if i < 0:
            return None
        value = (value << 5) | i
        bits += 5
        if bits >= 8:
            bits -= 8
            out.append((value >> bits) & 0xFF)
    if value & ((1 << bits) - 1):
        return None
    return bytes(out)


def payload(attempt: bytes, key: bytes, psk: bytes, fmt: int = FORMAT, flags: int = 0) -> bytes:
    return bytes([fmt, flags]) + attempt + key + psk


def encode(p: bytes) -> str:
    return PREFIX + b32_encode(p)


def decode(text: str) -> dict:
    """PAIRING.md section 2, checks in order."""
    if len(text) > MAX_TEXT:
        return {"result": "REJECTED", "reason": "TOO_LONG"}
    if not text.startswith(PREFIX):
        return {"result": "REJECTED", "reason": "BAD_PREFIX"}
    data = b32_decode(text[len(PREFIX):])
    if data is None:
        return {"result": "REJECTED", "reason": "BAD_ENCODING"}
    if len(data) < 1 or data[0] != FORMAT:
        return {"result": "REJECTED", "reason": "UNSUPPORTED_FORMAT"}
    if len(data) != PAYLOAD:
        return {"result": "REJECTED", "reason": "BAD_LENGTH"}
    if data[1] != 0:
        return {"result": "REJECTED", "reason": "RESERVED_FLAGS"}
    attempt, key, psk = data[2:2 + ATTEMPT], data[2 + ATTEMPT:2 + ATTEMPT + KEY], data[2 + ATTEMPT + KEY:]
    if key == bytes(KEY):
        return {"result": "REJECTED", "reason": "BAD_GATEWAY_KEY"}
    if psk == bytes(PSK):
        return {"result": "REJECTED", "reason": "WEAK_PSK"}
    return {"result": "OK", "format": data[0], "flags": data[1], "attempt_id": attempt.hex(),
            "gateway_static_public": key.hex(), "psk": psk.hex(), "prologue": prologue(data).hex()}


def prologue(data: bytes) -> bytes:
    """PAIRING.md section 5: Noise prologue || mode || "PB" || format || flags || attempt id."""
    return NOISE_PROLOGUE + bytes([PAIRING_MODE]) + MARKER + data[:2 + ATTEMPT]


def code(handshake_hash: bytes) -> str:
    """PAIRING.md section 6."""
    assert len(handshake_hash) == 32
    return "%06d" % (int.from_bytes(handshake_hash[16:20], "big") % 1_000_000)


def seq(start: int, n: int) -> bytes:
    return bytes((start + i) & 0xFF for i in range(n))


TYPICAL = payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK))
ALL_FF = payload(b"\xff" * ATTEMPT, b"\xff" * KEY, b"\xff" * PSK)
MIN_NONZERO = payload(bytes(ATTEMPT), bytes(KEY - 1) + b"\x01", bytes(PSK - 1) + b"\x01")
TYPICAL_TEXT = encode(TYPICAL)


def with_last(text: str, ch: str) -> str:
    return text[:-1] + ch


def build_encode_cases() -> list[tuple[str, str, bytes]]:
    return [
        ("typical", "sequential bytes in every field", TYPICAL),
        ("all-ff", "every byte 0xff", ALL_FF),
        ("min-nonzero", "attempt id all zero (allowed); key and PSK 0...01", MIN_NONZERO),
    ]


def build_decode_cases() -> list[tuple[str, str, str]]:
    body = TYPICAL_TEXT[len(PREFIX):]
    return [
        ("ok-typical", "the typical payload", TYPICAL_TEXT),
        ("ok-all-ff", "every byte 0xff", encode(ALL_FF)),
        ("ok-min-nonzero", "attempt id all zero is allowed", encode(MIN_NONZERO)),
        ("too-long", "257 characters", PREFIX + "A" * (MAX_TEXT + 1 - len(PREFIX))),
        ("max-length-not-too-long", "256 characters pass the length check (then fail the encoding)",
         PREFIX + "A" * (MAX_TEXT - len(PREFIX))),
        ("empty", "empty text", ""),
        ("prefix-lower-case", "prefix in lower case", "scpb:" + body),
        ("prefix-other", "another scheme", "SCPA:" + body),
        ("prefix-without-colon", "prefix without the colon", "SCPB" + body),
        ("leading-space", "a space before the prefix", " " + TYPICAL_TEXT),
        ("prefix-only", "no payload: zero bytes, no format byte", PREFIX),
        ("body-lower-case", "base32 in lower case", PREFIX + body.lower()),
        ("padding", "with '=' padding", TYPICAL_TEXT + "==="),
        ("trailing-newline", "a newline after the text", TYPICAL_TEXT + "\n"),
        ("digit-one", "'1' is not base32", with_last(TYPICAL_TEXT[:-1], "1") + TYPICAL_TEXT[-1]),
        ("digit-eight", "'8' is not base32", PREFIX + "8" + body[1:]),
        ("non-ascii", "a non-ASCII letter", PREFIX + "É" + body[1:]),
        ("length-mod-8-is-6", "118 characters cannot end on a whole byte", PREFIX + body[:-1]),
        ("length-mod-8-is-1", "one character", PREFIX + "B"),
        ("nonzero-unused-bits", "the last character's 3 unused bits are not zero",
         with_last(TYPICAL_TEXT, ALPHABET[ALPHABET.index(TYPICAL_TEXT[-1]) | 1])),
        ("format-0", "format byte 0", encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK), fmt=0))),
        ("format-2", "format byte 2, same length", encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK), fmt=2))),
        ("format-2-longer", "format 2 is reported before the length",
         encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK), fmt=2) + b"\x00\x00\x00\x00\x00\x00")),
        ("one-byte", "only the format byte", encode(bytes([FORMAT]))),
        ("73-bytes", "one byte short", encode(TYPICAL[:-1])),
        ("75-bytes", "one byte too many", encode(TYPICAL + b"\x00")),
        ("flags-1", "flags bit 0 set", encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK), flags=1))),
        ("flags-80", "flags bit 7 set", encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), seq(0x40, PSK), flags=0x80))),
        ("zero-key", "all-zero gateway key", encode(payload(seq(1, ATTEMPT), bytes(KEY), seq(0x40, PSK)))),
        ("zero-key-and-psk", "the key is checked before the PSK", encode(payload(seq(1, ATTEMPT), bytes(KEY), bytes(PSK)))),
        ("zero-psk", "all-zero PSK", encode(payload(seq(1, ATTEMPT), seq(0x20, KEY), bytes(PSK)))),
    ]


def build_code_cases() -> list[tuple[str, bytes]]:
    def h(b16_19: bytes, fill: int = 0xAA) -> bytes:
        return bytes([fill]) * 16 + b16_19 + bytes([fill]) * 12
    return [
        ("zero", h(b"\x00\x00\x00\x00")),
        ("u32-max", h(b"\xff\xff\xff\xff")),
        ("999999", h(bytes.fromhex("000f423f"))),
        ("1000000-wraps", h(bytes.fromhex("000f4240"))),
        ("leading-zeros", h(bytes.fromhex("00000007"))),
        ("sequential-hash", seq(0, 32)),
        ("other-bytes-ignored", h(bytes.fromhex("000f423f"), fill=0x55)),
    ]


# Hand-written expectations (independent of `decode` and `code`).
EXPECT_DECODE = {
    "ok-typical": "OK", "ok-all-ff": "OK", "ok-min-nonzero": "OK",
    "too-long": "TOO_LONG", "max-length-not-too-long": "BAD_ENCODING",
    "empty": "BAD_PREFIX", "prefix-lower-case": "BAD_PREFIX", "prefix-other": "BAD_PREFIX",
    "prefix-without-colon": "BAD_PREFIX", "leading-space": "BAD_PREFIX",
    "prefix-only": "UNSUPPORTED_FORMAT", "body-lower-case": "BAD_ENCODING", "padding": "BAD_ENCODING",
    "trailing-newline": "BAD_ENCODING", "digit-one": "BAD_ENCODING", "digit-eight": "BAD_ENCODING",
    "non-ascii": "BAD_ENCODING", "length-mod-8-is-6": "BAD_ENCODING", "length-mod-8-is-1": "BAD_ENCODING",
    "nonzero-unused-bits": "BAD_ENCODING", "format-0": "UNSUPPORTED_FORMAT", "format-2": "UNSUPPORTED_FORMAT",
    "format-2-longer": "UNSUPPORTED_FORMAT", "one-byte": "BAD_LENGTH", "73-bytes": "BAD_LENGTH",
    "75-bytes": "BAD_LENGTH", "flags-1": "RESERVED_FLAGS", "flags-80": "RESERVED_FLAGS",
    "zero-key": "BAD_GATEWAY_KEY", "zero-key-and-psk": "BAD_GATEWAY_KEY", "zero-psk": "WEAK_PSK",
}
EXPECT_CODE = {
    "zero": "000000", "u32-max": "967295", "999999": "999999", "1000000-wraps": "000000",
    "leading-zeros": "000007", "sequential-hash": "554195", "other-bytes-ignored": "999999",
}


def main() -> int:
    errors = []
    encode_cases = []
    for cid, desc, p in build_encode_cases():
        text = encode(p)
        if text != PREFIX + base64.b32encode(p).decode().rstrip("="):
            errors.append(f"{cid}: encoder differs from the stdlib")
        if len(text) != len(PREFIX) + 119:
            errors.append(f"{cid}: text length {len(text)}")
        encode_cases.append({"id": cid, "description": desc, "format": p[0], "flags": p[1],
                             "attempt_id": p[2:2 + ATTEMPT].hex(), "gateway_static_public": p[2 + ATTEMPT:2 + ATTEMPT + KEY].hex(),
                             "psk": p[2 + ATTEMPT + KEY:].hex(), "text": text, "prologue": prologue(p).hex()})
    decode_cases = []
    for cid, desc, text in build_decode_cases():
        got = decode(text)
        want = EXPECT_DECODE[cid]
        if (got["result"] if got["result"] == "OK" else got["reason"]) != want:
            errors.append(f"{cid}: reference gives {got}, expected {want}")
        if got["result"] == "OK" and encode(bytes.fromhex("%02x%02x" % (got["format"], got["flags"]) + got["attempt_id"]
                                                         + got["gateway_static_public"] + got["psk"])) != text:
            errors.append(f"{cid}: not canonical")
        decode_cases.append({"id": cid, "description": desc, "text": text, "expect": got})
    if set(EXPECT_DECODE) != {c["id"] for c in decode_cases}:
        errors.append("EXPECT_DECODE does not match the cases")
    if {c["expect"].get("reason") for c in decode_cases} - {None} != set(PB["rejections"]):
        errors.append("not every rejection has a vector")
    code_cases = []
    for cid, hh in build_code_cases():
        got = code(hh)
        if got != EXPECT_CODE[cid]:
            errors.append(f"{cid}: code {got}, expected {EXPECT_CODE[cid]}")
        code_cases.append({"id": cid, "handshake_hash": hh.hex(), "code": got})
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    out = {
        "$comment": "Generated by packages/test-vectors/generator/gen_pairing_vectors.py from PAIRING.md (PB1). "
                    "Do not edit. The byte patterns are synthetic, never real keys or PSKs.",
        "format": "pairing-v1",
        "text_prefix": PREFIX,
        "payload_bytes": PAYLOAD,
        "encode": encode_cases,
        "decode": decode_cases,
        "confirmation_code": code_cases,
    }
    text = json.dumps(out, indent=1, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not DEST.exists() or DEST.read_text() != text:
            print(f"{DEST.relative_to(ROOT)} is stale; run scripts/generate-vectors.sh", file=sys.stderr)
            return 1
        print(f"{DEST.relative_to(ROOT)} up to date ({len(encode_cases)} encode, {len(decode_cases)} decode, "
              f"{len(code_cases)} code cases)")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    print(f"wrote {DEST.relative_to(ROOT)} ({len(encode_cases)} encode, {len(decode_cases)} decode, "
          f"{len(code_cases)} code cases)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
