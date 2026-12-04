#!/usr/bin/env python3
"""Check a PB1 pairing device run (lk1-pair-run.sh; packages/protocol/PAIRING.md) from capture-lt1.sh logs.

Usage: lk1-pair-report.py LOG_DIR STAMP

Reads lt1-ios-STAMP.log (iPhone, "LK1 " lines), lt1-android-STAMP.log (gateway, SCLinkTest tag) and lk1-pair-STAMP.log
(the run's actions). Each case runs from its "Pn start" line to the next case's. Prints JSON: per case, what each phone
logged (authenticated READY lines, pairing window states, confirmation codes, handshake failures) and whether the
case's expectation (lk1-pair-run.sh header) held; then the run's leak count and an overall result. Exit 0 when every
case passed, 1 otherwise. The phones' and the Mac's wall clocks are not synchronised (about ±0.1 s); cases are 40 s or
more apart.
"""
import json
import re
import sys
from pathlib import Path

IOS = re.compile(r"^\w{3}\s+\d+ (\d\d):(\d\d):(\d\d\.\d+) \S*\[(\d+)\] <\w+>: (.*)$")
AND = re.compile(r"^\d\d-\d\d (\d\d):(\d\d):(\d\d\.\d+) \w/SCLinkTest\(\s*(\d+)\): (.*)$")
ACT = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) (.*)$")
CASE = re.compile(r"^(P\d) start$")
READY = re.compile(r"^LK1 READY .*authenticated session=\d+")
WINDOW = re.compile(r"^LK1 pairing window (\w+)$")
CODE = re.compile(r"^LK1 pairing confirmation code (\d{6})$")
FAILED = re.compile(r"^LK1 handshake failed: (.*)$")
NO_WINDOW = "cannot run PAIRING: no pairing window"
UNAUTH = re.compile(r"NOT authenticated|UNAUTHENTICATED|unauthenticated LK1", re.I)
LEAK = re.compile(r"^leak check: (\d+) occurrences")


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
    s = {"ready": 0, "windows": [], "codes": [], "failures": [], "pairing_attempts": 0, "unauthenticated": 0}
    for _, x in lines:
        if READY.match(x):
            s["ready"] += 1
        elif m := WINDOW.match(x):
            s["windows"].append(m.group(1))
        elif m := CODE.match(x):
            s["codes"].append(m.group(1))
        elif m := FAILED.match(x):
            s["failures"].append(m.group(1))
        if x.startswith("LK1 Noise PAIRING as "):
            s["pairing_attempts"] += 1
        if UNAUTH.search(x):
            s["unauthenticated"] += 1
    return s


def in_order(seen, *wanted):
    i = 0
    for w in seen:
        if i < len(wanted) and w == wanted[i]:
            i += 1
    return i == len(wanted)


def paired(gw, io):
    return {
        "both READY authenticated": gw["ready"] >= 1 and io["ready"] >= 1,
        "window OPEN then CONSUMED": in_order(gw["windows"], "OPEN", "CONSUMED"),
        "window not closed by failures": "TOO_MANY_FAILURES" not in gw["windows"],
        "one equal confirmation code on each phone": len(gw["codes"]) == 1 and gw["codes"] == io["codes"],
    }


def refused(gw, io):
    return {
        "no READY": gw["ready"] == 0 and io["ready"] == 0,
        "no confirmation code": not gw["codes"] and not io["codes"],
        "gateway refused: no pairing window": NO_WINDOW in gw["failures"],
    }


def counted(gw):
    return [f for f in gw["failures"] if f != NO_WINDOW and not f.startswith("cannot run RECONNECT")]


EXPECT = {
    "P1": lambda gw, io: paired(gw, io),
    "P2": lambda gw, io: refused(gw, io) | {"no window change (stays CONSUMED)": gw["windows"] == []},
    "P3": lambda gw, io: {
        "no READY": gw["ready"] == 0 and io["ready"] == 0,
        "window OPEN then TOO_MANY_FAILURES": in_order(gw["windows"], "OPEN", "TOO_MANY_FAILURES"),
        "at least five counted PAIRING failures": len(counted(gw)) >= 5,
    },
    "P4": lambda gw, io: refused(gw, io),
    "P5": lambda gw, io: paired(gw, io) | {"a counted failure before the pairing": len(counted(gw)) >= 1},
    "P6": lambda gw, io: refused(gw, io) | {"window OPEN then EXPIRED": in_order(gw["windows"], "OPEN", "EXPIRED")},
    "P7": lambda gw, io: paired(gw, io),
}


def main():
    if len(sys.argv) != 3:
        print(__doc__, file=sys.stderr)
        return 2
    d, stamp = Path(sys.argv[1]), sys.argv[2]
    ios = read(d / f"lt1-ios-{stamp}.log", IOS)
    gw = read(d / f"lt1-android-{stamp}.log", AND)
    acts = read(d / f"lk1-pair-{stamp}.log", ACT)
    starts = [(t, m.group(1)) for t, x in acts if (m := CASE.match(x))]
    end = max([t for t, _ in acts] + [t for t, _ in ios] + [t for t, _ in gw] + [0]) + 1
    leak = next((int(m.group(1)) for _, x in acts if (m := LEAK.match(x))), None)
    cases = {}
    for i, (t0, name) in enumerate(starts):
        t1 = starts[i + 1][0] if i + 1 < len(starts) else end
        g = summary([e for e in gw if t0 <= e[0] < t1])
        o = summary([e for e in ios if t0 <= e[0] < t1])
        checks = EXPECT[name](g, o) if name in EXPECT else {}
        checks["no unauthenticated session"] = g["unauthenticated"] == 0 and o["unauthenticated"] == 0
        cases[name] = {
            "result": "PASS" if all(checks.values()) else "FAIL",
            "checks": checks,
            "gateway": g,
            "ios": o,
        }
    missing = [n for n in EXPECT if n not in cases]
    ok = not missing and all(c["result"] == "PASS" for c in cases.values()) and leak == 0
    print(json.dumps({"stamp": stamp, "cases": cases, "missing_cases": missing, "leak_check": leak,
                      "result": "PASS" if ok else "FAIL"}, indent=2))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
