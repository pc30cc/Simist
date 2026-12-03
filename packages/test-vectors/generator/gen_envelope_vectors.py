#!/usr/bin/env python3
"""Independent reference implementation of EV1 envelope validation
(packages/protocol/ENVELOPE.md) and generator of cross-language vectors.

Deliberately uses NO protobuf runtime: the wire encoder/decoder below is hand-written from
the proto3 encoding rules so that it cannot share bugs with the Kotlin/Swift runtimes.
Every case declares its expected outcome; the generator fails unless this reference
reproduces it. Synthetic data only (no real identifiers). Do not hand-edit the output.
"""
from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
LIM = CONSTANTS["limits"]
REJECTIONS = CONSTANTS["envelope_rejections"]
DEST = ROOT / "packages/test-vectors/envelope/envelope-v1.json"

U64 = (1 << 64) - 1

# ---- enum values (must match envelope.proto; the Kotlin/Swift parity tests check the proto) ----
CH_CONTROL, CH_BULK, CH_MEDIA = 1, 2, 3
DIR_G2C, DIR_C2G = 1, 2
ROLE_GATEWAY, ROLE_COMPANION = 1, 2
KNOWN = {
    "channel": {1, 2, 3},
    "direction": {1, 2},
    "role": {1, 2},
    "close_reason": {1, 2, 3, 4},
    "capability_id": set(range(1, 24)),
    "capability_state": set(range(1, 8)),
    "error_code": set(range(1, 13)),
    "error_category": set(range(1, 7)),
    "recovery_action": set(range(1, 9)),
    "service_state": {1, 2, 3, 4},
}
BODY_FIELDS = {20: "hello", 21: "capabilities", 22: "ready", 23: "heartbeat", 24: "close",
               25: "revoke", 30: "ping", 31: "pong", 40: "error", 50: "device_status"}
ROLE_NAMES = {ROLE_GATEWAY: "ANDROID_GATEWAY", ROLE_COMPANION: "IOS_COMPANION"}


# =========================== proto3 wire encoding (hand-written) ===========================

def varint(n: int) -> bytes:
    assert 0 <= n <= U64
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def tag(field: int, wire: int) -> bytes:
    return varint((field << 3) | wire)


def f_varint(field: int, v: int, present: bool = False) -> bytes:
    """Implicit-presence scalar: omitted when 0 unless `present` (proto3 `optional`)."""
    return tag(field, 0) + varint(v) if (v or present) else b""


def f_bytes(field: int, v: bytes | str, present: bool = False) -> bytes:
    if isinstance(v, str):
        v = v.encode("utf-8")
    return tag(field, 2) + varint(len(v)) + v if (v or present) else b""


def f_msg(field: int, body: bytes) -> bytes:
    return tag(field, 2) + varint(len(body)) + body  # message fields are always emitted


# ---------------------------------- message builders ----------------------------------

SID = bytes.fromhex("5c0f7e0e5c0f7e0e00112233445566ff")  # synthetic session id
OTHER_SID = bytes.fromhex("5c0f7e0e5c0f7e0e00112233445566fe")


def mid(n: int) -> bytes:
    """Synthetic, recognisable 16-byte message id."""
    return bytes([0xA0, 0xA1]) + n.to_bytes(14, "big")


def envelope(*, major=1, minor=0, message_id=None, correlation_id=b"", session_id=SID,
             direction=DIR_G2C, channel=CH_CONTROL, sequence=1, operation_id=b"",
             sent_session_ms=0, ttl_ms=0, body: tuple[int, bytes] | None = None,
             extra: bytes = b"") -> bytes:
    if message_id is None:
        message_id = mid(sequence & 0xFFFF)
    out = (f_varint(1, major) + f_varint(2, minor) + f_bytes(3, message_id)
           + f_bytes(4, correlation_id) + f_bytes(5, session_id) + f_varint(6, direction)
           + f_varint(7, channel) + f_varint(8, sequence) + f_bytes(9, operation_id)
           + f_varint(10, sent_session_ms) + f_varint(11, ttl_ms))
    if body is not None:
        out += f_msg(body[0], body[1])
    return out + extra


def hello(role=ROLE_GATEWAY, min_major=1, max_major=1, max_minor=0, app_version="0.0.1 (1)",
          max_record_bytes=LIM["max_record_bytes"]):
    return (20, f_varint(1, role) + f_varint(2, min_major) + f_varint(3, max_major)
            + f_varint(4, max_minor) + f_bytes(5, app_version) + f_varint(6, max_record_bytes))


def report(cid, state, prereqs=()):
    return f_varint(1, cid) + f_varint(2, state) + b"".join(f_bytes(3, p, present=True) for p in prereqs)


def capabilities(*reports):
    return (21, b"".join(f_msg(1, r) for r in reports))


def ready():
    return (22, b"")


def heartbeat(ms=0):
    return (23, f_varint(1, ms))


def close(reason=1):
    return (24, f_varint(1, reason))


def revoke():
    return (25, b"")


def ping(nonce=b"\x01\x02\x03\x04"):
    return (30, f_bytes(1, nonce))


def pong(nonce=b"\x01\x02\x03\x04"):
    return (31, f_bytes(1, nonce))


def error(code=7, category=5, retryable=False, operation_id=b"", key="error.outcome_unknown",
          action=7, diagnostic_id=""):
    return (40, f_varint(1, code) + f_varint(2, category) + f_varint(3, int(retryable))
            + f_bytes(4, operation_id) + f_bytes(5, key) + f_varint(6, action)
            + f_bytes(7, diagnostic_id))


def sim(ref, label="", state=1):
    return f_bytes(1, ref) + f_bytes(2, label) + f_varint(3, state)


def device_status(battery=None, charging=None, sims=()):
    out = b""
    if battery is not None:
        out += f_varint(1, battery, present=True)
    if charging is not None:
        out += f_varint(2, int(charging), present=True)
    out += b"".join(f_msg(3, s) for s in sims)
    return (50, out)


# =========================== proto3 wire decoding (hand-written) ===========================

class Malformed(Exception):
    pass


def read_varint(buf: bytes, pos: int) -> tuple[int, int]:
    result = 0
    for i in range(10):
        if pos >= len(buf):
            raise Malformed("truncated varint")
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << (7 * i)
        if not b & 0x80:
            return result & U64, pos
    raise Malformed("varint too long")


def parse_fields(buf: bytes) -> list[tuple[int, int, object]]:
    fields, pos = [], 0
    while pos < len(buf):
        key, pos = read_varint(buf, pos)
        fn, wt = key >> 3, key & 7
        if fn == 0:
            raise Malformed("field number 0")
        if wt == 0:
            v, pos = read_varint(buf, pos)
        elif wt == 1:
            if pos + 8 > len(buf):
                raise Malformed("truncated fixed64")
            v, pos = buf[pos:pos + 8], pos + 8
        elif wt == 2:
            n, pos = read_varint(buf, pos)
            if n > len(buf) - pos:
                raise Malformed("truncated length-delimited")
            v, pos = buf[pos:pos + n], pos + n
        elif wt == 5:
            if pos + 4 > len(buf):
                raise Malformed("truncated fixed32")
            v, pos = buf[pos:pos + 4], pos + 4
        else:
            # Groups (3/4) are not used by this schema and are excluded from the vectors.
            raise Malformed(f"wire type {wt}")
        fields.append((fn, wt, v))
    return fields


# Schema: field -> (name, kind, repeated). Kinds: u32/u64/bool/enum (varint), bytes, string,
# or a nested message name. Unknown field numbers are skipped (proto3).
SCHEMA = {
    "Envelope": {1: ("protocol_major", "u32", False), 2: ("protocol_minor", "u32", False),
                 3: ("message_id", "bytes", False), 4: ("correlation_id", "bytes", False),
                 5: ("session_id", "bytes", False), 6: ("direction", "enum", False),
                 7: ("channel", "enum", False), 8: ("sequence", "u64", False),
                 9: ("operation_id", "bytes", False), 10: ("sent_session_ms", "u64", False),
                 11: ("ttl_ms", "u32", False),
                 20: ("hello", "Hello", False), 21: ("capabilities", "Capabilities", False),
                 22: ("ready", "Empty", False), 23: ("heartbeat", "Heartbeat", False),
                 24: ("close", "Close", False), 25: ("revoke", "Empty", False),
                 30: ("ping", "Nonce", False), 31: ("pong", "Nonce", False),
                 40: ("error", "ErrorReport", False), 50: ("device_status", "DeviceStatus", False)},
    "Hello": {1: ("role", "enum", False), 2: ("min_protocol_major", "u32", False),
              3: ("max_protocol_major", "u32", False), 4: ("max_protocol_minor", "u32", False),
              5: ("app_version", "string", False), 6: ("max_record_bytes", "u32", False)},
    "Capabilities": {1: ("reports", "CapabilityReport", True)},
    "CapabilityReport": {1: ("id", "enum", False), 2: ("state", "enum", False),
                         3: ("missing_prerequisites", "string", True)},
    "Empty": {},
    "Heartbeat": {1: ("sent_session_ms", "u64", False)},
    "Close": {1: ("reason", "enum", False)},
    "Nonce": {1: ("nonce", "bytes", False)},
    "ErrorReport": {1: ("code", "enum", False), 2: ("category", "enum", False),
                    3: ("retryable", "bool", False), 4: ("operation_id", "bytes", False),
                    5: ("safe_user_message_key", "string", False),
                    6: ("recovery_action", "enum", False), 7: ("diagnostic_id", "string", False)},
    "DeviceStatus": {1: ("battery_percent", "u32", False), 2: ("charging", "bool", False),
                     3: ("sims", "SimStatus", True)},
    "SimStatus": {1: ("sim_ref", "bytes", False), 2: ("user_label", "string", False),
                  3: ("service_state", "enum", False)},
}
DEFAULTS = {"u32": 0, "u64": 0, "bool": False, "enum": 0, "bytes": b"", "string": ""}


def decode(buf: bytes, msg: str = "Envelope") -> dict:
    """Returns a dict with defaults filled and `_present` (field names seen). The Envelope
    oneof is reported as `_body` (name of the last body field seen, or None)."""
    schema = SCHEMA[msg]
    out: dict = {"_present": set()}
    for _, (name, kind, rep) in schema.items():
        out[name] = [] if rep else (None if kind not in DEFAULTS else DEFAULTS[kind])
    body = None
    for fn, wt, v in parse_fields(buf):
        if fn not in schema:
            continue  # unknown field (e.g. newer minor): ignored
        name, kind, rep = schema[fn]
        expected_wt = 0 if kind in ("u32", "u64", "bool", "enum") else 2
        if wt != expected_wt:
            raise Malformed("wire type mismatch (not used in vectors)")
        if kind in ("u32", "u64", "enum", "bool"):
            val = v & 0xFFFFFFFF if kind in ("u32", "enum") else v
            val = bool(val) if kind == "bool" else val
        elif kind == "bytes":
            val = bytes(v)
        elif kind == "string":
            try:
                val = bytes(v).decode("utf-8")
            except UnicodeDecodeError as e:
                raise Malformed("invalid UTF-8") from e
        else:
            val = decode(bytes(v), kind)
        if rep:
            out[name].append(val)
        else:
            out[name] = val
        out["_present"].add(name)
        if msg == "Envelope" and fn in BODY_FIELDS:
            body = name
    if msg == "Envelope":
        out["_body"] = body
    return out


# =============================== EV1 reference validator ===============================

PREREQ_RE = re.compile(r"[A-Za-z0-9_:.\-]+")
KEY_RE = re.compile(r"[a-z0-9_.]+")
DIAG_RE = re.compile(r"[A-Za-z0-9_\-]*")


def has_control(s: str) -> bool:
    return any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in s)


class Receiver:
    def __init__(self, local_role: int, session_id: bytes, last_sequence: int = 0):
        self.local_role = local_role
        self.session_id = session_id
        self.last_sequence = last_sequence
        self.failed = False

    def _fatal(self, reason):
        self.failed = True
        return {"outcome": "REJECT_FATAL", "reason": reason}

    def accept(self, arrival_channel: int, payload: bytes) -> dict:
        if self.failed:
            return {"outcome": "REJECT_FATAL", "reason": "FAILED"}
        if len(payload) > LIM["max_logical_payload_bytes"]:
            return self._fatal("PAYLOAD_TOO_LARGE")
        try:
            e = decode(payload)
        except Malformed:
            return self._fatal("MALFORMED_ENCODING")
        if e["protocol_major"] != CONSTANTS["protocol"]["major"]:
            return self._fatal("PROTOCOL_MAJOR_UNSUPPORTED")
        if len(e["message_id"]) != LIM["message_id_bytes"]:
            return self._fatal("BAD_MESSAGE_ID")
        if len(e["correlation_id"]) not in (0, LIM["message_id_bytes"]):
            return self._fatal("BAD_CORRELATION_ID")
        if e["session_id"] != self.session_id:
            return self._fatal("SESSION_MISMATCH")
        inbound = DIR_G2C if self.local_role == ROLE_COMPANION else DIR_C2G
        if e["direction"] != inbound:
            return self._fatal("BAD_DIRECTION")
        if e["channel"] not in KNOWN["channel"] or e["channel"] != arrival_channel:
            return self._fatal("BAD_CHANNEL")
        if e["sequence"] == 0 or e["sequence"] <= self.last_sequence:
            return self._fatal("SEQUENCE_REPLAY")
        if len(e["operation_id"]) not in (0, LIM["operation_id_bytes"]):
            return self._fatal("BAD_OPERATION_ID")
        self.last_sequence = e["sequence"]
        body = e["_body"]
        if body is None:
            return {"outcome": "REJECT_MESSAGE", "reason": "MISSING_BODY", "field": ""}
        if e["channel"] != CH_CONTROL or (body == "device_status" and e["direction"] != DIR_G2C):
            return {"outcome": "REJECT_MESSAGE", "reason": "BODY_NOT_ALLOWED", "field": ""}
        field = self._body_violation(body, e[body], e)
        if field:
            return {"outcome": "REJECT_MESSAGE", "reason": "INVALID_BODY", "field": field}
        return {"outcome": "ACCEPT", "body": body}

    def _body_violation(self, name: str, b: dict, e: dict) -> str | None:
        sender_role = ROLE_GATEWAY if self.local_role == ROLE_COMPANION else ROLE_COMPANION
        if name == "hello":
            if b["role"] != sender_role:
                return "hello.role"
            if not 1 <= b["min_protocol_major"] <= b["max_protocol_major"]:
                return "hello.min_protocol_major"
            v = b["app_version"]
            if not 1 <= len(v) <= LIM["max_app_version_chars"] or has_control(v):
                return "hello.app_version"
            if not LIM["min_peer_max_record_bytes"] <= b["max_record_bytes"] <= LIM["max_record_bytes"]:
                return "hello.max_record_bytes"
        elif name == "capabilities":
            reports = b["reports"]
            if len(reports) > LIM["max_capability_reports"]:
                return "capabilities.reports"
            seen = set()
            for r in reports:
                if r["id"] not in KNOWN["capability_id"] or r["id"] in seen:
                    return "capabilities.reports.id"
                seen.add(r["id"])
                if r["state"] not in KNOWN["capability_state"]:
                    return "capabilities.reports.state"
                p = r["missing_prerequisites"]
                if len(p) > LIM["max_capability_prerequisites"] or any(
                        not 1 <= len(k) <= LIM["max_prerequisite_key_chars"] or not PREREQ_RE.fullmatch(k)
                        for k in p):
                    return "capabilities.reports.missing_prerequisites"
        elif name == "close":
            if b["reason"] not in KNOWN["close_reason"]:
                return "close.reason"
        elif name in ("ping", "pong"):
            if not 1 <= len(b["nonce"]) <= LIM["max_ping_nonce_bytes"]:
                return f"{name}.nonce"
            if name == "pong" and not e["correlation_id"]:
                return "pong.correlation_id"
        elif name == "error":
            if b["code"] not in KNOWN["error_code"]:
                return "error.code"
            if b["category"] not in KNOWN["error_category"]:
                return "error.category"
            if len(b["operation_id"]) not in (0, LIM["operation_id_bytes"]):
                return "error.operation_id"
            k = b["safe_user_message_key"]
            if not 1 <= len(k) <= LIM["max_user_message_key_chars"] or not KEY_RE.fullmatch(k):
                return "error.safe_user_message_key"
            if b["recovery_action"] not in KNOWN["recovery_action"]:
                return "error.recovery_action"
            d = b["diagnostic_id"]
            if len(d) > LIM["max_diagnostic_id_chars"] or not DIAG_RE.fullmatch(d):
                return "error.diagnostic_id"
        elif name == "device_status":
            if "battery_percent" in b["_present"] and b["battery_percent"] > 100:
                return "device_status.battery_percent"
            if len(b["sims"]) > LIM["max_sims"]:
                return "device_status.sims"
            refs = set()
            for s in b["sims"]:
                r = s["sim_ref"]
                if not LIM["min_sim_ref_bytes"] <= len(r) <= LIM["max_sim_ref_bytes"] or r in refs:
                    return "device_status.sims.sim_ref"
                refs.add(r)
                lbl = s["user_label"]
                if len(lbl) > LIM["max_sim_label_chars"] or has_control(lbl):
                    return "device_status.sims.user_label"
                if s["service_state"] not in KNOWN["service_state"]:
                    return "device_status.sims.service_state"
        return None


# ===================================== vector cases =====================================

def ACCEPT(body, canonical=True):
    return {"outcome": "ACCEPT", "body": body, "canonical": canonical}


def FATAL(reason):
    assert reason in REJECTIONS
    return {"outcome": "REJECT_FATAL", "reason": reason}


def MESSAGE(reason, field=""):
    assert reason in REJECTIONS
    return {"outcome": "REJECT_MESSAGE", "reason": reason, "field": field}


def build_cases() -> list[dict]:
    cases: list[dict] = []

    def case(name, description, steps, local_role=ROLE_COMPANION, last_sequence=0):
        cases.append({"name": name, "description": description,
                      "local_role": ROLE_NAMES[local_role], "session_id_hex": SID.hex(),
                      "initial_last_sequence": str(last_sequence),
                      "steps": [{"arrival_channel": ch, "payload_hex": p.hex(), "expect": ex}
                                for ch, p, ex in steps]})

    def one(name, description, payload, expect, local_role=ROLE_COMPANION, arrival=CH_CONTROL,
            last_sequence=0):
        case(name, description, [(arrival, payload, expect)], local_role, last_sequence)

    G = dict(direction=DIR_G2C)              # gateway -> companion (receiver: companion)
    C = dict(direction=DIR_C2G)              # companion -> gateway (receiver: gateway)

    # ------------------------------- accepted -------------------------------
    one("acc-hello-from-gateway", "Gateway hello at the companion", envelope(**G, body=hello()), ACCEPT("hello"))
    one("acc-hello-from-companion", "Companion hello at the gateway",
        envelope(**C, body=hello(role=ROLE_COMPANION)), ACCEPT("hello"), local_role=ROLE_GATEWAY)
    one("acc-hello-bounds", "min record bytes, version range 1..3, 64-code-point Persian+emoji version",
        envelope(**G, body=hello(max_major=3, max_minor=9, max_record_bytes=LIM["min_peer_max_record_bytes"],
                                 app_version="نسخه ۱ " + "\U0001F44D‍" * 4 + "x" * 49)), ACCEPT("hello"))
    one("acc-capabilities", "Reports with prerequisite keys",
        envelope(**G, body=capabilities(report(13, 2, ["permission_reserved_for_system:CAPTURE_AUDIO_OUTPUT"]),
                                        report(1, 6), report(5, 3, ["a", "b.c-d", "x" * 64])
                                        )), ACCEPT("capabilities"))
    one("acc-capabilities-empty", "No reports", envelope(**G, body=capabilities()), ACCEPT("capabilities"))
    one("acc-capabilities-max", "All 23 known ids, 8 prerequisite keys each",
        envelope(**G, body=capabilities(*[report(i, 1, ["k"] * 8) for i in range(1, 24)])), ACCEPT("capabilities"))
    one("acc-ready", "Empty body", envelope(**G, body=ready()), ACCEPT("ready"))
    one("acc-heartbeat", "Heartbeat", envelope(**G, body=heartbeat(123456)), ACCEPT("heartbeat"))
    one("acc-close", "Close", envelope(**G, body=close(4)), ACCEPT("close"))
    one("acc-revoke", "Revoke", envelope(**G, body=revoke()), ACCEPT("revoke"))
    one("acc-ping-max-nonce", "32-byte nonce", envelope(**G, body=ping(bytes(range(32)))), ACCEPT("ping"))
    one("acc-pong", "Pong answers a ping", envelope(**G, correlation_id=mid(900), body=pong()), ACCEPT("pong"))
    one("acc-error-full", "Every error field set",
        envelope(**G, correlation_id=mid(901), operation_id=bytes(range(16)),
                 body=error(code=12, category=2, retryable=True, operation_id=bytes(range(16)),
                            key="error.protocol.malformed", action=6, diagnostic_id="D-" + "a" * 62)),
        ACCEPT("error"))
    one("acc-device-status", "Battery 0 present, two SIMs, Persian label of 32 code points",
        envelope(**G, body=device_status(battery=0, charging=False,
                                         sims=[sim(bytes(8), "سیم ۱", 1), sim(bytes([1] * 16), "ب" * 32, 3)])),
        ACCEPT("device_status"))
    one("acc-device-status-unknown-battery", "Battery absent (unknown)",
        envelope(**G, body=device_status(sims=[sim(b"\x09" * 12)])), ACCEPT("device_status"))
    one("acc-newer-minor-unknown-fields", "minor 7 plus unknown envelope/body fields are ignored",
        envelope(**G, minor=7, body=(23, f_varint(1, 5) + f_varint(9, 1)), extra=f_bytes(99, b"future")),
        ACCEPT("heartbeat", canonical=False))
    one("acc-sequence-gap", "Gaps are allowed; only increase is required",
        envelope(**G, sequence=9, body=ready()), ACCEPT("ready"), last_sequence=5)
    one("acc-sequence-u64-max", "Unsigned 64-bit comparison at the top of the range",
        envelope(**G, sequence=U64, body=ready()), ACCEPT("ready"), last_sequence=U64 - 1)
    one("acc-freshness-fields-not-validated", "sent_session_ms/ttl_ms are carried, not checked in EV1",
        envelope(**G, sent_session_ms=U64, ttl_ms=0xFFFFFFFF, body=ready()), ACCEPT("ready"))
    one("acc-ping-at-gateway", "Gateway receives ping from companion",
        envelope(**C, body=ping()), ACCEPT("ping"), local_role=ROLE_GATEWAY)

    # Exact size limit: pad with an unknown length-delimited field.
    base = envelope(**G, body=ready())
    def padded(total: int) -> bytes:
        for pad_len in range(total, -1, -1):
            p = base + f_bytes(1000, b"\x00" * pad_len, present=True)
            if len(p) == total:
                return p
        raise AssertionError
    one("acc-payload-at-limit", "Exactly max_logical_payload_bytes",
        padded(LIM["max_logical_payload_bytes"]), ACCEPT("ready", canonical=False))

    # ---------------------------- fatal rejections ----------------------------
    one("rej-payload-too-large", "One byte over the limit (otherwise valid)",
        padded(LIM["max_logical_payload_bytes"] + 1), FATAL("PAYLOAD_TOO_LARGE"))
    good = envelope(**G, body=ready())
    one("rej-malformed-truncated-varint", "Last byte has the continuation bit", good + b"\x08\x80",
        FATAL("MALFORMED_ENCODING"))
    one("rej-malformed-truncated-length", "Length prefix exceeds remaining bytes", good + b"\x8a\x06\x05ab",
        FATAL("MALFORMED_ENCODING"))
    one("rej-malformed-field-zero", "Tag with field number 0", good + b"\x00\x01", FATAL("MALFORMED_ENCODING"))
    one("rej-malformed-wire-type-7", "Invalid wire type 7", good + b"\x0f", FATAL("MALFORMED_ENCODING"))
    one("rej-malformed-utf8", "Invalid UTF-8 in hello.app_version",
        envelope(**G, body=(20, f_varint(1, ROLE_GATEWAY) + f_varint(2, 1) + f_varint(3, 1)
                                + f_bytes(5, b"\xff\xfe") + f_varint(6, 2048))),
        FATAL("MALFORMED_ENCODING"))
    one("rej-empty-payload", "Zero bytes decode to protocol_major 0", b"", FATAL("PROTOCOL_MAJOR_UNSUPPORTED"))
    one("rej-major-2", "Future major version", envelope(**G, major=2, body=ready()), FATAL("PROTOCOL_MAJOR_UNSUPPORTED"))
    one("rej-message-id-15", "15-byte message id", envelope(**G, message_id=bytes(15), body=ready()), FATAL("BAD_MESSAGE_ID"))
    one("rej-message-id-empty", "Missing message id", envelope(**G, message_id=b"", body=ready()), FATAL("BAD_MESSAGE_ID"))
    one("rej-order-message-id-before-session", "Two violations: the earlier check wins",
        envelope(**G, message_id=bytes(3), session_id=OTHER_SID, body=ready()), FATAL("BAD_MESSAGE_ID"))
    one("rej-correlation-8", "8-byte correlation id", envelope(**G, correlation_id=bytes(8), body=ready()),
        FATAL("BAD_CORRELATION_ID"))
    one("rej-session-other", "Different 16-byte session", envelope(**G, session_id=OTHER_SID, body=ready()),
        FATAL("SESSION_MISMATCH"))
    one("rej-session-empty", "Missing session id", envelope(**G, session_id=b"", body=ready()), FATAL("SESSION_MISMATCH"))
    one("rej-direction-unspecified", "Direction 0", envelope(direction=0, body=ready()), FATAL("BAD_DIRECTION"))
    one("rej-direction-reflected", "Companion receives companion->gateway (reflection)",
        envelope(**C, body=ready()), FATAL("BAD_DIRECTION"))
    one("rej-direction-unknown", "Unknown direction value 7", envelope(direction=7, body=ready()), FATAL("BAD_DIRECTION"))
    one("rej-channel-unspecified", "Channel 0", envelope(**G, channel=0, body=ready()), FATAL("BAD_CHANNEL"))
    one("rej-channel-mismatch", "Envelope says bulk, arrived on control", envelope(**G, channel=CH_BULK, body=ready()),
        FATAL("BAD_CHANNEL"))
    one("rej-channel-unknown", "Unknown channel 9 on arrival channel 9 is still rejected",
        envelope(**G, channel=9, body=ready()), FATAL("BAD_CHANNEL"), arrival=9)
    one("rej-sequence-zero", "Sequence starts at 1", envelope(**G, sequence=0, message_id=mid(0), body=ready()),
        FATAL("SEQUENCE_REPLAY"))
    one("rej-sequence-equal", "Replay of the last sequence", envelope(**G, sequence=5, body=ready()),
        FATAL("SEQUENCE_REPLAY"), last_sequence=5)
    one("rej-sequence-lower", "Older sequence", envelope(**G, sequence=4, body=ready()), FATAL("SEQUENCE_REPLAY"),
        last_sequence=5)
    one("rej-sequence-u64-replay", "Replay at the top of the range", envelope(**G, sequence=U64 - 1, body=ready()),
        FATAL("SEQUENCE_REPLAY"), last_sequence=U64)
    one("rej-operation-id-8", "8-byte operation id", envelope(**G, operation_id=bytes(8), body=ready()),
        FATAL("BAD_OPERATION_ID"))

    # --------------------------- per-message rejections ---------------------------
    one("msg-missing-body", "No body", envelope(**G), MESSAGE("MISSING_BODY"))
    one("msg-future-body", "Body field 60 (future SMS family) is unknown here",
        envelope(**G, body=(60, f_varint(1, 1))), MESSAGE("MISSING_BODY"))
    one("msg-hello-on-bulk", "Session bodies are control-only",
        envelope(**G, channel=CH_BULK, body=hello()), MESSAGE("BODY_NOT_ALLOWED"), arrival=CH_BULK)
    one("msg-device-status-from-companion", "device_status flows gateway->companion only",
        envelope(**C, body=device_status(battery=50)), MESSAGE("BODY_NOT_ALLOWED"), local_role=ROLE_GATEWAY)

    def inv(name, description, body, field, local_role=ROLE_COMPANION, **env):
        d = G if local_role == ROLE_COMPANION else C
        one(name, description, envelope(**d, body=body, **env), MESSAGE("INVALID_BODY", field), local_role=local_role)

    inv("inv-hello-role-unspecified", "Role 0", hello(role=0), "hello.role")
    inv("inv-hello-role-own", "Gateway claims the companion role", hello(role=ROLE_COMPANION), "hello.role")
    inv("inv-hello-role-unknown", "Role 9", hello(role=9), "hello.role")
    inv("inv-hello-min-major-zero", "min 0", hello(min_major=0), "hello.min_protocol_major")
    inv("inv-hello-range-inverted", "min 2 > max 1", hello(min_major=2, max_major=1), "hello.min_protocol_major")
    inv("inv-hello-version-empty", "Empty app_version", hello(app_version=""), "hello.app_version")
    inv("inv-hello-version-65", "65 code points (emoji count as one each)",
        hello(app_version="\U0001F600" * 65), "hello.app_version")
    inv("inv-hello-version-control", "Newline in app_version", hello(app_version="1.0\n"), "hello.app_version")
    inv("inv-hello-version-c1", "C1 control U+0085", hello(app_version="1.0\u0085"), "hello.app_version")
    inv("inv-hello-record-small", "1023 < min", hello(max_record_bytes=LIM["min_peer_max_record_bytes"] - 1),
        "hello.max_record_bytes")
    inv("inv-hello-record-large", "max + 1", hello(max_record_bytes=LIM["max_record_bytes"] + 1), "hello.max_record_bytes")
    inv("inv-hello-order", "role and version both bad: role reported", hello(role=0, app_version=""), "hello.role")
    inv("inv-cap-too-many", "65 reports", capabilities(*[report(1 + i % 23, 1) for i in range(65)]),
        "capabilities.reports")
    inv("inv-cap-id-unspecified", "id 0", capabilities(report(0, 1)), "capabilities.reports.id")
    inv("inv-cap-id-unknown", "id 24", capabilities(report(24, 1)), "capabilities.reports.id")
    inv("inv-cap-id-duplicate", "id 3 twice", capabilities(report(3, 1), report(3, 2)), "capabilities.reports.id")
    inv("inv-cap-state-unknown", "state 8", capabilities(report(3, 8)), "capabilities.reports.state")
    inv("inv-cap-order", "id and state both bad: id reported", capabilities(report(0, 0)), "capabilities.reports.id")
    inv("inv-cap-prereq-count", "9 prerequisites", capabilities(report(3, 2, ["k"] * 9)),
        "capabilities.reports.missing_prerequisites")
    inv("inv-cap-prereq-empty", "Empty key", capabilities(report(3, 2, [""])), "capabilities.reports.missing_prerequisites")
    inv("inv-cap-prereq-long", "65-char key", capabilities(report(3, 2, ["k" * 65])),
        "capabilities.reports.missing_prerequisites")
    inv("inv-cap-prereq-space", "Free text is not a stable key", capabilities(report(3, 2, ["needs role"])),
        "capabilities.reports.missing_prerequisites")
    inv("inv-cap-prereq-non-ascii", "Non-ASCII key", capabilities(report(3, 2, ["مجوز"])),
        "capabilities.reports.missing_prerequisites")
    inv("inv-close-unspecified", "reason 0", close(0), "close.reason")
    inv("inv-ping-empty", "Empty nonce", ping(b""), "ping.nonce")
    inv("inv-ping-33", "33-byte nonce", ping(bytes(33)), "ping.nonce")
    inv("inv-pong-empty", "Empty nonce", pong(b""), "pong.nonce", correlation_id=mid(900))
    inv("inv-pong-uncorrelated", "Pong without correlation id", pong(), "pong.correlation_id")
    inv("inv-error-code", "code 0", error(code=0), "error.code")
    inv("inv-error-code-unknown", "code 13", error(code=13), "error.code")
    inv("inv-error-category", "category 0", error(category=0), "error.category")
    inv("inv-error-operation-id", "8-byte operation id", error(operation_id=bytes(8)), "error.operation_id")
    inv("inv-error-key-empty", "Empty key", error(key=""), "error.safe_user_message_key")
    inv("inv-error-key-upper", "Upper case is not a key", error(key="Error.X"), "error.safe_user_message_key")
    inv("inv-error-key-97", "97 chars", error(key="k" * 97), "error.safe_user_message_key")
    inv("inv-error-key-raw-text", "Raw exception text", error(key="java.lang.SecurityException: denied"),
        "error.safe_user_message_key")
    inv("inv-error-action", "action 0", error(action=0), "error.recovery_action")
    inv("inv-error-diag-65", "65 chars", error(diagnostic_id="d" * 65), "error.diagnostic_id")
    inv("inv-error-diag-charset", "Dot not allowed", error(diagnostic_id="d.1"), "error.diagnostic_id")
    inv("inv-device-battery", "101 percent", device_status(battery=101), "device_status.battery_percent")
    inv("inv-device-sims-5", "5 SIMs", device_status(sims=[sim(bytes([i]) * 8) for i in range(5)]), "device_status.sims")
    inv("inv-device-simref-7", "7-byte ref", device_status(sims=[sim(bytes(7))]), "device_status.sims.sim_ref")
    inv("inv-device-simref-17", "17-byte ref", device_status(sims=[sim(bytes(17))]), "device_status.sims.sim_ref")
    inv("inv-device-simref-dup", "Duplicate ref", device_status(sims=[sim(bytes(8)), sim(bytes(8), state=2)]),
        "device_status.sims.sim_ref")
    inv("inv-device-label-33", "33 code points", device_status(sims=[sim(bytes(8), "ب" * 33)]),
        "device_status.sims.user_label")
    inv("inv-device-label-control", "Tab in label", device_status(sims=[sim(bytes(8), "a\tb")]),
        "device_status.sims.user_label")
    inv("inv-device-state", "service_state 0", device_status(sims=[sim(bytes(8), state=0)]),
        "device_status.sims.service_state")

    # ------------------------------ multi-step cases ------------------------------
    case("seq-failed-is-sticky", "After a fatal rejection every input returns FAILED", [
        (CH_CONTROL, envelope(**G, session_id=OTHER_SID, body=ready()), FATAL("SESSION_MISMATCH")),
        (CH_CONTROL, envelope(**G, sequence=2, body=ready()), FATAL("FAILED")),
    ])
    case("seq-message-reject-consumes-sequence", "A body rejection still consumes the sequence number", [
        (CH_CONTROL, envelope(**G, sequence=1, body=ping(b"")), MESSAGE("INVALID_BODY", "ping.nonce")),
        (CH_CONTROL, envelope(**G, sequence=1, body=ping()), FATAL("SEQUENCE_REPLAY")),
    ])
    case("seq-ordered-stream", "Increasing sequences across bodies and channels", [
        (CH_CONTROL, envelope(**G, sequence=1, body=hello()), ACCEPT("hello")),
        (CH_CONTROL, envelope(**G, sequence=2, body=capabilities(report(1, 6))), ACCEPT("capabilities")),
        (CH_BULK, envelope(**G, sequence=3, channel=CH_BULK), MESSAGE("MISSING_BODY")),
        (CH_CONTROL, envelope(**G, sequence=4, body=ready()), ACCEPT("ready")),
        (CH_CONTROL, envelope(**G, sequence=4, body=ready()), FATAL("SEQUENCE_REPLAY")),
    ])
    return cases


def main() -> int:
    cases = build_cases()
    names = [c["name"] for c in cases]
    assert len(names) == len(set(names)), "duplicate case names"
    # Self-check: the reference must reproduce every declared outcome.
    roles = {v: k for k, v in ROLE_NAMES.items()}
    for c in cases:
        r = Receiver(roles[c["local_role"]], bytes.fromhex(c["session_id_hex"]), int(c["initial_last_sequence"]))
        for i, s in enumerate(c["steps"]):
            got = r.accept(s["arrival_channel"], bytes.fromhex(s["payload_hex"]))
            want = {k: v for k, v in s["expect"].items() if k != "canonical"}
            if got != want:
                print(f"SELF-CHECK FAILED: {c['name']} step {i}: got {got}, want {want}", file=sys.stderr)
                return 1
    reasons = {s["expect"].get("reason") for c in cases for s in c["steps"]} - {None}
    missing = set(REJECTIONS) - reasons
    if missing:
        print(f"SELF-CHECK FAILED: no vector for {sorted(missing)}", file=sys.stderr)
        return 1
    out = {
        "format": "simcompanion-envelope-vectors",
        "format_version": 1,
        "contract": "packages/protocol/ENVELOPE.md (EV1)",
        "generator": "packages/test-vectors/generator/gen_envelope_vectors.py",
        "notes": ("Synthetic data only. Each case runs its steps in order against one fresh receiver "
                  "(local_role, session_id, initial_last_sequence as unsigned decimal). For ACCEPT with "
                  "canonical=true the runtime's re-serialization must equal payload_hex."),
        "cases": cases,
    }
    text = json.dumps(out, indent=1, ensure_ascii=False) + "\n"
    if "--check" in sys.argv:
        if not DEST.exists() or DEST.read_text() != text:
            print(f"STALE: {DEST} differs from generator output", file=sys.stderr)
            return 1
        print(f"OK: {DEST} is up to date ({len(cases)} cases)")
        return 0
    DEST.parent.mkdir(parents=True, exist_ok=True)
    DEST.write_text(text)
    print(f"wrote {DEST} ({len(cases)} cases, {sum(len(c['steps']) for c in cases)} steps)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
