#!/usr/bin/env python3
"""Check a pairing QA device run (lk1-pairing-qa-run.sh; spec QA-001, QA-002; ADR-0007) from capture-lt1.sh logs.

Usage: lk1-pairing-qa-report.py LOG_DIR STAMP

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and
lk1-pairqa-STAMP.log (the run's actions). Each case runs from its "Qn start" line to the next case's; Q3, Q6 and Q9
are also checked after their unpair / Codes differ / iPhone relaunch action. Prints JSON: per case, what each phone
logged (authenticated READY lines, pairing states at start, pairing transitions, confirmation codes, Noise modes,
handshake failures, Pongs, Close(SHUTDOWN) from the gateway, session starts) and whether the case's expectation
(lk1-pairing-qa-run.sh header) held; then the QR reads, the leak count and an overall result. Q0 (the QR screen's
FLAG_SECURE) and Q9 (no session from an unpaired iPhone) are checked when the run has them; older runs have Q1-Q8
only. Exit 0 when every case passed, 1 otherwise. The phones' and the Mac's clocks are not synchronised (about
±0.1 s); the actions checked are seconds apart.
"""
import json
import re
import sys
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(Q\d) start$")
READY = re.compile(r"^LK1 READY .*authenticated session=\d+")
STATE = re.compile(r"^LK1 pairing state (\w+);")
MOVE = re.compile(r"^LK1 pairing (\w+) -> (\w+)(?: \((.*)\))?$")
CODE = re.compile(r"^LK1 pairing confirmation code (\d{6})$")
MODE = re.compile(r"^LK1 Noise (PAIRING|RECONNECT) as (initiator|responder)$")
FAILED = re.compile(r"^LK1 handshake failed: (.*)$")
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
QR_OK = re.compile(r"^(Q\d) QR read from the gateway screen")
QR_NOT = re.compile(r"^(Q\d) QR not read")
LEAK = re.compile(r"^leak check: (\d+) occurrences")
PONG = re.compile(r"^LK1 PONG ")
# The iPhone's driver logs a received Close as "peer closed: shutdown" (Swift enum case name).
CLOSED = re.compile(r"^LK1 peer closed: (shutdown|CLOSE_REASON_SHUTDOWN)$")
START = re.compile(r"^LK1 start: ")
NOT_STARTED = re.compile(r"^LK1 not started: pairing (\w+)")
UNKNOWN_MODE = "unknown mode"
NO_WINDOW = "cannot run PAIRING: no pairing window"
NO_PIN = "cannot run RECONNECT"


def secs(h, m, s):
    return int(h) * 3600 + int(m) * 60 + float(s)


def read(path, rx):
    out = []
    if not path.exists():
        return out
    # A restarted logcat replays its ring buffer into the same file (capture-lt1.sh before the -T fix; seen
    # 2026-12-04, capture 20261204-163527): an identical line (same time to the millisecond, process id and text)
    # is the same log entry printed again, so only its first copy counts.
    seen = set()
    for line in path.read_text(errors="replace").splitlines():
        m = rx.match(line)
        if m and line not in seen:
            seen.add(line)
            g = m.groups()
            out.append((secs(*g[:3]), g[-1]))
    return out


def summary(lines):
    s = {"ready": 0, "states": [], "moves": [], "codes": [], "modes": [], "failures": [], "unauthenticated": 0,
         "pongs": 0, "closed_by_peer": 0, "starts": 0, "not_started": []}
    for _, x in lines:
        if READY.match(x):
            s["ready"] += 1
        elif m := STATE.match(x):
            s["states"].append(m.group(1))
        elif m := MOVE.match(x):
            s["moves"].append(f"{m.group(1)}->{m.group(2)}" + (f" [{m.group(3)}]" if m.group(3) else ""))
        elif m := CODE.match(x):
            s["codes"].append(m.group(1))
        elif m := MODE.match(x):
            s["modes"].append(f"{m.group(1)} {m.group(2)}")
        elif m := FAILED.match(x):
            s["failures"].append(m.group(1))
        elif PONG.match(x):
            s["pongs"] += 1
        elif CLOSED.match(x):
            s["closed_by_peer"] += 1
        elif START.match(x):
            s["starts"] += 1
        elif m := NOT_STARTED.match(x):
            s["not_started"].append(m.group(1))
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
    return s


def counted(gw):
    return [f for f in gw["failures"] if f != NO_WINDOW and not f.startswith(NO_PIN)]


def paired(gw, io):
    return {
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "one equal confirmation code on each phone": len(gw["codes"]) == 1 and gw["codes"] == io["codes"],
        "gateway VERIFYING_PEER -> PAIRED, pin stored": "VERIFYING_PEER->PAIRED [PERSIST_PEER]" in gw["moves"],
        "iPhone VERIFYING_PEER -> PAIRED, pin stored": "VERIFYING_PEER->PAIRED [PERSIST_PEER]" in io["moves"],
        "PAIRING ran (iPhone initiator)": "PAIRING initiator" in io["modes"],
    }


def restarted(gw, io):
    return {
        "both start PAIRED from stored trust": "PAIRED" in gw["states"] and "PAIRED" in io["states"],
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "RECONNECT, no PAIRING": "RECONNECT initiator" in io["modes"] and "RECONNECT responder" in gw["modes"]
        and not any(m.startswith("PAIRING") for m in gw["modes"] + io["modes"]),
        "no confirmation code": not gw["codes"] and not io["codes"],
    }


def no_session(gw, io):
    return {"no READY": gw["ready"] == 0 and io["ready"] == 0, "no confirmation code": not gw["codes"] and not io["codes"]}


def expect(name, gw, io, after):
    if name == "Q0":
        return no_session(gw, io) | {
            "gateway window opened": any(m.split(" ")[0].endswith("->PENDING_LOCAL_CONSENT") for m in gw["moves"]),
            "gateway Cancel: PENDING_LOCAL_CONSENT -> UNPAIRED": "PENDING_LOCAL_CONSENT->UNPAIRED [ERASE_ATTEMPT]" in gw["moves"],
        }
    if name in ("Q1", "Q7"):
        return paired(gw, io)
    if name in ("Q2", "Q8"):
        return restarted(gw, io)
    if name == "Q3":
        g, o, oa = after
        return no_session(g, o) | {
            "gateway PAIRED -> REVOKED, peer forgotten, session closed":
                "PAIRED->REVOKED [FORGET_PEER, CLOSE_SESSION]" in gw["moves"],
            "the iPhone's RECONNECT refused": any(f.startswith(NO_PIN) for f in g["failures"]),
        } | closed(o, oa)
    if name == "Q4":
        return no_session(gw, io) | {
            "gateway attempt expired": "PENDING_LOCAL_CONSENT->EXPIRED_PAIRING_ATTEMPT [ERASE_ATTEMPT]" in gw["moves"],
            "gateway refused: no pairing window": NO_WINDOW in gw["failures"],
        }
    if name == "Q5":
        return no_session(gw, io) | {
            "stale QR refused and counted": len(counted(gw)) >= 1,
            "gateway Cancel: PENDING_LOCAL_CONSENT -> UNPAIRED":
                "PENDING_LOCAL_CONSENT->UNPAIRED [ERASE_ATTEMPT]" in gw["moves"],
            "cancelled window's own QR refused: no pairing window": NO_WINDOW in gw["failures"],
        }
    if name == "Q6":
        g, o, oa = after
        return {
            "both READY authenticated before the decision": gw["ready"] - g["ready"] >= 1 and io["ready"] - o["ready"] >= 1,
            "one equal confirmation code on each phone": len(gw["codes"]) == 1 and gw["codes"] == io["codes"],
            "gateway Codes differ: VERIFYING_PEER -> UNPAIRED, peer forgotten, session closed":
                "VERIFYING_PEER->UNPAIRED [FORGET_PEER, CLOSE_SESSION]" in gw["moves"],
            "no READY after the decision": g["ready"] == 0 and o["ready"] == 0,
            "the iPhone's RECONNECT refused after it": any(f.startswith(NO_PIN) for f in g["failures"]),
        } | closed(o, oa)
    if name == "Q9":
        g, o, _ = after
        return {
            "gateway PAIRED -> REVOKED, peer forgotten, session closed":
                "PAIRED->REVOKED [FORGET_PEER, CLOSE_SESSION]" in gw["moves"],
            "the iPhone told: Close(SHUTDOWN)": io["closed_by_peer"] >= 1,
            "the iPhone's RECONNECT refused": any(f.startswith(NO_PIN) for f in gw["failures"]),
            "iPhone unpaired: PAIRED -> REVOKED": "PAIRED->REVOKED [FORGET_PEER, CLOSE_SESSION]" in io["moves"],
            "the relaunched iPhone starts no session (logged 'not started')": bool(io["not_started"]) and io["starts"] == 0,
            "no handshake after the relaunch": not o["modes"] and not g["modes"] and UNKNOWN_MODE not in g["failures"],
            "no READY after the relaunch": g["ready"] == 0 and o["ready"] == 0,
        }
    return {}


def closed(o, oa):
    # The Close is counted from the gateway's action on (it arrives within ~0.1 s); Pongs from 1 s after it, since a
    # Pong already on its way may arrive just before the Close.
    return {"the iPhone told: Close(SHUTDOWN)": oa["closed_by_peer"] >= 1, "no Pong after it": o["pongs"] == 0}


AFTER = {"Q3": "Q3 gateway intent", "Q6": "Q6-codes-differ gateway intent", "Q9": "Q9 iPhone launched"}


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    acts = read(d / f"lk1-pairqa-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x in acts if (m := CASE.match(x))]
    end = max([t for t, _ in acts] + [t for t, _ in ios] + [t for t, _ in gw] + [0]) + 1
    leak = next((int(m.group(1)) for _, x in acts if (m := LEAK.match(x))), None)
    qr_reads = sorted({m.group(1) for _, x in acts if (m := QR_OK.match(x))})
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        g = summary([e for e in gw if t0 <= e[0] < t1])
        o = summary([e for e in ios if t0 <= e[0] < t1])
        after = None
        if name in AFTER:
            ta = next((t for t, x in acts if t0 <= t < t1 and x.startswith(AFTER[name])), t0)
            # Lines from 1 s after the action: what the phones did once it had been handled; and the iPhone's lines
            # from the action itself, for the Close that answers it at once.
            after = (summary([e for e in gw if ta + 1 <= e[0] < t1]), summary([e for e in ios if ta + 1 <= e[0] < t1]),
                     summary([e for e in ios if ta - 0.5 <= e[0] < t1]))
        checks = expect(name, g, o, after)
        if name == "Q0":
            checks["QR not readable from a screenshot (FLAG_SECURE): three failed reads"] = (
                "Q0" not in qr_reads and sum(1 for _, x in acts if (m := QR_NOT.match(x)) and m.group(1) == "Q0") == 3)
        checks["no unauthenticated session"] = g["unauthenticated"] == 0 and o["unauthenticated"] == 0
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks, "gateway": g, "ios": o}
    wanted = [f"Q{i}" for i in range(1, 9)]
    missing = [n for n in wanted if n not in cases]
    qr_ok = qr_reads == ["Q1", "Q4", "Q5", "Q6", "Q7"]
    ok = not missing and all(c["result"] == "PASS" for c in cases.values()) and leak == 0 and qr_ok
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "qr_reads": qr_reads,
                      "leak_check": leak, "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
