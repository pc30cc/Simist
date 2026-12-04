#!/usr/bin/env python3
"""Independent reference implementation of NV1 (packages/protocol/NEGOTIATION.md) and generator
of the cross-language golden vectors for supported and unsupported version pairs.

Deterministic, no randomness. Run via scripts/generate-vectors.sh; the output is committed and
must not be hand-edited. `--check` verifies the committed file is up to date.
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
CONSTANTS = json.loads((ROOT / "packages/protocol/constants.json").read_text())
LIM = CONSTANTS["limits"]
PROTO = CONSTANTS["protocol"]
REJECTIONS = CONSTANTS["negotiation_rejections"]
DEST = ROOT / "packages/test-vectors/negotiation/negotiation-v1.json"

GATEWAY, COMPANION = 1, 2
MIN_REC = LIM["min_peer_max_record_bytes"]
MAX_REC = LIM["max_record_bytes"]
U32 = 0xFFFFFFFF


def offer(role: int, lo: int, hi: int, minor: int, rec: int = MAX_REC) -> dict:
    return {"role": role, "min_protocol_major": lo, "max_protocol_major": hi,
            "max_protocol_minor": minor, "max_record_bytes": rec}


def valid(o: dict) -> bool:
    return (o["role"] in (GATEWAY, COMPANION)
            and 1 <= o["min_protocol_major"] <= o["max_protocol_major"]
            and MIN_REC <= o["max_record_bytes"] <= MAX_REC)


def negotiate(local: dict, peer: dict) -> dict:
    """NV1, NEGOTIATION.md §4. Steps are applied in order."""
    if not valid(local):
        return {"result": "REJECTED", "reason": "INVALID_LOCAL_OFFER"}
    if not valid(peer):
        return {"result": "REJECTED", "reason": "INVALID_PEER_OFFER"}
    if peer["role"] == local["role"]:
        return {"result": "REJECTED", "reason": "ROLE_CONFLICT"}
    lo = max(local["min_protocol_major"], peer["min_protocol_major"])
    hi = min(local["max_protocol_major"], peer["max_protocol_major"])
    if lo > hi:
        if peer["max_protocol_major"] < local["min_protocol_major"]:
            return {"result": "REJECTED", "reason": "PEER_TOO_OLD"}
        return {"result": "REJECTED", "reason": "LOCAL_TOO_OLD"}
    minor = min(o["max_protocol_minor"] for o in (local, peer) if o["max_protocol_major"] == hi)
    return {"result": "AGREED", "major": hi, "minor": minor,
            "send_max_record_bytes": peer["max_record_bytes"],
            "receive_max_record_bytes": local["max_record_bytes"]}


def mirror(expect: dict, local: dict, peer: dict) -> dict:
    """Expected outcome of negotiate(peer, local), derived from the symmetry property (§5)."""
    if expect["result"] == "AGREED":
        return {**expect, "send_max_record_bytes": expect["receive_max_record_bytes"],
                "receive_max_record_bytes": expect["send_max_record_bytes"]}
    swap = {"PEER_TOO_OLD": "LOCAL_TOO_OLD", "LOCAL_TOO_OLD": "PEER_TOO_OLD",
            "INVALID_LOCAL_OFFER": "INVALID_PEER_OFFER", "INVALID_PEER_OFFER": "INVALID_LOCAL_OFFER"}
    reason = expect["reason"]
    # Invalid-offer reasons swap only when exactly one side is invalid (step order: local first).
    if reason in ("INVALID_LOCAL_OFFER", "INVALID_PEER_OFFER") and not valid(local) and not valid(peer):
        return {"result": "REJECTED", "reason": "INVALID_LOCAL_OFFER"}
    return {"result": "REJECTED", "reason": swap.get(reason, reason)}


G, C = GATEWAY, COMPANION
CUR = (PROTO["min_supported_major"], PROTO["major"], PROTO["minor"])


def build_cases() -> list[tuple[str, str, dict, dict]]:
    """(id, description, local, peer). Expectations are computed by the reference, then checked
    against the hand-written `EXPECT` table below so a reference bug cannot pass silently."""
    return [
        ("current-build-pair", "both sides are this build", offer(G, *CUR), offer(C, *CUR)),
        ("same-major-minor-skew-peer-newer", "peer implements a later minor", offer(G, 1, 1, 0), offer(C, 1, 1, 3)),
        ("same-major-minor-skew-local-newer", "local implements a later minor", offer(C, 1, 1, 5), offer(G, 1, 1, 2)),
        ("newer-local-range-includes-old-major", "local 1..2 (minor 0 of 2) vs peer 1 (minor 4): C1 gives 1.4",
         offer(G, 1, 2, 0), offer(C, 1, 1, 4)),
        ("both-span-two-majors", "both 1..2: highest common major 2, min of minors", offer(G, 1, 2, 7), offer(C, 1, 2, 3)),
        ("overlap-at-single-major", "local 2..3 vs peer 1..2 -> major 2, only peer's minor binds",
         offer(C, 2, 3, 1), offer(G, 1, 2, 6)),
        ("peer-too-old", "peer max 1 < local min 2", offer(G, 2, 3, 0), offer(C, 1, 1, 9)),
        ("local-too-old", "peer min 2 > local max 1", offer(C, 1, 1, 0), offer(G, 2, 2, 0)),
        ("peer-too-old-large-majors", "u32 extremes: peer max 4294967294 < local min 4294967295",
         offer(G, U32, U32, 0), offer(C, 1, U32 - 1, U32)),
        ("agree-at-u32-max-major", "major 4294967295 on both sides, minor u32 max",
         offer(G, U32, U32, U32), offer(C, 1, U32, U32)),
        ("record-limits-asymmetric", "each side's limit is for what it receives",
         offer(G, 1, 1, 0, MIN_REC), offer(C, 1, 1, 0, MAX_REC)),
        ("record-limits-bounds-inclusive", "both limits at the inclusive bounds",
         offer(C, 1, 1, 0, MAX_REC), offer(G, 1, 1, 0, MIN_REC)),
        ("role-conflict-two-gateways", "two gateways", offer(G, 1, 1, 0), offer(G, 1, 1, 0)),
        ("role-conflict-two-companions", "two companions", offer(C, 1, 1, 0), offer(C, 1, 1, 0)),
        ("invalid-local-min-zero", "local min major 0", offer(G, 0, 1, 0), offer(C, 1, 1, 0)),
        ("invalid-local-min-above-max", "local min > max", offer(G, 2, 1, 0), offer(C, 1, 1, 0)),
        ("invalid-local-role-unspecified", "local role 0", offer(0, 1, 1, 0), offer(C, 1, 1, 0)),
        ("invalid-local-record-too-small", "local max_record_bytes below minimum", offer(G, 1, 1, 0, MIN_REC - 1), offer(C, 1, 1, 0)),
        ("invalid-peer-record-too-large", "peer max_record_bytes above maximum", offer(G, 1, 1, 0), offer(C, 1, 1, 0, MAX_REC + 1)),
        ("invalid-peer-role-unknown", "peer role 3 (unknown value)", offer(G, 1, 1, 0), offer(3, 1, 1, 0)),
        ("invalid-peer-min-above-max", "peer min > max", offer(C, 1, 1, 0), offer(G, 3, 2, 0)),
        ("invalid-peer-record-u32-max", "peer max_record_bytes 4294967295", offer(G, 1, 1, 0), offer(C, 1, 1, 0, U32)),
        ("both-invalid-local-reported-first", "local checked before peer", offer(G, 0, 0, 0), offer(C, 0, 0, 0)),
        ("invalid-offer-before-role", "invalid peer is reported before a role conflict", offer(G, 1, 1, 0), offer(G, 0, 1, 0)),
        ("role-before-version", "role conflict is reported before a major mismatch", offer(C, 1, 1, 0), offer(C, 5, 6, 0)),
    ]


# Hand-written expectations (independent of `negotiate`): (result, major|reason, minor).
EXPECT = {
    "current-build-pair": ("AGREED", 1, 0),
    "same-major-minor-skew-peer-newer": ("AGREED", 1, 0),
    "same-major-minor-skew-local-newer": ("AGREED", 1, 2),
    "newer-local-range-includes-old-major": ("AGREED", 1, 4),
    "both-span-two-majors": ("AGREED", 2, 3),
    "overlap-at-single-major": ("AGREED", 2, 6),
    "peer-too-old": ("REJECTED", "PEER_TOO_OLD", None),
    "local-too-old": ("REJECTED", "LOCAL_TOO_OLD", None),
    "peer-too-old-large-majors": ("REJECTED", "PEER_TOO_OLD", None),
    "agree-at-u32-max-major": ("AGREED", U32, U32),
    "record-limits-asymmetric": ("AGREED", 1, 0),
    "record-limits-bounds-inclusive": ("AGREED", 1, 0),
    "role-conflict-two-gateways": ("REJECTED", "ROLE_CONFLICT", None),
    "role-conflict-two-companions": ("REJECTED", "ROLE_CONFLICT", None),
    "invalid-local-min-zero": ("REJECTED", "INVALID_LOCAL_OFFER", None),
    "invalid-local-min-above-max": ("REJECTED", "INVALID_LOCAL_OFFER", None),
    "invalid-local-role-unspecified": ("REJECTED", "INVALID_LOCAL_OFFER", None),
    "invalid-local-record-too-small": ("REJECTED", "INVALID_LOCAL_OFFER", None),
    "invalid-peer-record-too-large": ("REJECTED", "INVALID_PEER_OFFER", None),
    "invalid-peer-role-unknown": ("REJECTED", "INVALID_PEER_OFFER", None),
    "invalid-peer-min-above-max": ("REJECTED", "INVALID_PEER_OFFER", None),
    "invalid-peer-record-u32-max": ("REJECTED", "INVALID_PEER_OFFER", None),
    "both-invalid-local-reported-first": ("REJECTED", "INVALID_LOCAL_OFFER", None),
    "invalid-offer-before-role": ("REJECTED", "INVALID_PEER_OFFER", None),
    "role-before-version": ("REJECTED", "ROLE_CONFLICT", None),
}


def main() -> int:
    raw = build_cases()
    ids = [r[0] for r in raw]
    assert len(ids) == len(set(ids)), "duplicate case ids"
    if set(ids) != set(EXPECT):
        print(f"SELF-CHECK FAILED: EXPECT table mismatch {sorted(set(ids) ^ set(EXPECT))}", file=sys.stderr)
        return 1
    cases = []
    for cid, desc, local, peer in raw:
        got = negotiate(local, peer)
        res, a, b = EXPECT[cid]
        want_ok = got["result"] == res and (
            (res == "AGREED" and got["major"] == a and got["minor"] == b
             and got["send_max_record_bytes"] == peer["max_record_bytes"]
             and got["receive_max_record_bytes"] == local["max_record_bytes"])
            or (res == "REJECTED" and got["reason"] == a))
        if not want_ok:
            print(f"SELF-CHECK FAILED: {cid}: reference gave {got}, table says {EXPECT[cid]}", file=sys.stderr)
            return 1
        swapped = negotiate(peer, local)
        if swapped != mirror(got, local, peer):
            print(f"SELF-CHECK FAILED: {cid}: symmetry {swapped} vs {mirror(got, local, peer)}", file=sys.stderr)
            return 1
        cases.append({"id": cid, "description": desc, "local": local, "peer": peer,
                      "expect": got, "expect_swapped": swapped})
    reasons = {c["expect"].get("reason") for c in cases} | {c["expect_swapped"].get("reason") for c in cases}
    missing = set(REJECTIONS) - reasons
    if missing:
        print(f"SELF-CHECK FAILED: no vector for {sorted(missing)}", file=sys.stderr)
        return 1
    out = {
        "format": "simcompanion-negotiation-vectors",
        "format_version": 1,
        "contract": "packages/protocol/NEGOTIATION.md (NV1)",
        "generator": "packages/test-vectors/generator/gen_negotiation_vectors.py",
        "notes": ("Synthetic offers only. `expect` is NV1(local, peer); `expect_swapped` is NV1(peer, local). "
                  "Numbers are unsigned 32-bit values written in decimal; role 1 = ANDROID_GATEWAY, 2 = IOS_COMPANION."),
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
    print(f"wrote {DEST} ({len(cases)} cases)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
