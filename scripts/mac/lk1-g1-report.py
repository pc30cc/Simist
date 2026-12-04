#!/usr/bin/env python3
"""Check the G1 device run (lk1-g1-run.sh; docs/GATES.md G1 open items 1 and 2).

Usage: lk1-g1-report.py LOG_DIR STAMP [--from P2 | --p1-at-scan]

With --from P2 (a run with lk1-g1-run.sh --keep-pairing) only P2-P5 are expected; P0 and P1 are reported as skipped.

With --p1-at-scan, P1's window starts at the iPhone's first "Noise PAIRING as initiator" line after "P0 start" when
that line comes before "P1 start" (the line is printed when the person's scan starts the handshake). For runs of
lk1-g1-run.sh before the fix of TEST_RESULTS #143, which began P1 10 s after the iPhone's launch: a person who scanned
sooner had the pairing counted in P0. The expectations are unchanged; the output names the boundary used.

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and lk1-g1-STAMP.log
(the run's actions), with the line parsers of lk1-qronly-report.py. Each case runs from its "Pn start" line to the
next one. Prints JSON: per case what each phone logged and whether the case's expectation (lk1-g1-run.sh header)
held, then the leak count and an overall result. Exit 0 when every case passed, 1 otherwise.
"""
import importlib.util
import json
import re
import sys
from pathlib import Path

_spec = importlib.util.spec_from_file_location("qronly", Path(__file__).with_name("lk1-qronly-report.py"))
q = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(q)

CASE = re.compile(r"^(P\d) start$")
LEAK = re.compile(r"^leak check: (\d+) occurrences")
KEY_UNREADABLE = re.compile(r"^LK1 pairing: the stored (gateway|companion) key could not be read")
REPLAY_SENT = re.compile(r"^LK1 replay probe: the last sealed record \((\d+) B, \w+\) sent again$")
REPLAY_REFUSED = "LK1 protocol failure: record failed authentication"
UNEXPECTED_PONG = "LK1 unexpected pong"
RENEWAL = re.compile(r"^LK1 session renewal: age (\d+) ms")
RENEWAL_DEFERRED = re.compile(r"^LK1 session renewal due")
GW_PEER_SHUTDOWN = "LK1 peer closed: CLOSE_REASON_SHUTDOWN"
LIFETIME_ARG = re.compile(r"^LK1 session lifetime (\d+) ms \(debug argument\)$")


def extra(lines):
    s = {"key_unreadable": 0, "replay_sent": [], "replay_refused": 0, "unexpected_pong": 0, "renewals": [],
         "renewal_deferred": 0, "peer_shutdown": 0, "lifetime_arg": []}
    for _, x, _ in lines:
        if KEY_UNREADABLE.match(x):
            s["key_unreadable"] += 1
        elif m := REPLAY_SENT.match(x):
            s["replay_sent"].append(int(m.group(1)))
        elif x == REPLAY_REFUSED:
            s["replay_refused"] += 1
        elif x == UNEXPECTED_PONG:
            s["unexpected_pong"] += 1
        elif m := RENEWAL.match(x):
            s["renewals"].append(int(m.group(1)))
        elif RENEWAL_DEFERRED.match(x):
            s["renewal_deferred"] += 1
        elif x == GW_PEER_SHUTDOWN:
            s["peer_shutdown"] += 1
        elif m := LIFETIME_ARG.match(x):
            s["lifetime_arg"].append(int(m.group(1)))
    return s


def reconnect_only(gw, io):
    return ("RECONNECT initiator" in io["modes"] and "RECONNECT responder" in gw["modes"]
            and not any(m.startswith("PAIRING") for m in gw["modes"] + io["modes"]))


def expect(name, gw, io, gx, ix):
    common = {
        "no stored key unreadable": gx["key_unreadable"] == 0 and ix["key_unreadable"] == 0,
        "no unauthenticated session": gw["unauthenticated"] == 0 and io["unauthenticated"] == 0,
        "no auto-confirm anywhere": gw["autoconfirm"] == 0 and io["autoconfirm"] == 0,
    }
    if name == "P0":
        return common | {
            "the iPhone starts no session (unpaired)": bool(io["not_started"]) and io["ready"] == 0,
            "the gateway's window opened": any(m.split(" ")[0].endswith("->PENDING_LOCAL_CONSENT") for m in gw["moves"]),
        }
    if name == "P1":
        return common | q.paired(gw, io)
    if name == "P2":
        return common | q.restarted(gw, io)
    if name == "P3":
        return common | {
            "the iPhone sent one replayed record": len(ix["replay_sent"]) == 1,
            "the gateway refused it: record failed authentication": gx["replay_refused"] >= 1,
            "the link came back: at least two authenticated READY on the iPhone": io["ready"] >= 2,
            "RECONNECT only, no handshake failure": reconnect_only(gw, io) and not gw["failures"] and not io["failures"],
            "no Pong answered twice": ix["unexpected_pong"] == 0,
        }
    if name == "P4":
        n = len(ix["renewals"])
        return common | {
            "the debug lifetime was used (60 000 ms)": ix["lifetime_arg"] == [60000],
            "at least two renewals, each at an age of 60 s or more": n >= 2 and all(a >= 60000 for a in ix["renewals"]),
            "the gateway was told each time: Close(SHUTDOWN)": gx["peer_shutdown"] >= n,
            "a new READY after each renewal": io["ready"] >= n + 1 and gw["ready"] >= n + 1,
            "RECONNECT only, no handshake failure": reconnect_only(gw, io) and not gw["failures"] and not io["failures"],
            "nothing stored or forgotten": not gw["moves"] and not io["moves"],
        }
    if name == "P5":
        return common | {
            "READY authenticated with the default lifetime": io["ready"] >= 1 and not ix["lifetime_arg"]
            and not ix["renewals"],
            "RECONNECT only": reconnect_only(gw, io),
        }
    return common


def main():
    args = sys.argv[1:]
    first = 0
    at_scan = False
    if len(args) == 4 and args[2] == "--from" and re.fullmatch(r"P[0-5]", args[3]):
        first = int(args[3][1])
        args = args[:2]
    elif len(args) == 3 and args[2] == "--p1-at-scan":
        at_scan = True
        args = args[:2]
    if len(args) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(args[0]), args[1]
    ios = q.read(d / f"lt1-ios-{stamp}.log", q.IOS)
    gw = q.read(d / f"lt1-android-{stamp}.log", q.AND)
    acts = q.read(d / f"lk1-g1-{stamp}.log", q.ACT)
    starts = [(t, m.group(1)) for t, x, _ in acts if (m := CASE.match(x))]
    p1_window = "P1 start"
    if at_scan:
        at = dict((n, t) for t, n in starts)
        if "P0" in at and "P1" in at:
            scan = next((t for t, x, _ in ios if t >= at["P0"] and (m := q.MODE.match(x))
                         and m.group(1) == "PAIRING" and m.group(2) == "initiator"), None)
            if scan is not None and scan < at["P1"]:
                starts = sorted((scan if n == "P1" else t, n) for t, n in starts)
                p1_window = "the iPhone's first PAIRING line (before P1 start)"
    end = max([e[0] for e in acts + ios + gw] + [0]) + 1
    leak = next((int(m.group(1)) for _, x, _ in acts if (m := LEAK.match(x))), None)
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        gl = [e for e in gw if t0 <= e[0] < t1]
        il = [e for e in ios if t0 <= e[0] < t1]
        g, o = q.summary(gl), q.summary(il)
        gx, ix = extra(gl), extra(il)
        checks = expect(name, g, o, gx, ix)
        for s in (g, o):
            s.pop("t_consumed"), s.pop("t_stored")
        cases[name] = {"result": "PASS" if all(checks.values()) else "FAIL", "checks": checks,
                       "gateway": g | gx, "ios": o | ix}
    wanted = [f"P{i}" for i in range(first, 6)]
    skipped = [f"P{i}" for i in range(0, first)]
    unexpected = [n for n in skipped if n in cases]
    missing = [n for n in wanted if n not in cases]
    ok = not missing and not unexpected and all(c["result"] == "PASS" for c in cases.values()) and leak == 0
    print(json.dumps({"stamp": stamp, "p1_window_starts_at": p1_window, "cases": cases, "skipped_cases": skipped,
                      "missing_cases": missing,
                      "unexpected_cases": unexpected, "leak_check": leak, "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
